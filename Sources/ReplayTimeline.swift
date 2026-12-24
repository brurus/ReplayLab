import Foundation
import CoreLocation
import MapKit

// MARK: - 纯函数时间轴（完美移植 route-map-studio/src/video/timeline.ts）
//
// 架构对齐原项目：单一事实来源。给定 t（秒），纯函数算出位移/速度/相机/车头朝向/流光。
// 整段帧域预计算 + 高斯卷积后按帧查表 → 全场可复现、可 seek、可倒放，不存在"画面先走、轨迹后追"。
// 所有常量逐字对齐 timeline.ts，不臆造参数。

final class ReplayTimeline {

    // ── 原项目常量（timeline.ts 逐字对齐）──
    static let travelOverheadS: Double = 3.45       // 片头 0.55 + 收尾 1.7 + 停留 1.2
    static let rampIn: Double = 0.18                // 加速段占比
    static let rampOut: Double = 0.2                // 减速段占比
    static let avgSpeedKmh: Double = 36             // 模拟行车均速（HUD 车速基准）
    static let pulsePeriodS: Double = 1.1           // 车头呼吸周期
    static let flowPeriodS: Double = 1.6            // 流光跑完已行进轨迹一次
    static let travelPitch: Double = 58             // 穿行俯角
    static let finalPitch: Double = 32              // 收尾俯角
    static let fps: Double = 60                     // 帧域预计算帧率
    static let headSigma: Double = 8                // HEAD_YAW 帧域平滑 σ

    /// 镜头动感 0–100 的派生参数（timeline.ts dynamicsParams 逐字移植）
    struct Dynamics {
        let yawFollow: Double       // 偏航跟随比例
        let bearingSigma: Double    // 偏航平滑强度
        let travelZoom: Double      // 穿行缩放（绝对 zoom）
    }
    /// dynamics = 50（默认）时：0.45 / 16 / 14.8，与原项目成片参数一致
    static func dynamicsParams(_ dynamics: Double) -> Dynamics {
        let s = min(1, max(0, dynamics / 100))
        return Dynamics(yawFollow: 0.1 + 0.7 * s,
                        bearingSigma: 16 * (1.5 - s),
                        travelZoom: 14.8 + 0.4 * (s - 0.5))
    }

    /// 驱动模式：梯形曲线（移植核心，速度卡与车动严格一致）vs 里程匀速（旧引擎对比）
    enum Mode {
        case trapezoid
        case distance
    }

    /// 站点（对应 timeline.ts Stop）：HUD 的地标卡/站点条/地图站名都读它
    /// role 对齐原项目 shared/names.ts：start / via / end，用于起终点锚 0 / ROUTE_KM 与地标卡标签
    struct Stop {
        let name: String
        let en: String
        let coord: CLLocationCoordinate2D
        let km: Double
        let reachFrame: Int
        let anchor: String
        let role: String
    }

    // ── 配置（不可变）──
    let mode: Mode
    let duration: Double
    let totalDist: Double
    let baseBearing: Double
    let cosLat: Double
    let dynamics: Double         // 镜头动感 0–100（原项目工作台滑块）
    let layout: LabLayout        // 画幅布局（9:16 / 3:4 / 16:9，决定取景框与相机 padding）
    let yawFollow: Double        // 由 dynamics 派生
    let bearingSigma: Double
    let travelZoom: Double

    // HUD 派生量（对齐 timeline.ts Timeline）
    var routeKM: Double { totalDist / 1000 }
    var tripSecondsTotal: Double { routeKM / Self.avgSpeedKmh * 3600 }
    var stops: [Stop] = []
    var summaryStart: Double = 0       // 秒
    var durationFrames: Int { Int((duration * Self.fps).rounded()) }

    // ── 时间轴节点（秒，移植 T）──
    let introEnd: Double
    let travelStart: Double
    let travelEnd: Double
    let pullStart: Double
    let pullEnd: Double
    let profileArea: Double

    // ── 帧域预计算数组 ──
    private let track: LabTrack
    private let headings: [Double]
    private var frameCount = 2
    private var camLng: [Double] = []
    private var camLat: [Double] = []
    private var camYaw: [Double] = []
    private var headYaw: [Double] = []

    // MARK: - 帧状态（对应 FrameState）

    struct FrameState {
        let progress: Double                        // 里程进度 0...1
        let head: CLLocationCoordinate2D            // 车头位置
        let speedKmh: Double                        // 演示速度（与车动一致）
        let realSpeedKmh: Double                    // GPX 真实速度（诊断参考）
        let heading: Double                         // 车头朝向（帧域平滑，度）
        let camCenter: CLLocationCoordinate2D
        let camZoom: Double                         // 绝对 zoom（MapLibre 512 瓦片基准，与官方 MLNAltitudeForZoomLevel 匹配）
        let camPitch: Double
        let camBearing: Double
        /// 相机 padding（归一化到画幅宽高，逐帧按 pk 在 travel/fit 间插值，对齐 layout.ts）
        /// MapLibre iOS 7.1 无 camera.padding，用 paddedCenter(viewSize:) 等效偏移相机中心
        let padTop: Double
        let padBottom: Double
        let padLeft: Double
        let padRight: Double
        let cosLat: Double
        let flow: [[CLLocationCoordinate2D]]
        let introK: Double
        let pullK: Double

        // HUD 数值（对齐 timeline.ts FrameState）
        let t: Double                                  // 秒
        let km: Double                                 // 已走里程（km）
        let tripSeconds: Double                        // 行程时间（秒）
        let activeStop: Int                            // 最近已到达站点序号，-1 无
        let summary: Double                            // 结尾总结卡出现进度 0–1
        let stopsLo: [Double]                          // 各站名透明度（地图站名淡入淡出）
        let stopsBurst: [Double]                       // 各站点冲击波进度 0–1

        /// 按 camera.padding 计算等效相机中心：把 lookAt 中心平移到可视区中心，
        /// 使车头在穿行段偏下（避让顶部 HUD）、收尾段整体落在 fit 安全框内。
        /// 纯数学实现，不依赖 MapLibre iOS 7.1 未提供的 camera.padding。
        func paddedCenter(viewSize: CGSize) -> CLLocationCoordinate2D {
            let up = ((padTop - padBottom) / 2) * Double(viewSize.height)
            let right = ((padRight - padLeft) / 2) * Double(viewSize.width)
            let b = camBearing * .pi / 180
            let mPerPx = 78271.517 * cosLat / pow(2, camZoom)
            let dEast = (up * sin(b) + right * cos(b)) * mPerPx
            let dNorth = (up * cos(b) - right * sin(b)) * mPerPx
            let M = 111320.0
            return CLLocationCoordinate2D(
                latitude: camCenter.latitude + dNorth / M,
                longitude: camCenter.longitude + dEast / (M * cosLat))
        }
    }

    init(track: LabTrack, duration: Double, mode: Mode, dynamics: Double = 50,
         aspect: HUDAspect = .saved) {
        self.track = track
        self.mode = mode
        self.duration = duration
        self.layout = LabLayout(aspect: aspect)
        self.totalDist = track.totalDist
        self.headings = track.headings()
        self.dynamics = dynamics
        let dp = Self.dynamicsParams(dynamics)
        self.yawFollow = dp.yawFollow
        self.bearingSigma = dp.bearingSigma
        self.travelZoom = dp.travelZoom

        // 时间轴：travelSeconds = max(2, dur - 3.45)，节点与 timeline.ts 完全一致
        let travelSeconds = max(2, duration - Self.travelOverheadS)
        self.introEnd = 1.05
        self.travelStart = 0.55
        self.travelEnd = 0.55 + travelSeconds
        self.pullStart = 0.15 + travelSeconds
        self.pullEnd = 1.85 + travelSeconds
        // PROFILE_AREA = 1 - RAMP_IN/2 - RAMP_OUT/2 = 0.81
        self.profileArea = 1 - Self.rampIn / 2 - Self.rampOut / 2

        let coords = track.samples.map { $0.coord }
        self.cosLat = coords.isEmpty ? 1 : cos((coords.reduce(0.0) { $0 + $1.latitude } / Double(coords.count)) * .pi / 180)
        self.baseBearing = Self.baseBearingFor(coords, cosLat)

        // 站点：起终点 + 3 个途经（对齐原项目 projectInRange + role + autoAnchors）
        // · 起终点严格锚 0 / ROUTE_KM（兼容 8 字环线，不再按首尾索引猜）
        // · 途经点按里程投影到轨迹（atDistance），而非按索引等分
        // · anchor 由 autoAnchors 按收尾全景朝向找最近邻、站名放背离侧
        if track.count >= 2 {
            let roles = ["start", "via", "via", "via", "end"]
            let names = ["起点", "途经 1", "途经 2", "途经 3", "终点"]
            let ens = ["START", "VIA 1", "VIA 2", "VIA 3", "END"]
            let reachKms = [0.0, totalDist * 0.25, totalDist * 0.5, totalDist * 0.75, totalDist]
            var built: [Stop] = []
            for (i, reachM) in reachKms.enumerated() {
                let coord = track.atDistance(reachM, headings: headings).coord
                let reachKm = reachM / 1000
                // 反解 travelProgress(t)*routeKM = reachKm 的帧号
                var rf = 0
                let df = max(2, Int((duration * Self.fps).rounded()))
                while rf < df - 1 {
                    let t = Double(rf) / Self.fps
                    let p = mode == .trapezoid ? travelProgress(t) : min(1, t / duration)
                    if p * routeKM >= reachKm - 0.005 { break }
                    rf += 1
                }
                if i == 0 { rf = Int((0.12 * Self.fps).rounded()) } // 起点卡随片头出现
                built.append(Stop(name: names[i], en: ens[i], coord: coord,
                                  km: reachKm, reachFrame: rf, anchor: "top", role: roles[i]))
            }
            self.stops = Self.autoAnchors(built, cosLat: cosLat, baseBearing: baseBearing)
        }
        // summaryStart = (pullEnd - 0.35) 秒
        self.summaryStart = max(0, pullEnd - 0.35)

        precompute()
    }

    // MARK: - 预计算整段帧域数组（timeline.ts 的 CAM_PATH / HEAD_YAW）

    private func precompute() {
        frameCount = max(2, Int((duration * Self.fps).rounded()))
        let kms = (0..<frameCount).map { f -> Double in
            let t = Double(f) / Self.fps
            return mode == .trapezoid ? travelProgress(t) * totalDist : min(1, t / duration) * totalDist
        }
        let pts = kms.map { track.atDistance($0, headings: headings).coord }

        // 相机路径：lng/lat 分别帧域高斯 σ=7；车头走原始轨迹，镜头走平滑弧线
        camLng = Self.gaussSmooth(pts.map { $0.longitude }, sigma: 7)
        camLat = Self.gaussSmooth(pts.map { $0.latitude }, sigma: 7)

        // 相机朝向：展开角度避免 ±180 跳变 → yawFollow 跟随 → 双层高斯 σ=16
        var prev = 0.0
        let yawRaw = kms.map { km -> Double in
            let h = smoothHeading(km)
            let d = Self.wrap180(h - baseBearing)
            prev = prev + Self.wrap180(d - prev)
            return baseBearing + yawFollow * prev
        }
        camYaw = Self.gaussSmooth(Self.gaussSmooth(yawRaw, sigma: bearingSigma), sigma: bearingSigma)

        // 车头朝向：看前后约 120m 路段 → 展开角度 → 帧域高斯 σ=8（路口转弯是弧，不跳）
        var prev2 = 0.0
        let yawHeadRaw = kms.map { km -> Double in
            let h = headingAhead(km)
            prev2 = prev2 + Self.wrap180(h - prev2)
            return prev2
        }
        headYaw = Self.gaussSmooth(yawHeadRaw, sigma: Self.headSigma)
    }

    /// 里程处坐标（clamp 到全段，对应 turf.along(route, km)）
    private func along(_ meters: Double) -> CLLocationCoordinate2D {
        track.atDistance(min(totalDist, max(0, meters)), headings: headings).coord
    }

    /// 平滑航向（timeline.ts smoothHeading 逐字移植）：
    /// k=-8…8 共 17 个 60m 窗口，权重 1-|k|/9 的三角加权平均，覆盖前后约 ±480m
    private func smoothHeading(_ km: Double) -> Double {
        var sx = 0.0, sy = 0.0
        for k in -8...8 {
            let a = along(km + Double(k) * 60 - 30)
            let b = along(km + Double(k) * 60 + 30)
            let w = 1 - Double(abs(k)) / 9
            sx += (b.longitude - a.longitude) * cosLat * w
            sy += (b.latitude - a.latitude) * w
        }
        return atan2(sx, sy) * 180 / .pi
    }

    /// 车头朝向采样：看前后约 120m 路段（timeline.ts HEAD_YAW 原始朝向）
    private func headingAhead(_ km: Double) -> Double {
        let a = along(km - 60), b = along(km + 60)
        return atan2((b.longitude - a.longitude) * cosLat, b.latitude - a.latitude) * 180 / .pi
    }

    // MARK: - 梯形速度曲线（timeline.ts 核心，逐字移植）

    private func rampArea(_ x: Double) -> Double { x / 2 - sin(.pi * x) / (2 * .pi) }

    private func travelU(_ t: Double) -> Double {
        min(1, max(0, (t - travelStart) / (travelEnd - travelStart)))
    }

    /// 位移 = 速度的解析积分（sin² 加速 → 匀速 → sin² 减速），逐帧均匀无跳变
    func travelProgress(_ t: Double) -> Double {
        if t <= travelStart { return 0 }
        if t >= travelEnd { return 1 }
        let u = travelU(t)
        var area: Double
        if u < Self.rampIn {
            area = Self.rampIn * rampArea(u / Self.rampIn)
        } else if u <= 1 - Self.rampOut {
            area = Self.rampIn / 2 + (u - Self.rampIn)
        } else {
            let x = (u - (1 - Self.rampOut)) / Self.rampOut
            area = Self.rampIn / 2 + (1 - Self.rampIn - Self.rampOut) + Self.rampOut * (0.5 - rampArea(1 - x))
        }
        return min(1, max(0, area / profileArea))
    }

    /// 速度 = 相对均速的倍数（sin² 加减速），速度卡显示 AVG_SPEED × 此值，与位移严格一致
    func travelVelocity(_ t: Double) -> Double {
        if t <= travelStart || t >= travelEnd { return 0 }
        let u = travelU(t)
        var v = 1.0
        if u < Self.rampIn {
            v = pow(sin((.pi / 2) * (u / Self.rampIn)), 2)
        } else if u > 1 - Self.rampOut {
            v = pow(sin((.pi / 2) * ((1 - u) / Self.rampOut)), 2)
        }
        return v / profileArea
    }

    // MARK: - 收尾全景取景（timeline.ts fitCamera 移植）

    /// 按 baseBearing 旋转包围盒，算收尾 fit 中心与绝对 zoom（512 瓦片基准）。
    /// 原项目 1080×1920 竖屏，这里用实际屏幕尺寸按同公式换算。
    func fitCamera(viewSize: CGSize) -> (zoom: Double, center: CLLocationCoordinate2D) {
        let coords = track.samples.map { $0.coord }
        guard let start = coords.first else { return (13, CLLocationCoordinate2D()) }
        let b = baseBearing * .pi / 180
        let M = 111320.0
        var u0 = Double.infinity, u1 = -Double.infinity
        var r0 = Double.infinity, r1 = -Double.infinity
        for c in coords {
            let e = (c.longitude - start.longitude) * M * cosLat
            let n = (c.latitude - start.latitude) * M
            let up = e * sin(b) + n * cos(b)
            let right = e * cos(b) - n * sin(b)
            u0 = min(u0, up); u1 = max(u1, up)
            r0 = min(r0, right); r1 = max(r1, right)
        }
        // 取景框按当前画幅 fit 安全区（layout.ts）：宽 W−fit.left−fit.right / 高 (H−fit.top−fit.bottom)×cos(32°)
        let L = layout
        let boxW = max(Double(viewSize.width) * (1 - Double(L.fitLeft + L.fitRight) / Double(L.canvas.width)), 120)
        let boxH = max(Double(viewSize.height) * (1 - Double(L.fitTop + L.fitBottom) / Double(L.canvas.height))
                       * cos(Self.finalPitch * .pi / 180), 120)
        let mPerPx = max((r1 - r0) / boxW, (u1 - u0) / boxH, 0.5)
        let zoom = log2((78271.517 * cosLat) / mPerPx) - 0.08
        let uc = (u0 + u1) / 2, rc = (r0 + r1) / 2
        let e = uc * sin(b) + rc * cos(b)
        let n = uc * cos(b) - rc * sin(b)
        let center = CLLocationCoordinate2D(
            latitude: start.latitude + n / M,
            longitude: start.longitude + e / (M * cosLat))
        return (zoom, center)
    }

    // MARK: - 纯函数帧状态（对应 getFrameState）

    /// 给定时间 t、fit zoom 与收尾中心，纯函数算出该帧全部状态。同一 t 永远得到同一结果。
    func frameState(at t: Double, fitZoom: Double, fitCenter: CLLocationCoordinate2D) -> FrameState {
        let tc = min(max(t, 0), duration)
        let progress = mode == .trapezoid ? travelProgress(tc) : min(1, tc / duration)
        let km = progress * totalDist
        let sample = track.atDistance(km, headings: headings)
        let head = sample.coord

        let speedKmh: Double
        let realKmh = (sample.speedMS ?? 0) * 3.6
        if mode == .trapezoid {
            speedKmh = Self.avgSpeedKmh * travelVelocity(tc)
        } else {
            speedKmh = realKmh
        }

        let fi = min(max(Int((tc * Self.fps).rounded()), 0), frameCount - 1)
        // introEase = bezier(0.5,0,0.15,1)；pullEase = inOut(cubic)
        let ik = Self.bezier(0.5, 0, 0.15, 1, min(1, max(0, tc / introEnd)))
        let pk = Self.easeInOutCubic(min(1, max(0, (tc - pullStart) / max(pullEnd - pullStart, 1e-6))))

        // 相机朝向：lerp(lerp(BASE-55, chase, ik), BASE, pk)
        let chase = camYaw[fi]
        let camB = lerp(lerp(baseBearing - 55, chase, ik), baseBearing, pk)
        // 俯角：lerp(lerp(18, 58, ik), 32, pk)
        let pitch = lerp(lerp(18, Self.travelPitch, ik), Self.finalPitch, pk)
        // zoom：原项目 lerp(lerp(travelZoom-1, travelZoom, ik), fitZoom, pk)。
        // 穿行段用绝对档（dynamics=50 → 14.8；动感越大越拉近），不再锚在 fit zoom 上——
        // 否则长路线 fit 只有 ~12.3，3D 楼块（minzoom 13）永远不出现，pitch 再大画面也是平的。
        let camZoom = lerp(lerp(travelZoom - 1, travelZoom, ik), fitZoom, pk)
        let cc = CLLocationCoordinate2D(
            latitude: lerp(camLat[fi], fitCenter.latitude, pk),
            longitude: lerp(camLng[fi], fitCenter.longitude, pk))

        // HUD：站点状态（对齐 timeline.ts stopsFc 逻辑）
        let frameNo = Int((tc * Self.fps).rounded())
        var activeStop = -1
        for (i, s) in stops.enumerated() where frameNo >= s.reachFrame { activeStop = i }
        let allIn = Self.smoothstep(min(1, max(0, (pk - 0.6) / 0.35)))
        var stopsLo: [Double] = []
        var stopsBurst: [Double] = []
        for (i, s) in stops.enumerated() {
            let since = Double(frameNo - s.reachFrame) / Self.fps
            let reached = since >= 0
            let burst = reached ? min(1, max(0, since / 0.9)) : 1
            var lo = 0.0
            if i == activeStop + 1 {
                lo = activeStop < 0 ? 1 : min(1, max(0, Double(frameNo - stops[activeStop].reachFrame) / 18))
            } else if i == activeStop {
                lo = 1 - min(1, max(0, Double(frameNo - s.reachFrame) / 18))
            }
            lo = max(lo, allIn)
            stopsLo.append(lo)
            stopsBurst.append(burst)
        }
        let tripSeconds = (km / 1000) / Self.avgSpeedKmh * 3600
        let summary = min(1, max(0, (tc - summaryStart) / 0.5))

        // 相机 padding 逐帧插值（对齐 timeline.ts getFrameState 的 padding 块，按当前画幅）
        let tp = layout.travelPad, fp = layout.fitPad
        let padT = lerp(tp.top, fp.top, pk)
        let padB = lerp(tp.bottom, fp.bottom, pk)
        let padL = lerp(tp.left, fp.left, pk)
        let padR = lerp(tp.right, fp.right, pk)

        return FrameState(progress: progress, head: head, speedKmh: speedKmh,
                          realSpeedKmh: realKmh, heading: headYaw[fi],
                          camCenter: cc, camZoom: camZoom,
                          camPitch: pitch, camBearing: camB,
                          padTop: padT, padBottom: padB, padLeft: padL, padRight: padR,
                          cosLat: cosLat,
                          flow: flowSegments(tc, km: km), introK: ik, pullK: pk,
                          t: tc, km: km / 1000, tripSeconds: tripSeconds,
                          activeStop: activeStop, summary: summary,
                          stopsLo: stopsLo, stopsBurst: stopsBurst)
    }

    private static func smoothstep(_ x: Double) -> Double { x * x * (3 - 2 * x) }

    /// 流光：两段亮光按 FLOW_PERIOD 循环从起点跑向车头（timeline.ts flowAt 移植）
    private func flowSegments(_ t: Double, km: Double) -> [[CLLocationCoordinate2D]] {
        let flowLen = max(250, totalDist * 0.05)   // 原项目 max(0.25km, 全程 5%)
        guard km > flowLen * 0.6 else { return [] }
        var segs: [[CLLocationCoordinate2D]] = []
        for offset in [0.0, 0.5] {
            var p = ((t - travelStart) / Self.flowPeriodS + offset).truncatingRemainder(dividingBy: 1)
            if p < 0 { p += 1 }
            let end = p * (km + flowLen * 0.5)
            let a = max(0, end - flowLen)
            let b = min(km, end)
            if b - a > 20 { segs.append(contentsOf: track.coordsIn(fromKm: a, toKm: b)) }
        }
        return segs
    }

    // MARK: - 站点自动锚定（autoAnchors：按收尾全景朝向找最近邻，站名放背离侧）

    /// 对齐 layout.ts autoAnchors：把站点投影到收尾相机屏幕坐标系，
    /// 找最近邻站点，站名锚点取背离最近邻的一侧（避免相邻站名叠字/压线）；
    /// 起终点固定 bottom / top 保持构图稳定。
    static func autoAnchors(_ stops: [Stop], cosLat: Double, baseBearing: Double) -> [Stop] {
        let b = baseBearing * .pi / 180
        func screen(_ c: CLLocationCoordinate2D) -> (u: Double, r: Double) {
            let e = c.longitude * 111320 * cosLat
            let n = c.latitude * 111320
            return (e * sin(b) + n * cos(b), e * cos(b) - n * sin(b))
        }
        let pts = stops.map { screen($0.coord) }
        return stops.enumerated().map { i, s in
            var bestJ = -1, bestD = Double.infinity
            for j in 0..<pts.count where j != i {
                let d = hypot(pts[i].u - pts[j].u, pts[i].r - pts[j].r)
                if d < bestD { bestD = d; bestJ = j }
            }
            var anchor = "top"
            if bestJ >= 0 {
                let du = pts[i].u - pts[bestJ].u
                let dr = pts[i].r - pts[bestJ].r
                if abs(dr) >= abs(du) { anchor = dr >= 0 ? "right" : "left" }
                else { anchor = du >= 0 ? "top" : "bottom" }
            }
            if s.role == "start" { anchor = "bottom" }
            if s.role == "end" { anchor = "top" }
            return Stop(name: s.name, en: s.en, coord: s.coord, km: s.km,
                        reachFrame: s.reachFrame, anchor: anchor, role: s.role)
        }
    }

    // MARK: - 工具（逐字移植 timeline.ts）

    /// wrap180 = ((d + 540) % 360) - 180，Swift 需显式规范化负数余数
    static func wrap180(_ d: Double) -> Double {
        var v = (d + 540).truncatingRemainder(dividingBy: 360)
        if v < 0 { v += 360 }
        return v - 180
    }

    /// 帧域高斯平滑：r = ceil(σ×3)，边界 clamp 后加权归一
    static func gaussSmooth(_ xs: [Double], sigma: Double) -> [Double] {
        guard !xs.isEmpty else { return [] }
        let r = Int(ceil(sigma * 3))
        var w = [Double](repeating: 0, count: 2 * r + 1)
        for k in 0...(2 * r) {
            w[k] = exp(-pow(Double(k - r), 2) / (2 * sigma * sigma))
        }
        return xs.indices.map { i in
            var s = 0.0, sw = 0.0
            for k in -r...r {
                let j = min(xs.count - 1, max(0, i + k))
                s += xs[j] * w[k + r]
                sw += w[k + r]
            }
            return s / sw
        }
    }

    /// cubic-bezier 求值（introEase = bezier(0.5, 0, 0.15, 1)）
    static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ t: Double) -> Double {
        var s = t
        for _ in 0..<8 {
            let x = bezierComp(s, x1, x2)
            let dx = bezierDeriv(s, x1, x2)
            if abs(dx) < 1e-6 { break }
            s = min(1, max(0, s - (x - t) / dx))
        }
        return bezierComp(s, y1, y2)
    }
    private static func bezierComp(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
        let m = 1 - s
        return 3 * m * m * s * p1 + 3 * m * s * s * p2 + s * s * s
    }
    private static func bezierDeriv(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
        let m = 1 - s
        return 3 * m * m * p1 + 6 * m * s * (p2 - p1) + 3 * s * s * (1 - p2)
    }

    static func easeInOutCubic(_ x: Double) -> Double {
        x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    /// 环线（起终点距离 < 最远点×0.35）用正北，避免起终点方向无意义（timeline.ts baseBearingFor）
    static func baseBearingFor(_ coords: [CLLocationCoordinate2D], _ cosLat: Double) -> Double {
        guard let start = coords.first, let end = coords.last else { return 0 }
        func distM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            hypot((a.longitude - b.longitude) * 111320 * cosLat, (a.latitude - b.latitude) * 111320)
        }
        var far = 0.0
        for c in coords { far = max(far, distM(start, c)) }
        if distM(start, end) < far * 0.35 { return 0 }
        return bearing(start, end)
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let r = Double.pi / 180
        let y = sin((b.longitude - a.longitude) * r) * cos(b.latitude * r)
        let x = cos(a.latitude * r) * sin(b.latitude * r)
              - sin(a.latitude * r) * cos(b.latitude * r) * cos((b.longitude - a.longitude) * r)
        return (atan2(y, x) / r + 360).truncatingRemainder(dividingBy: 360)
    }

    private func lerp(_ a: Double, _ b: Double, _ k: Double) -> Double { a + (b - a) * k }
}

// MARK: - LabTrack 里程区间切片（流光用，按行进顺序、断口分段）

extension LabTrack {
    /// 里程区间 [from, to]（米）内的精确折线（对应 turf.lineSliceAlong）：
    /// 首尾端点在样本间按里程线性插值，断口处不跨段拉直线。
    func coordsIn(fromKm from: Double, toKm to: Double) -> [[CLLocationCoordinate2D]] {
        guard to > from, samples.count >= 2 else { return [] }
        let n = samples.count

        // 里程 d 处的插值坐标（落在断口时吸附到后段起点，避免斜穿）
        func point(_ d: Double) -> CLLocationCoordinate2D {
            if d <= samples[0].cumDist { return samples[0].coord }
            if d >= samples[n - 1].cumDist { return samples[n - 1].coord }
            var lo = 0, hi = n - 1
            while lo + 1 < hi {
                let mid = (lo + hi) / 2
                if samples[mid].cumDist <= d { lo = mid } else { hi = mid }
            }
            let a = samples[lo], b = samples[lo + 1]
            if b.broken { return b.coord }
            let d0 = a.cumDist, d1 = b.cumDist
            let k = d1 > d0 ? min(1, max(0, (d - d0) / (d1 - d0))) : 0
            return CLLocationCoordinate2D(
                latitude: a.coord.latitude + (b.coord.latitude - a.coord.latitude) * k,
                longitude: a.coord.longitude + (b.coord.longitude - a.coord.longitude) * k)
        }

        var segs: [[CLLocationCoordinate2D]] = []
        var cur: [CLLocationCoordinate2D] = [point(from)]
        for i in 1..<n {
            let c = samples[i]
            if c.cumDist <= from || c.cumDist >= to { continue }
            if c.broken {
                if cur.count >= 2 { segs.append(cur) }
                cur = [c.coord]
            } else {
                cur.append(c.coord)
            }
        }
        let end = point(to)
        let tail = cur[cur.count - 1]
        if abs(tail.latitude - end.latitude) > 1e-9 || abs(tail.longitude - end.longitude) > 1e-9 {
            cur.append(end)
        }
        if cur.count >= 2 { segs.append(cur) }
        return segs
    }
}
