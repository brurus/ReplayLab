import Foundation
import CoreLocation

// MARK: - 帧状态 → GeoJSON（MLNShapeSource.shape 数据源）
//
// 逐帧把 ReplayTimeline 的纯函数帧状态转成 5 个 GeoJSON FeatureCollection：
// trace（已走线）、flow（流光）、head（车头波纹+核心）、stops（地标点亮）。

enum GeoJSONFactory {

    static func empty() -> JObj { MapLibreStyleBuilder.emptyFC() }

    /// 已走线：按断口分段，末点补当前车头位置
    static func trace(segments: [[CLLocationCoordinate2D]], head: CLLocationCoordinate2D) -> JObj {
        var segs = segments
        if !segs.isEmpty, !segs[segs.count - 1].isEmpty {
            segs[segs.count - 1][segs[segs.count - 1].count - 1] = head
        }
        return MapLibreStyleBuilder.routeGeoJSON(segments: segs)
    }

    /// 流光：多段亮光，带 line-progress 供 line-gradient 用
    static func flow(segments: [[CLLocationCoordinate2D]]) -> JObj {
        MapLibreStyleBuilder.routeGeoJSON(segments: segments)
    }

    /// 车头数据（对齐 timeline.ts headFc + mapStyle.ts head-* 条件图层）：
    ///  · 非车模主题：贴地双圈波纹 + 发光核心（head-glow + head-core）
    ///  · 车模主题（mini / toon）：贴地波纹 + 地面投影 + 小车图标点（icon-rotate 随航向）
    /// 各图层按 kind 过滤，由 style 按主题决定画哪一组。
    static func head(_ c: CLLocationCoordinate2D, phase: Double, heading: Double) -> JObj {
        // 贴地波纹：style 里 circle-pitch-alignment:"map" 让它压成地面椭圆
        let wave: (Double) -> JObj = { p in
            ["type":"Feature","geometry":["type":"Point","coordinates":[c.longitude,c.latitude]],
             "properties":["kind":"ring","rr":16+54*p,"ro":0.75*pow(1-p,1.6)]]
        }
        // 发光核心（原项目 head-core，带 hd 供车头朝向）
        let core: JObj = ["type":"Feature",
            "geometry":["type":"Point","coordinates":[c.longitude,c.latitude]],
            "properties":["kind":"core","hd":heading]]
        // 地面投影（circle pitch-alignment map 压成椭圆，垫在小车下面）
        let shadow: JObj = ["type":"Feature",
            "geometry":["type":"Point","coordinates":[c.longitude,c.latitude]],
            "properties":["kind":"shadow","hd":heading]]
        // 小车图标点
        let car: JObj = ["type":"Feature",
            "geometry":["type":"Point","coordinates":[c.longitude,c.latitude]],
            "properties":["kind":"car","hd":heading]]
        let p2 = (phase + 0.5).truncatingRemainder(dividingBy: 1)
        return ["type":"FeatureCollection","features":[wave(phase), wave(p2), core, shadow, car]]
    }

    /// 地标：点亮 + 冲击波 + 站名淡入淡出（逐字对齐 timeline.ts stopsFc）
    ///
    /// 原项目全部以「帧」为时间基准：since = (frame - reachFrame)/FPS，
    /// 冲击波 0.9s、半径 10+80×burstEase(cubic-out)、描边 0.9×(1-burst)；
    /// 站名：下一站 18 帧淡入、到达站 18 帧淡出，收尾拉高段全部淡入；
    /// 「地图站名」开关关掉时 lo=0。
    static func stops(stops: [ReplayTimeline.Stop], frame: Int,
                      activeStop: Int, pullK: Double, showLabels: Bool) -> JObj {
        let fps = ReplayTimeline.fps
        let labelFade = 18.0
        let clamp01: (Double) -> Double = { min(1, max(0, $0)) }
        let smoothstep: (Double) -> Double = { x in x * x * (3 - 2 * x) }
        let easeOutCubic: (Double) -> Double = { x in 1 - pow(1 - clamp01(x), 3) }
        let allIn = smoothstep(clamp01((pullK - 0.6) / 0.35))
        let anchorsOk: Set<String> = ["top", "bottom", "left", "right"]

        var features: JArr = []
        for i in 0..<stops.count {
            let s = stops[i]
            let since = Double(frame - s.reachFrame) / fps
            let reached = since >= 0
            let burst = reached ? clamp01(since / 0.9) : 1
            var lo = 0.0
            if i == activeStop + 1 {
                lo = activeStop < 0 ? 1 : clamp01(Double(frame - stops[activeStop].reachFrame) / labelFade)
            } else if i == activeStop {
                lo = 1 - clamp01(Double(frame - s.reachFrame) / labelFade)
            }
            lo = showLabels ? max(lo, allIn) : 0
            let anchor = anchorsOk.contains(s.anchor) ? s.anchor : "top"
            features.append(["type":"Feature",
                "geometry":["type":"Point","coordinates":[s.coord.longitude, s.coord.latitude]],
                "properties":[
                    "name": s.name,
                    "anchor": anchor,
                    "lit": reached ? 1 : 0,
                    "lo": lo,
                    "br": 10 + 80 * easeOutCubic(burst),
                    "bo": reached ? 0.9 * (1 - burst) : 0,
                ]])
        }
        return ["type":"FeatureCollection","features":features]
    }
}
