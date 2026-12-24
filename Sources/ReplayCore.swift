import Foundation
import CoreLocation
import MapLibre
import SwiftUI
import UIKit
import QuartzCore

// MARK: - 回溯动画引擎（纯函数时间轴 + MapLibre 渲染版）
//
// 架构移植自 route-map-studio：
//  · 时间轴：ReplayTimeline 纯函数（梯形速度曲线 + 帧域高斯平滑 + 角度展开）
//  · 渲染：MapLibre 自建样式（OpenFreeMap 矢量瓦片 + 3D 楼块 + 地形 + 四段渐变轨迹 + 流光）
// 引擎只读帧状态，逐帧把 5 个 GeoJSON source 推给 MapLibre，画面与速度严格同源。

@MainActor
final class ReplayCore: NSObject, ObservableObject {

    // ── 发布状态 ──
    @Published var playing = false
    @Published var paused = false
    @Published var progress: Double = 0          // 位移进度（梯形曲线）
    @Published var timeProgress: Double = 0      // 时间进度（线性，Slider 用）
    @Published var speedKmh: Int = -1
    @Published var realSpeedKmh: Int = -1
    @Published var driveMode: DriveMode = .trapezoid
    @Published var mult: Double = 1.0
    @Published var dur: Double = 8.5
    @Published var zoomLevel: Int = 1
    @Published var dynamics: Double = 50   // 镜头动感 0–100（原项目 dynamicsParams）
    @Published var themeID: String = "cyan"
    @Published var info = ""
    @Published var showDiagnostics = true
    @Published var mapDiag = ""          // 地图诊断：样式/相机回读/楼块要素数
    @Published var basemap: MapBasemap = .saved {
        didSet { MapBasemap.saved = basemap }
    }
    @Published var aspect: HUDAspect = .saved {
        didSet { HUDAspect.saved = aspect }
    }
    @Published var showSafeZones = false   // 预览小红书遮挡区（只对 9:16 有效）

    // ── HUD（移植原项目工作台的组件开关与文案 + 当前帧快照）──
    @Published var hudShow = HUDShow()
    @Published var hudTexts = HUDTexts()
    @Published var hudFrame: HUDFrame?
    @Published var cleanPreview = false   // 隐藏实验室调试 UI，只看成片 HUD

    enum DriveMode: String, CaseIterable, Identifiable {
        case trapezoid = "梯形曲线"
        case distance = "里程匀速"
        var id: String { rawValue }
        var timelineMode: ReplayTimeline.Mode { self == .trapezoid ? .trapezoid : .distance }
    }

    // ── 数据 ──
    private var track: LabTrack?
    private var timeline: ReplayTimeline?
    private var zoomFactors: [Double] = [0.75, 0.0, -0.55]  // zoom 档位偏移：近景 / 原项目标准 / 远景

    // ── 渲染 ──
    let host = MapLibreHost()

    // ── 时钟 ──
    private var displayLink: CADisplayLink?
    private var elapsed: Double = 0
    private var lastFrame: CFTimeInterval = 0
    private var lastUIStamp: CFTimeInterval = 0

    private var lastDoneIndex = -1
    /// fitCamera 缓存：只依赖轨迹签名 + 视口尺寸，避免每帧遍历全部点重算包围盒
    private var fitCache: (sig: String, w: CGFloat, h: CGFloat, zoom: Double,
                           center: CLLocationCoordinate2D)?
    /// 已走线增量缓存：按里程单调追加，避免每帧从 0 全量切片
    private var doneCache: (sig: String, km: Double, segs: [[CLLocationCoordinate2D]])?
    private var lastHudStamp: CFTimeInterval = 0

    nonisolated override init() { super.init() }

    func attach(_ map: MLNMapView, track: LabTrack) {
        self.track = track
        fitCache = nil
        doneCache = nil
        host.attach(map, track: track, themeID: themeID, basemap: basemap)
        rebuildTimeline()
        reset()
    }

    /// 切换底图：只改 basemap 发布状态；LabScreen 收到后重解析轨迹并自增 reloadToken，
    /// 让地图宿主完整重建（幽灵线/网格/轨迹源都按新坐标系重新生成，避免残留旧几何）
    func setBasemap(_ b: MapBasemap) {
        guard b != basemap else { return }
        basemap = b
    }

    /// 底图偏移校准后替换轨迹几何：重建时间轴并保留当前播放进度，按当前帧重贴（不重挂地图与样式）
    func replaceTrack(_ t: LabTrack) {
        track = t
        fitCache = nil
        doneCache = nil
        rebuildTimeline()
        seek(timeProgress)
    }

    private func rebuildTimeline() {
        guard let t = track else { return }
        timeline = ReplayTimeline(track: t, duration: dur, mode: driveMode.timelineMode,
                                  dynamics: dynamics, aspect: aspect)
    }

    func setAspect(_ a: HUDAspect) { aspect = a; rebuildTimeline(); seek(timeProgress) }

    func detach() {
        displayLink?.invalidate(); displayLink = nil
        host.detach()
        track = nil; timeline = nil
        playing = false
    }

    /// 换轨迹时旧地图宿主拆除：只有当前宿主还是这张地图才真正 detach，避免误卸新地图
    func detachIfCurrent(_ map: MLNMapView) {
        if host.mapView === map { detach() }
    }

    // MARK: - 播放控制

    func toggle() { playing ? pause() : play() }

    func play() {
        guard track != nil else { return }
        if progress >= 0.999 { reset() }
        playing = true
        paused = false
        lastFrame = CACurrentMediaTime()
        startLink()
    }

    func pause() {
        playing = false
        paused = true
        displayLink?.invalidate(); displayLink = nil
    }

    func stop() {
        playing = false
        paused = false
        displayLink?.invalidate(); displayLink = nil
        reset()
    }

    private func startLink() {
        displayLink?.invalidate()
        displayLink = CADisplayLink(target: self, selector: #selector(frame))
        // 60fps 上限：120fps 下每帧 4 个 GeoJSON source + 相机重设会把主线程打满，60fps 视觉同样顺滑且负载减半
        displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        displayLink?.add(to: .main, forMode: .common)
    }

    func reset() {
        elapsed = 0
        progress = 0
        timeProgress = 0
        lastDoneIndex = -1
        doneCache = nil
        speedKmh = -1
        realSpeedKmh = -1
        render(at: 0)
    }

    func seek(_ fraction: Double) {
        guard track != nil else { return }
        let f = min(max(fraction, 0), 1)
        elapsed = f * dur
        timeProgress = f
        lastDoneIndex = -1
        doneCache = nil
        render(at: f)
        if f >= 1 { finish() }
        else if !playing { lastFrame = CACurrentMediaTime() }
    }

    func setMode(_ m: DriveMode) { driveMode = m; rebuildTimeline(); seek(timeProgress) }
    func setDur(_ d: Double) { dur = min(14, max(6, d)); rebuildTimeline(); seek(timeProgress) }
    func setMult(_ x: Double) { mult = x }
    func setZoom(_ i: Int) { zoomLevel = i; seek(timeProgress) }
    func setDynamics(_ d: Double) { dynamics = d; rebuildTimeline(); seek(timeProgress) }
    func setHUDShow(_ key: String) {
        switch key {
        case "title": hudShow.title.toggle()
        case "gpsBar": hudShow.gpsBar.toggle()
        case "stepper": hudShow.stepper.toggle()
        case "cards": hudShow.cards.toggle()
        case "mapLabels": hudShow.mapLabels.toggle()
        case "dashboard": hudShow.dashboard.toggle()
        case "flow": hudShow.flow.toggle()
        case "summary": hudShow.summary.toggle()
        default: return
        }
        seek(timeProgress)   // 立即用新开关重绘当前帧
    }
    func setTheme(_ id: String) {
        themeID = id
        if let map = host.mapView, let t = track {
            host.attach(map, track: t, themeID: id, basemap: basemap, preserveFrame: true)
        }
        seek(timeProgress)
    }

    /// 视角档位映射到 zoom 偏移（MapLibre zoom：正=拉近）
    private func zoomOffset() -> Double {
        zoomFactors[min(zoomLevel, zoomFactors.count - 1)] + (mult - 1) * 0.15
    }

    // MARK: - 主循环

    @objc private func frame() {
        guard playing, timeline != nil else { return }
        let now = CACurrentMediaTime()
        if lastFrame == 0 { lastFrame = now }
        let dt = min(max(now - lastFrame, 0), 0.05)
        lastFrame = now
        elapsed += dt * mult
        let p = elapsed / dur
        if p >= 1 {
            render(at: 1)
            finish()
            return
        }
        render(at: p)
    }

    /// 按时间进度渲染一帧：纯函数帧状态 → MapLibre source + 相机 + UI
    private func render(at p: Double) {
        guard let t = track, let tl = timeline else { return }
        // fit 取景按实际屏幕尺寸算；轨迹签名 + 视口尺寸不变时直接复用缓存，省掉每帧全量遍历
        let mapSize = host.mapView?.bounds.size ?? .zero
        let viewSize = (mapSize.width > 10 && mapSize.height > 10) ? mapSize : UIScreen.main.bounds.size
        let sig = t.signature
        let fit: (zoom: Double, center: CLLocationCoordinate2D)
        if let c = fitCache, c.sig == sig, c.w == viewSize.width, c.h == viewSize.height {
            fit = (c.zoom, c.center)
        } else {
            fit = tl.fitCamera(viewSize: viewSize)
            fitCache = (sig, viewSize.width, viewSize.height, fit.zoom, fit.center)
        }
        let st = tl.frameState(at: min(p, 1) * dur, fitZoom: fit.zoom, fitCenter: fit.center)

        // 已走线分段：按里程精确切片（对齐原项目 lineSliceAlong(route, 0, km)）。
        // 播放时里程单调增：只切片新增里程段并追加到缓存，避免每帧从 0 全量重扫。
        let doneM = st.km * 1000
        let done: [[CLLocationCoordinate2D]]
        if let c = doneCache, c.sig == sig, doneM >= c.km {
            if doneM - c.km < 0.5 && p < 1 {
                done = c.segs   // 位移 <0.5m 不重切片（head 点仍由 GeoJSONFactory.trace 逐帧补到车头）
            } else {
                let extra = t.coordsIn(fromKm: c.km / 1000, toKm: doneM / 1000)
                done = Self.mergeDone(c.segs, extra)
                doneCache = (sig, doneM, done)
            }
        } else {
            done = t.coordsIn(fromKm: 0, toKm: doneM / 1000)
            doneCache = (sig, doneM, done)
        }

        // 车头呼吸波纹：原项目 phase = (t / 1.1) % 1，跟帧位置走（可 seek/倒拖）
        let phase = (st.t / ReplayTimeline.pulsePeriodS).truncatingRemainder(dividingBy: 1)
        // 站点动画（冲击波/点亮/站名淡入淡出）：用 timeline 的帧号基准，逐字对齐 stopsFc
        let frameNo = Int((st.t * ReplayTimeline.fps).rounded())
        let stops = GeoJSONFactory.stops(stops: tl.stops, frame: frameNo,
                                         activeStop: st.activeStop, pullK: st.pullK,
                                         showLabels: hudShow.mapLabels)

        // 档位 zoom（viewfinder 按钮）叠加到绝对 zoom（FrameState 是 let 结构，重建一份）
        host.apply(state: ReplayTimeline.FrameState(
            progress: st.progress, head: st.head, speedKmh: st.speedKmh,
            realSpeedKmh: st.realSpeedKmh, heading: st.heading,
            camCenter: st.camCenter,
            camZoom: st.camZoom + zoomOffset(), camPitch: st.camPitch, camBearing: st.camBearing,
            padTop: st.padTop, padBottom: st.padBottom, padLeft: st.padLeft, padRight: st.padRight,
            cosLat: st.cosLat,
            flow: hudShow.flow ? st.flow : [], introK: st.introK, pullK: st.pullK,
            t: st.t, km: st.km, tripSeconds: st.tripSeconds,
            activeStop: st.activeStop, summary: st.summary,
            stopsLo: st.stopsLo, stopsBurst: st.stopsBurst),
            doneSegments: done, phase: phase, stops: stops)

        let now = CACurrentMediaTime()
        // HUD 快照限频 ~16fps：SwiftUI 整棵 HUD 视图树重建很重，数字/卡片无需 60fps；
        // 拖动 seek / 暂停 / 终帧 / 设置切换时立即刷新（!playing 或 p>=1 强制更新）
        if now - lastHudStamp >= 0.06 || !playing || p >= 1 {
            hudFrame = HUDFrame(
                theme: LabThemes.theme(id: themeID),
                layout: tl.layout,
                t: st.t, progress: st.progress, km: st.km,
                routeKM: tl.routeKM, speedKmh: st.speedKmh,
                tripSeconds: st.tripSeconds, tripSecondsTotal: tl.tripSecondsTotal,
                head: st.head, activeStop: st.activeStop, summary: st.summary,
                stops: tl.stops, stopsLo: st.stopsLo, stopsBurst: st.stopsBurst,
                frame: Int((st.t * ReplayTimeline.fps).rounded()),
                show: hudShow, texts: hudTexts)
            lastHudStamp = now
        }
        if now - lastUIStamp >= 0.12 || p >= 1 {
            progress = st.progress
            timeProgress = p
            speedKmh = Int(st.speedKmh.rounded())
            realSpeedKmh = Int(st.realSpeedKmh.rounded())
            info = "\(Int(p * 100))% · \(fmtDist(st.progress * t.totalDist)) · \(Int(st.speedKmh.rounded()))km/h · \(driveMode.rawValue)"
            mapDiag = host.diagText()
            lastUIStamp = now
        }
    }

    private func finish() {
        playing = false
        paused = false
        displayLink?.invalidate(); displayLink = nil
        progress = 1
        timeProgress = 1
        // 终帧已在调用处 render(at:1) 画过，这里只清波纹 + 更新文字
        info = "完成 · 全程 \(fmtDist(track?.totalDist ?? 0))"
    }

    private func fmtDist(_ m: Double) -> String {
        m >= 1000 ? String(format: "%.2f km", m / 1000) : String(format: "%.0f m", m)
    }

    /// 增量合并已走线：把新里程切片接到缓存尾部，避免每帧从 0 全量重扫。
    /// extra 的首段起点与缓存末段终点重叠则并成一段；断口处 extra 自成新段，不跨段拉直线。
    private static func mergeDone(_ base: [[CLLocationCoordinate2D]],
                                  _ extra: [[CLLocationCoordinate2D]]) -> [[CLLocationCoordinate2D]] {
        var out = base
        for (i, seg) in extra.enumerated() where seg.count >= 2 {
            var s = seg
            if i == 0, !out.isEmpty, !out[out.count - 1].isEmpty {
                let tail = out[out.count - 1][out[out.count - 1].count - 1]
                let head = s[0]
                if abs(tail.latitude - head.latitude) < 1e-9 && abs(tail.longitude - head.longitude) < 1e-9 {
                    s.removeFirst()
                    out[out.count - 1].append(contentsOf: s)
                    continue
                }
            }
            out.append(s)
        }
        return out
    }
}
