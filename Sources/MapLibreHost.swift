import Foundation
import CoreLocation
@preconcurrency import MapLibre
import UIKit
import SwiftUI

// MARK: - MapLibre 地图宿主（MLNMapView 驱动）
//
// 职责：① 生成并加载 style JSON（本地文件 URL）② 样式加载后取回 4 个 GeoJSON source
// ③ 逐帧更新 source.shape ④ 相机用绝对 zoom/pitch/bearing 驱动（altitude 走官方换算）
// ⑤ 诊断：样式状态 / 相机回读 / 屏幕内楼块要素数（显示到 LabScreen 诊断面板）

final class MapLibreHost: NSObject, MLNMapViewDelegate {

    /// 当前挂载的地图宿主（自动配准取路网用；attach 设、detach 清；弱引用避免延长宿主寿命）
    nonisolated(unsafe) static weak var current: MapLibreHost?

    weak var mapView: MLNMapView?
    private var sourcesReady = false
    private var themeID = "cyan"
    private var basemap: MapBasemap = .amap
    /// 每个 source 上一次写入的序列化字节，相同则跳过 MLNShape 解析与重贴（去抖，省主线程）
    private var lastSourceData: [String: Data] = [:]
    /// 已生成的 style JSON 文件缓存（themeID+basemap → URL），换主题免重复序列化
    private var styleURLCache: [String: URL] = [:]

    private var srcTrace: MLNShapeSource?
    private var srcFlow: MLNShapeSource?
    private var srcHead: MLNShapeSource?
    private var srcStops: MLNShapeSource?

    // 最近一帧缓存：样式加载完成 / 换主题后据此重放，避免 source 指向旧样式或空数据
    private struct AppliedFrame {
        let state: ReplayTimeline.FrameState
        let done: [[CLLocationCoordinate2D]]
        let phase: Double
        let stops: JObj
    }
    private var lastFrame: AppliedFrame?

    // 诊断
    private var diagStyle = "样式加载中"
    private var diagCamera = "相机 —"
    private var diagTick = 0

    func diagText() -> String { "\(diagStyle) ｜ \(diagCamera)" }

    // MARK: - 初始化

    /// preserveFrame=true（换主题）：保留上一帧，样式加载完 didFinishLoading 立即重放，避免空白闪屏
    func attach(_ map: MLNMapView, track: LabTrack, themeID: String, basemap: MapBasemap = .amap,
                preserveFrame: Bool = false) {
        // 换地图（换轨迹）时先摘掉旧地图代理，避免旧样式回调串到新宿主
        if let old = mapView, old !== map { old.delegate = nil }
        self.mapView = map
        self.themeID = themeID
        self.basemap = basemap
        MapLibreHost.current = self
        map.delegate = self

        // 换主题会重载样式，旧 source 引用作废；加载完 didFinishLoading 再取新 source
        sourcesReady = false
        if !preserveFrame { lastFrame = nil }
        lastSourceData.removeAll()
        srcTrace = nil; srcFlow = nil; srcHead = nil; srcStops = nil
        diagStyle = "样式加载中"
        diagCamera = "相机 —"

        // 缓存键含轨迹签名：换轨迹必然 miss（避免复用旧 route-full/grid 几何），仅同轨迹换主题命中
        let cacheKey = "\(themeID)-\(basemap.rawValue)-\(track.signature)"
        if let cached = styleURLCache[cacheKey], FileManager.default.fileExists(atPath: cached.path) {
            // 仅换主题：样式文件已生成，直接复用，省掉 JSON 序列化
            map.styleURL = cached
            return
        }

        let coords = track.samples.map { $0.coord }
        let route = MapLibreStyleBuilder.routeGeoJSON(segments: track.fullSegments())
        let grid = MapLibreStyleBuilder.gridGeoJSON(coords: coords)
        let theme = LabThemes.theme(id: themeID)
        let style = MapLibreStyleBuilder.build(theme: theme, route: route, grid: grid, basemap: basemap)

        do {
            let data = try JSONSerialization.data(withJSONObject: style, options: [])
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("replaylab-style-\(cacheKey).json")
            try data.write(to: url, options: .atomic)
            styleURLCache[cacheKey] = url
            map.styleURL = url
        } catch {
            diagStyle = "style JSON 序列化失败: \(error.localizedDescription)"
            map.styleURL = URL(string: "https://tiles.openfreemap.org/styles/liberty")
        }
    }

    func detach() {
        if MapLibreHost.current === self { MapLibreHost.current = nil }
        mapView?.delegate = nil
        mapView = nil
        sourcesReady = false
        srcTrace = nil; srcFlow = nil; srcHead = nil; srcStops = nil
        lastFrame = nil
    }

    // MARK: - MLNMapViewDelegate

    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        srcTrace = style.source(withIdentifier: "trace") as? MLNShapeSource
        srcFlow = style.source(withIdentifier: "flow") as? MLNShapeSource
        srcHead = style.source(withIdentifier: "head") as? MLNShapeSource
        srcStops = style.source(withIdentifier: "stops") as? MLNShapeSource
        sourcesReady = srcTrace != nil && srcFlow != nil && srcHead != nil && srcStops != nil

        // 车头图标：俯视 Q 版小车（主题主色），symbol 图层 icon-rotate 随航向转。
        let theme = LabThemes.theme(id: themeID)
        style.setImage(Self.carIcon(color: Self.uiColor(theme.head)), forName: "car-head")

        let hasBld = style.layer(withIdentifier: "buildings") != nil
        diagStyle = "样式已加载·源\(sourcesReady ? "齐" : "缺")·楼块层\(hasBld ? "有" : "无")·\(style.layers.count)层"

        if let f = lastFrame { applyNow(f) }
    }

    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
        diagStyle = "样式加载失败: \(error.localizedDescription)"
    }

    // MARK: - 逐帧应用

    func apply(state st: ReplayTimeline.FrameState, doneSegments: [[CLLocationCoordinate2D]],
               phase: Double, stops: JObj) {
        let f = AppliedFrame(state: st, done: doneSegments, phase: phase, stops: stops)
        lastFrame = f
        guard sourcesReady else { return }
        applyNow(f)
    }

    private func applyNow(_ f: AppliedFrame) {
        guard let map = mapView else { return }
        let st = f.state

        // 4 个 source 逐帧去重：JSON 字节相同就跳过 MLNShape 解析与重贴（stops/flow 静止段省掉大量主线程开销）
        updateSource("trace", srcTrace, GeoJSONFactory.trace(segments: f.done, head: st.head))
        updateSource("flow", srcFlow, GeoJSONFactory.flow(segments: st.flow))
        updateSource("head", srcHead, GeoJSONFactory.head(st.head, phase: f.phase, heading: st.heading))
        updateSource("stops", srcStops, f.stops)

        // zoom → altitude 用官方换算（内部按 pitch/纬度/视口尺寸折算），尺度与 MapLibre zoom 严格一致
        let size = map.bounds.size.width > 10 && map.bounds.size.height > 10
            ? map.bounds.size : UIScreen.main.bounds.size
        // camera.padding 等效：把 lookAt 中心平移到可视区中心（车头避让顶部 HUD、收尾落安全框）
        let center = st.paddedCenter(viewSize: size)
        let alt = MLNAltitudeForZoomLevel(st.camZoom, CGFloat(st.camPitch),
                                          center.latitude, size)
        let cam = MLNMapCamera(
            lookingAtCenter: center,
            altitude: alt,
            pitch: CGFloat(st.camPitch),
            heading: CGFloat(st.camBearing))
        map.setCamera(cam, animated: false)

        // 诊断回读：相机设定值 vs 实际值（每 60 帧一次；楼块要素查询很重，只在矢量底图且每 240 帧采一次）
        diagTick += 1
        if diagTick % 60 == 0 || diagTick <= 2 {
            let cur = map.camera
            if basemap == .vector && (diagTick % 240 == 0 || diagTick <= 2) {
                let n = MainActor.assumeIsolated {
                    map.visibleFeatures(in: map.bounds, styleLayerIdentifiers: ["buildings"]).count
                }
                diagCamera = String(format: "设z%.2f/p%.0f → 实z%.2f/p%.1f/alt%.0fm · 楼块要素%ld",
                                    st.camZoom, st.camPitch, map.zoomLevel,
                                    Double(cur.pitch), cur.altitude, n)
            } else {
                diagCamera = String(format: "设z%.2f/p%.0f → 实z%.2f/p%.1f/alt%.0fm · %@",
                                    st.camZoom, st.camPitch, map.zoomLevel,
                                    Double(cur.pitch), cur.altitude, basemap == .amap ? "高德栅格" : "矢量")
            }
        }
    }

    private func updateSource(_ key: String, _ src: MLNShapeSource?, _ geo: JObj) {
        guard let src = src,
              let data = try? JSONSerialization.data(withJSONObject: geo, options: []) else { return }
        if lastSourceData[key] == data { return }
        guard let shape = try? MLNShape(data: data, encoding: String.Encoding.utf8.rawValue) else { return }
        src.shape = shape
        lastSourceData[key] = data
    }

    // MARK: - 自动配准：取当前视口渲染出的路网折线

    /// 当前视口内已渲染的路网折线（WGS-84 经纬度）。
    /// 只取 road-minor / road-major / road-highway 三层（filter 互斥不重复），供 AutoAlign 做平移拟合。
    @MainActor
    func roadPolylines() -> [[CLLocationCoordinate2D]] {
        // visibleFeatures 在 MapLibre 7.1 是 @MainActor 隔离且返回非 Sendable 的 [any MLNFeature]，
        // 故本方法整体标 @MainActor（调用方 TrackLibrary.autoAlign 也在 MainActor），只向外返回纯值。
        guard let map = mapView else { return [] }
        let ids: Set<String> = ["road-minor", "road-major", "road-highway"]
        let feats = map.visibleFeatures(in: map.bounds, styleLayerIdentifiers: ids)
        var out: [[CLLocationCoordinate2D]] = []
        for f in feats {
            let anyF: Any = f
            if let poly = anyF as? MLNPolyline {
                appendPolyline(poly, to: &out)
            } else if let multi = anyF as? MLNMultiPolyline {
                for item in multi.polylines {
                    if let pl = item as? MLNPolyline { appendPolyline(pl, to: &out) }
                }
            }
        }
        return out
    }

    private func appendPolyline(_ poly: MLNPolyline, to out: inout [[CLLocationCoordinate2D]]) {
        let n = Int(poly.pointCount)
        guard n >= 2 else { return }
        var buf = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: n)
        poly.getCoordinates(&buf, range: NSRange(location: 0, length: n))
        let valid = buf.filter { CLLocationCoordinate2DIsValid($0) }
        if valid.count >= 2 { out.append(valid) }
    }

    // MARK: - 车头俯视小车图标（程序化绘制，无需资源文件）

    private static func uiColor(_ hex: String) -> UIColor {
        var h = hex
        if h.hasPrefix("#") { h.removeFirst() }
        let n = UInt32(h, radix: 16) ?? 0x00F2FE
        return UIColor(red: CGFloat((n >> 16) & 255) / 255,
                       green: CGFloat((n >> 8) & 255) / 255,
                       blue: CGFloat(n & 255) / 255, alpha: 1)
    }

    /// 俯视 Q 版小车（车头朝上），symbol 图层 icon-rotate 随航向旋转
    static func carIcon(color: UIColor) -> UIImage {
        let size = CGSize(width: 40, height: 40)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 3
        fmt.opaque = false
        return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            let c = ctx.cgContext
            // 车底投影
            c.setShadow(offset: CGSize(width: 0, height: 2), blur: 3,
                        color: UIColor.black.withAlphaComponent(0.5).cgColor)
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: 10, y: 5, width: 20, height: 30), cornerRadius: 7).fill()
            c.setShadow(offset: .zero, blur: 0, color: nil)
            // 四轮
            UIColor(white: 0.08, alpha: 0.9).setFill()
            for (x, y) in [(6.5, 10.0), (30.0, 10.0), (6.5, 24.5), (30.0, 24.5)] {
                UIBezierPath(roundedRect: CGRect(x: x, y: y, width: 3.5, height: 6.5), cornerRadius: 1.5).fill()
            }
            // 前挡风玻璃
            UIColor(white: 1.0, alpha: 0.88).setFill()
            UIBezierPath(roundedRect: CGRect(x: 13, y: 9, width: 14, height: 7), cornerRadius: 2.5).fill()
            // 后窗
            UIColor(white: 1.0, alpha: 0.45).setFill()
            UIBezierPath(roundedRect: CGRect(x: 14, y: 26.5, width: 12, height: 4.5), cornerRadius: 2).fill()
            // 车头灯
            UIColor(white: 1.0, alpha: 0.95).setFill()
            UIBezierPath(roundedRect: CGRect(x: 12, y: 5.5, width: 4, height: 2), cornerRadius: 1).fill()
            UIBezierPath(roundedRect: CGRect(x: 24, y: 5.5, width: 4, height: 2), cornerRadius: 1).fill()
        }
    }
}
