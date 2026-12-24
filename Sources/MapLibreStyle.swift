import Foundation
import CoreLocation

// MARK: - MapLibre 样式生成器（逐字移植 route-map-studio/themes.ts + mapStyle.ts）
//
// 底图：OpenFreeMap 的 OpenMapTiles 矢量瓦片 + AWS Terrain Tiles（terrarium DEM）
// 不放任何底图文字图层，避免逐帧标注碰撞重排闪烁；全部图层由本文件生成 style JSON。

typealias JObj = [String: Any]
typealias JArr = [Any]

// MARK: - 主题模型

struct LabTheme {
    let id: String
    let bg: String, bgRgb: String, accent: String, head: String, halo: String
    let trace: [String]
    let ink: String
    let residential: String, green: String, water: String, waterEdge: String, waterway: String
    let roadMinor: String, roadMajor: String, roadGlow: String, highway: String, rail: String
    let building: [String]
    let buildingOpacity: Double
    let stopIdle: String
    let sky: [String: String]
    let light: String

    // 可选画法开关
    let flat: Bool
    let text: String
    let lightIntensity: Double
    let roadCase: String?
    let traceCase: String?
    let grid: String?
    let buildingOutline: String?
    let buildingScale: Double
    let headIcon: Bool
    let terrain: LabTerrain?

    // HUD 字段（对齐 themes.ts）
    let glass: [String]        // 卡片渐变 rgb 二元组
    let hudShadow: String      // 卡片投影 CSS（SwiftUI 侧解析）
    let vignette: Double       // 四角压暗强度
    let paper: Bool            // 纸张纹理
    let tiltShift: Bool        // 移轴模糊

    init(_ d: [String: Any]) {
        id = d["id"] as! String
        bg = d["bg"] as! String; bgRgb = d["bgRgb"] as! String
        accent = d["accent"] as! String; head = d["head"] as! String; halo = d["halo"] as! String
        trace = d["trace"] as! [String]
        ink = d["ink"] as! String
        residential = d["residential"] as! String; green = d["green"] as! String
        water = d["water"] as! String; waterEdge = d["waterEdge"] as! String; waterway = d["waterway"] as! String
        roadMinor = d["roadMinor"] as! String; roadMajor = d["roadMajor"] as! String
        roadGlow = d["roadGlow"] as! String; highway = d["highway"] as! String; rail = d["rail"] as! String
        building = d["building"] as! [String]
        buildingOpacity = d["buildingOpacity"] as? Double ?? 1
        stopIdle = d["stopIdle"] as! String
        sky = d["sky"] as! [String: String]
        light = d["light"] as! String

        flat = d["flat"] as? Bool ?? false
        text = d["text"] as? String ?? "#ffffff"
        lightIntensity = d["lightIntensity"] as? Double ?? 0.32
        roadCase = d["roadCase"] as? String
        traceCase = d["traceCase"] as? String
        grid = d["grid"] as? String
        buildingOutline = d["buildingOutline"] as? String
        buildingScale = d["buildingScale"] as? Double ?? 1
        headIcon = (d["headIcon"] as? String) == "car"

        // HUD 字段（缺省值对齐 themes.ts 前 6 套霓虹画法）
        glass = d["glass"] as? [String] ?? ["20,30,50", "8,12,24"]
        hudShadow = d["shadow"] as? String ?? "0 12px 40px rgba(0,0,0,0.55)"
        vignette = d["vignette"] as? Double ?? 0.55
        paper = d["paper"] as? Bool ?? false
        tiltShift = d["tiltShift"] as? Bool ?? false

        if let td = d["terrain"] as? [String: Any] {
            var rel: [(Double, String)] = []
            for pair in td["relief"] as? [[Any]] ?? [] {
                if pair.count >= 2, let h = pair[0] as? Double, let c = pair[1] as? String { rel.append((h, c)) }
                else if pair.count >= 2, let h = pair[0] as? Int, let c = pair[1] as? String { rel.append((Double(h), c)) }
            }
            terrain = LabTerrain(exaggeration: td["exaggeration"] as? Double ?? 1,
                                 shadow: td["shadow"] as? String ?? "#000000",
                                 highlight: td["highlight"] as? String ?? "#ffffff",
                                 relief: rel)
        } else { terrain = nil }
    }
}

struct LabTerrain {
    let exaggeration: Double
    let shadow: String
    let highlight: String
    let relief: [(Double, String)]
}

// MARK: - 12 套主题（逐字对齐 themes.ts）

enum LabThemes {
    static let all: [LabTheme] = [
        LabTheme(["id":"cyan","bg":"#03060c","bgRgb":"3,6,12","accent":"#00f2fe","head":"#00f2fe","halo":"#0090ff",
            "trace":["rgba(0,150,255,0.55)","#00d4ff","#00f2fe","#e8ffff"],"ink":"200,230,255",
            "residential":"#070c16","green":"#06150f","water":"#06192c","waterEdge":"#11466e","waterway":"#0d3556",
            "roadMinor":"#152236","roadMajor":"#21405f","roadGlow":"#0e2a46","highway":"#2c5a83","rail":"#1b2a3e",
            "building":["#0a1424","#10233d","#17375c"],"buildingOpacity":0.88,"stopIdle":"#0b2236",
            "sky":["sky":"#020409","horizon":"#0a2236","fog":"#050b16"],"glass":["14,30,52","6,12,24"],"light":"#9fe6ff"]),

        LabTheme(["id":"neon","bg":"#07030f","bgRgb":"7,3,15","accent":"#ff2bd6","head":"#00f0ff","halo":"#8a2bff",
            "trace":["rgba(120,40,255,0.6)","#b04bff","#ff2bd6","#ffe6fb"],"ink":"230,205,255",
            "residential":"#0d0619","green":"#0a0a1c","water":"#0a0b2e","waterEdge":"#3b2a9a","waterway":"#251a70",
            "roadMinor":"#1d1036","roadMajor":"#5a1f78","roadGlow":"#3a0f55","highway":"#00b8d4","rail":"#2a1846",
            "building":["#120a22","#26103f","#46176a"],"buildingOpacity":0.9,"grid":"#2c1450","stopIdle":"#1d0b33",
            "sky":["sky":"#05020b","horizon":"#3a0f55","fog":"#0d0519"],"glass":["36,14,58","12,6,24"],"light":"#e0a8ff"]),

        LabTheme(["id":"hologram","bg":"#010806","bgRgb":"1,8,6","accent":"#39ffb0","head":"#39ffb0","halo":"#00ff9c",
            "trace":["rgba(0,255,156,0.5)","#00ffa0","#39ffb0","#eafff5"],"ink":"190,255,225",
            "residential":"#020c09","green":"#021008","water":"#021418","waterEdge":"#0f5a55","waterway":"#0a3d3a",
            "roadMinor":"#0b2a20","roadMajor":"#16604a","roadGlow":"#0a3a2a","highway":"#22a07a","rail":"#0e3326",
            "building":["#03140f","#063a2a","#0b6a4c"],"buildingOpacity":0.35,"buildingOutline":"#1fdc9a","grid":"#0b3426","stopIdle":"#03241a",
            "sky":["sky":"#000403","horizon":"#06301f","fog":"#020c08"],"glass":["6,40,30","2,14,10"],"light":"#b0ffd8"]),

        LabTheme(["id":"blueprint","bg":"#0a2340","bgRgb":"10,35,64","accent":"#ff8a3d","head":"#ff8a3d","halo":"#ff6a00",
            "trace":["rgba(255,140,60,0.6)","#ff8a3d","#ffb27a","#ffffff"],"ink":"220,235,255",
            "residential":"#0c2747","green":"#0d2b4a","water":"#081c35","waterEdge":"#8fb4e0","waterway":"#6f97c8",
            "roadMinor":"#33588a","roadMajor":"#9cbbe6","roadGlow":"#1a3f6e","highway":"#e6f0ff","rail":"#5a7fae",
            "building":["#0e2c50","#163a66","#1f4b80"],"buildingOpacity":0.55,"buildingOutline":"#7fa3d6","grid":"#16375e","stopIdle":"#123660",
            "sky":["sky":"#081d36","horizon":"#1b4675","fog":"#0a2340"],"glass":["16,48,86","8,28,52"],"light":"#ffffff"]),

        LabTheme(["id":"xhs","bg":"#0a0506","bgRgb":"10,5,6","accent":"#ff2442","head":"#ff2442","halo":"#ff2442",
            "trace":["rgba(255,36,66,0.5)","#ff2442","#ff5c74","#fff0f2"],"ink":"255,220,225",
            "residential":"#120809","green":"#0b0a08","water":"#0e0a12","waterEdge":"#3a1a22","waterway":"#2a1218",
            "roadMinor":"#1e1012","roadMajor":"#4a1c24","roadGlow":"#300c14","highway":"#7a2a36","rail":"#24121a",
            "building":["#140a0c","#2a1216","#4a1a22"],"buildingOpacity":0.9,"stopIdle":"#2a0c12",
            "sky":["sky":"#060203","horizon":"#3a0c16","fog":"#100608"],"glass":["48,16,22","16,6,8"],"light":"#ffc0c8"]),

        LabTheme(["id":"day","bg":"#eef1f4","bgRgb":"238,241,244","accent":"#2f7cf6","head":"#2f7cf6","halo":"#2f7cf6",
            "trace":["#8fb8ff","#5a9bff","#2f7cf6","#1f5fd6"],"ink":"70,85,105","flat":true,"text":"#1d2a3a","lightIntensity":0.4,
            "residential":"#e6e9ee","green":"#cfe8c4","water":"#a9d3f2","waterEdge":"#8cc0e6","waterway":"#a9d3f2",
            "roadMinor":"#ffffff","roadMajor":"#ffffff","roadGlow":"#d0d6de","highway":"#ffe08a","rail":"#c3cad3",
            "building":["#e3e6eb","#d7dce3","#c9d0da"],"buildingOpacity":0.95,"roadCase":"#d0d6de","traceCase":"#ffffff","stopIdle":"#ffffff",
            "sky":["sky":"#cfe6fa","horizon":"#f4f7fa","fog":"#eef1f4"],"glass":["255,255,255","244,247,250"],"shadow":"0 10px 28px rgba(30,50,80,0.18)","vignette":0.08,"light":"#ffffff"]),

        LabTheme(["id":"mini","bg":"#dfe8d8","bgRgb":"223,232,216","accent":"#ef476f","head":"#ef476f","halo":"#ef476f",
            "trace":["#ff9fb5","#ff7096","#ef476f","#d6335a"],"ink":"80,80,70","flat":true,"text":"#2a2a2a","lightIntensity":0.45,
            "residential":"#e9e4d6","green":"#a9d58a","water":"#7cc6e8","waterEdge":"#5fb0d6","waterway":"#7cc6e8",
            "roadMinor":"#f6f3ec","roadMajor":"#ffffff","roadGlow":"#c7bfae","highway":"#ffd166","rail":"#b9b09d",
            "building":["#ffb4a2","#ffd166","#6cc5b0"],"buildingOpacity":1,"roadCase":"#c7bfae","traceCase":"#ffffff","headIcon":"car","stopIdle":"#ffffff",
            "sky":["sky":"#bfe3f7","horizon":"#f7f3e8","fog":"#dfe8d8"],"glass":["255,255,255","246,244,238"],"shadow":"0 10px 28px rgba(60,60,40,0.2)","vignette":0.2,"tiltShift":true,"light":"#fffaf0"]),

        LabTheme(["id":"vintage","bg":"#ead9b5","bgRgb":"234,217,181","accent":"#b33a2b","head":"#b33a2b","halo":"#b33a2b",
            "trace":["#d98a7e","#c65a4a","#b33a2b","#8f2a1e"],"ink":"110,85,55","flat":true,"text":"#3b2a18","lightIntensity":0.15,"buildingScale":0.3,
            "residential":"#e2cc9f","green":"#cfc792","water":"#b8c9b5","waterEdge":"#7d6a4a","waterway":"#a9bba5",
            "roadMinor":"#e9d8b0","roadMajor":"#f4e8cc","roadGlow":"#7d5f3a","highway":"#e8c27a","rail":"#8a6f4a",
            "building":["#dcc49a","#cfb487","#c2a373"],"buildingOpacity":1,"buildingOutline":"#7d5f3a","roadCase":"#7d5f3a","traceCase":"#4a3420","stopIdle":"#f4e8cc",
            "sky":["sky":"#e8d6ae","horizon":"#f1e3c2","fog":"#ead9b5"],"glass":["246,236,212","236,222,190"],"shadow":"0 10px 26px rgba(90,60,25,0.25)","vignette":0.35,"paper":true,"light":"#fff3d6"]),

        LabTheme(["id":"ink","bg":"#fbfaf6","bgRgb":"251,250,246","accent":"#e63b2e","head":"#e63b2e","halo":"#e63b2e",
            "trace":["#f08a80","#ec5d50","#e63b2e","#c42a1e"],"ink":"60,60,60","flat":true,"text":"#141414","lightIntensity":0.5,"buildingScale":0.6,
            "residential":"#f3f1ea","green":"#e7eedc","water":"#e3ecef","waterEdge":"#222222","waterway":"#c9d6db",
            "roadMinor":"#bdbab0","roadMajor":"#ffffff","roadGlow":"#222222","highway":"#ffffff","rail":"#555555",
            "building":["#ffffff","#f7f7f4","#f0efe9"],"buildingOpacity":1,"buildingOutline":"#222222","roadCase":"#222222","traceCase":"#222222","stopIdle":"#ffffff",
            "sky":["sky":"#ffffff","horizon":"#fbfaf6","fog":"#fbfaf6"],"glass":["255,255,255","250,250,246"],"shadow":"0 0 0 2px #222222, 6px 6px 0 rgba(20,20,20,0.85)","vignette":0,"paper":true,"light":"#ffffff"]),

        LabTheme(["id":"toon","bg":"#f4e7c8","bgRgb":"244,231,200","accent":"#ff6b4a","head":"#ff6b4a","halo":"#ff6b4a",
            "trace":["#ffb199","#ff8a65","#ff6b4a","#ff5a36"],"ink":"120,88,60","flat":true,"text":"#4a3020","lightIntensity":0.18,"buildingScale":0.45,
            "residential":"#f0dcae","green":"#bcd98c","water":"#8fcfe6","waterEdge":"#5a9fbf","waterway":"#7cc0dc",
            "roadMinor":"#fff8e6","roadMajor":"#ffffff","roadGlow":"#c9a77a","highway":"#ffd36b","rail":"#c9a77a",
            "building":["#f7d6a8","#f2b8a2","#a9cfe8"],"buildingOpacity":1,"buildingOutline":"#c49a68","roadCase":"#c9a77a","traceCase":"#5a3a22","headIcon":"car","stopIdle":"#fff3d6",
            "sky":["sky":"#bfe3f2","horizon":"#fff6df","fog":"#f4e7c8"],"glass":["255,251,240","250,240,215"],"shadow":"0 10px 28px rgba(110,70,30,0.22)","vignette":0.12,"paper":true,"light":"#ffffff"]),

        LabTheme(["id":"terrain","bg":"#e8e2cf","bgRgb":"232,226,207","accent":"#ff5a1f","head":"#ff5a1f","halo":"#ff5a1f",
            "trace":["rgba(255,90,31,0.65)","#ff7a3d","#ff5a1f","#fff1e6"],"ink":"60,70,55","flat":true,"text":"#2a3326","lightIntensity":0.35,
            "residential":"#d9ceb2","green":"#b9cf98","water":"#86b9d0","waterEdge":"#5f97b3","waterway":"#79aecb",
            "roadMinor":"#f7f3e8","roadMajor":"#fffaf0","roadGlow":"#b9ab8c","highway":"#ffd27a","rail":"#a89c80",
            "building":["#ece5d4","#ddd2ba","#cbbd9d"],"buildingOpacity":0.95,"roadCase":"#b9ab8c","traceCase":"#ffffff","stopIdle":"#fffaf0",
            "sky":["sky":"#a9cbe0","horizon":"#efe9d8","fog":"#e8e2cf"],"light":"#fff6e0",
            "glass":["250,248,240","236,232,218"],"shadow":"0 10px 30px rgba(40,50,30,0.25)","vignette":0.18,
            "terrain":["exaggeration":1.6,"shadow":"#5b4a30","highlight":"#fffdf5",
                "relief":[[0,"#c9d6a6"],[200.0,"#d8dcae"],[400.0,"#e3d5a3"],[800.0,"#d6bd8e"],[1500.0,"#c6ad8c"],[3000.0,"#eeeae0"]]]]),

        LabTheme(["id":"terrainNight","bg":"#05070b","bgRgb":"5,7,11","accent":"#ffb347","head":"#ffb347","halo":"#ff7a00",
            "trace":["rgba(255,122,0,0.5)","#ff9a1f","#ffb347","#fff4d6"],"ink":"220,215,200",
            "residential":"#0b0f16","green":"#0a120e","water":"#06111e","waterEdge":"#1b3550","waterway":"#123049",
            "roadMinor":"#1a2230","roadMajor":"#34465f","roadGlow":"#1a2638","highway":"#6a5530","rail":"#1c2432",
            "building":["#121a26","#1c283a","#a87a35"],"buildingOpacity":0.92,"stopIdle":"#1a2230",
            "sky":["sky":"#020306","horizon":"#1a2236","fog":"#05070b"],"light":"#ffd9a0",
            "glass":["20,26,36","8,10,16"],"vignette":0.55,
            "terrain":["exaggeration":1.6,"shadow":"#000000","highlight":"#3a4a66",
                "relief":[[0,"#0b1018"],[300.0,"#101722"],[600.0,"#151d2a"],[1200.0,"#1b2433"],[3000.0,"#2a3344"]]]]),
    ]

    static func theme(id: String) -> LabTheme {
        all.first { $0.id == id } ?? all[0]
    }
}

// MARK: - buildStyle 图层栈（逐字移植 mapStyle.ts）

enum MapLibreStyleBuilder {

    static let tiles = "https://tiles.openfreemap.org/planet/20261101_080013_pt/{z}/{x}/{y}.pbf"
    static let dem = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"
    static let glyphs = "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf"
    /// 高德栅格瓦片（GCJ-02，无需 key）：style=8 为带路名道路网；与国内轨迹同源，零偏移。
    static let amapTiles: [String] = (1...4).map {
        "https://webrd0\($0).is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x={x}&y={y}&z={z}"
    }

    /// '#rrggbb' → 'rgba(r,g,b,a)'（移植 themes.ts alpha）
    static func alpha(_ hex: String, _ a: Double) -> String {
        guard hex.hasPrefix("#"), hex.count == 7 else { return hex }
        let n = Int(hex.dropFirst(), radix: 16) ?? 0
        return "rgba(\((n >> 16) & 255),\((n >> 8) & 255),\(n & 255),\(a))"
    }

    private static func byZoom(_ pairs: [Any]) -> JArr {
        ["interpolate", ["exponential", 1.5], ["zoom"]] + pairs
    }
    private static func classIn(_ classes: [String]) -> JArr {
        ["match", ["get", "class"], classes, true, false]
    }

    /// 生成完整 style JSON 字典（route 为 GeoJSON FeatureCollection 字典）
    /// basemap=.amap 用高德 GCJ-02 栅格底图（零偏移、极流畅）；.vector 用 OpenFreeMap 矢量（12 主题艺术效果）
    static func build(theme t: LabTheme, route: JObj, grid: JObj,
                      basemap: MapBasemap = .amap) -> JObj {
        var layers: JArr = []
        let isAmap = (basemap == .amap)

        layers.append(["id": "bg", "type": "background", "paint": ["background-color": t.bg]])

        // 高德栅格底图：单张 raster 图层，暗色主题压暗降饱和以贴合霓虹氛围；无矢量瓦片 tessellation / 3D 楼群 / hillshade
        if isAmap {
            let dark = !t.flat
            layers.append(["id": "amap-base", "type": "raster", "source": "amap",
                "paint": [
                    "raster-brightness-min": dark ? 0.06 : 0.0,
                    "raster-brightness-max": dark ? 0.52 : 1.0,
                    "raster-saturation": dark ? -0.35 : -0.05,
                    "raster-contrast": dark ? 0.22 : 0.0,
                    "raster-opacity": dark ? 0.92 : 1.0,
                ]])
            if let gridColor = t.grid {
                layers.append(["id":"grid","type":"line","source":"grid","paint":["line-color":gridColor,"line-width":1.2,"line-opacity":0.75]])
            }
            return buildOverlayLayers(theme: t, layers: layers,
                                      sources: amapSources(t: t, route: route, grid: grid))
        }

        if let tr = t.terrain {
            var relief: JArr = ["interpolate", ["linear"], ["elevation"]]
            for (h, c) in tr.relief { relief.append(contentsOf: [h, c]) }
            layers.append(["id": "relief", "type": "color-relief", "source": "dem",
                           "paint": ["color-relief-color": relief]])
        }

        layers.append(contentsOf: [
            ["id":"residential","type":"fill","source":"omt","source-layer":"landuse","filter":classIn(["residential","commercial","retail"]),"paint":["fill-color":t.residential,"fill-opacity":0.8]],
            ["id":"green","type":"fill","source":"omt","source-layer":"landcover","filter":classIn(["grass","wood","farmland"]),"paint":["fill-color":t.green,"fill-opacity":0.9]],
            ["id":"park","type":"fill","source":"omt","source-layer":"park","paint":["fill-color":t.green,"fill-opacity":0.9]],
            ["id":"water","type":"fill","source":"omt","source-layer":"water","paint":["fill-color":t.water]],
            ["id":"water-edge","type":"line","source":"omt","source-layer":"water","paint":["line-color":t.waterEdge,"line-width":1.2,"line-opacity":0.8]],
            ["id":"waterway","type":"line","source":"omt","source-layer":"waterway","paint":["line-color":t.waterway,"line-width":byZoom([12,0.8,16,3])]],
        ])

        if t.terrain != nil {
            layers.append(["id":"hillshade","type":"hillshade","source":"dem-shade",
                "paint":["hillshade-shadow-color":t.terrain!.shadow,"hillshade-highlight-color":t.terrain!.highlight,
                         "hillshade-accent-color":t.terrain!.shadow,"hillshade-exaggeration":0.55]])
        }
        if let gridColor = t.grid {
            layers.append(["id":"grid","type":"line","source":"grid","paint":["line-color":gridColor,"line-width":1.2,"line-opacity":0.75]])
        }

        let majors = ["primary","secondary","tertiary","trunk","motorway"]
        layers.append(contentsOf: [
            ["id":"road-minor","type":"line","source":"omt","source-layer":"transportation","filter":classIn(["minor","service","track"]),
             "layout":["line-cap":"round","line-join":"round"],"paint":["line-color":t.roadMinor,"line-width":byZoom([13,0.4,15,1.2,17,3])]],
            ["id":"rail","type":"line","source":"omt","source-layer":"transportation","filter":classIn(["rail","transit"]),
             "paint":["line-color":t.rail,"line-width":byZoom([12,0.6,16,1.6]),"line-dasharray":[3,2]]],
        ])

        if let roadCase = t.roadCase {
            layers.append(["id":"road-major-case","type":"line","source":"omt","source-layer":"transportation","filter":classIn(majors),
                "layout":["line-cap":"round","line-join":"round"],"paint":["line-color":roadCase,"line-width":byZoom([12,2,15,5,17,11])]])
        } else if !t.flat {
            layers.append(["id":"road-major-glow","type":"line","source":"omt","source-layer":"transportation","filter":classIn(majors),
                "layout":["line-cap":"round","line-join":"round"],"paint":["line-color":t.roadGlow,"line-width":byZoom([12,2,15,7,17,16]),"line-blur":4,"line-opacity":0.7]])
        }

        layers.append(contentsOf: [
            ["id":"road-major","type":"line","source":"omt","source-layer":"transportation","filter":classIn(["primary","secondary","tertiary"]),
             "layout":["line-cap":"round","line-join":"round"],"paint":["line-color":t.roadMajor,"line-width":t.roadCase != nil ? byZoom([12,1.2,15,3.4,17,8]) : byZoom([12,0.7,15,2,17,5])]],
            ["id":"road-highway","type":"line","source":"omt","source-layer":"transportation","filter":classIn(["trunk","motorway"]),
             "layout":["line-cap":"round","line-join":"round"],"paint":["line-color":t.highway,"line-width":t.roadCase != nil ? byZoom([11,1.4,15,3.8,17,9]) : byZoom([11,1,15,3,17,7])]],
        ])

        if let outline = t.buildingOutline {
            layers.append(["id":"building-outline","type":"line","source":"omt","source-layer":"building","minzoom":13,
                "paint":["line-color":outline,"line-width":1,"line-opacity":0.55]])
        }
        layers.append(["id":"buildings","type":"fill-extrusion","source":"omt","source-layer":"building","minzoom":13,
            "paint":[
                "fill-extrusion-color":["interpolate",["linear"],["coalesce",["get","render_height"],10],
                    0,t.building[0],60,t.building[1],180,t.building[2]],
                "fill-extrusion-height":["*",["coalesce",["get","render_height"],10],t.buildingScale],
                "fill-extrusion-base":["*",["coalesce",["get","render_min_height"],0],t.buildingScale],
                "fill-extrusion-opacity":t.buildingOpacity]])

        return buildOverlayLayers(theme: t, layers: layers,
                                  sources: vectorSources(t: t, route: route, grid: grid))
    }

    /// 高德栅格底图的 sources（GCJ-02 瓦片 + 轨迹/流光/车头/站点/网格 GeoJSON）
    private static func amapSources(t: LabTheme, route: JObj, grid: JObj) -> JObj {
        var s = overlaySources(route: route, grid: grid)
        s["amap"] = ["type":"raster","tiles":amapTiles,"tileSize":256,"maxzoom":19,
                     "attribution":"© 高德地图 AutoNavi"]
        return s
    }

    /// OpenFreeMap 矢量底图的 sources
    private static func vectorSources(t: LabTheme, route: JObj, grid: JObj) -> JObj {
        var s = overlaySources(route: route, grid: grid)
        s["omt"] = ["type":"vector","tiles":[tiles],"minzoom":0,"maxzoom":14,
                    "attribution":"© OpenMapTiles © OpenStreetMap contributors"]
        if t.terrain != nil {
            s["dem"] = ["type":"raster-dem","tiles":[dem],"tileSize":256,"encoding":"terrarium","maxzoom":15,
                        "attribution":"Terrain Tiles © Mapzen"]
            s["dem-shade"] = s["dem"]
        }
        return s
    }

    /// 轨迹与 HUD 共用的 GeoJSON sources。
    /// tolerance 0.5 + maxzoom 17：亚像素级简化，视觉与 tolerance:0 无差，但逐帧 tessellation 开销大幅下降。
    private static func overlaySources(route: JObj, grid: JObj) -> JObj {
        [
            "grid": ["type":"geojson","data":grid,"tolerance":0.5,"maxzoom":17],
            "route-full": ["type":"geojson","data":route,"tolerance":0.5,"maxzoom":17],
            "trace": ["type":"geojson","data":route,"lineMetrics":true,"tolerance":0.5,"maxzoom":17],
            "flow": ["type":"geojson","data":emptyFC(),"lineMetrics":true,"tolerance":0.5,"maxzoom":17],
            "head": ["type":"geojson","data":emptyFC(),"tolerance":0.5,"maxzoom":17],
            "stops": ["type":"geojson","data":emptyFC(),"tolerance":0.5,"maxzoom":17],
        ]
    }

    /// 轨迹 / 流光 / 站点 / 车头图层（两种底图共用），拼到传入的 layers 上并返回完整 style
    private static func buildOverlayLayers(theme t: LabTheme,
                                           layers base: JArr, sources: JObj) -> JObj {
        var layers = base
        let off: Double = t.headIcon ? 3.6 : 0.9
        let lit: JArr = ["==", ["get", "lit"], 1]
        let textColor = t.text

        let ghostColor = t.traceCase ?? t.trace[1]
        layers.append(["id":"route-ghost","type":"line","source":"route-full",
            "layout":["line-cap":"round","line-join":"round"],
            "paint":["line-color":ghostColor,"line-opacity":t.flat ? 0.55 : 0.32,"line-width":3,"line-dasharray":[1.2,1.6]]])

        if let tCase = t.traceCase {
            layers.append(["id":"trace-case","type":"line","source":"trace","layout":["line-cap":"round","line-join":"round"],"paint":["line-color":tCase,"line-width":13]])
        }
        if !t.flat {
            layers.append(contentsOf: [
                ["id":"trace-halo","type":"line","source":"trace","layout":["line-cap":"round","line-join":"round"],"paint":["line-color":t.halo,"line-width":34,"line-blur":22,"line-opacity":0.32]],
                ["id":"trace-glow","type":"line","source":"trace","layout":["line-cap":"round","line-join":"round"],"paint":["line-color":t.trace[1],"line-width":13,"line-blur":5,"line-opacity":0.7]],
            ])
        }
        // line-gradient 是 paint 属性（style spec）；此前放在图层顶层被原生解析器忽略，
        // 导致 paint 里没有 line-color，trace-core 退化成默认黑线。已移入 paint。
        layers.append(["id":"trace-core","type":"line","source":"trace","layout":["line-cap":"round","line-join":"round"],
            "paint":["line-width":t.flat ? 7.5 : 4.5,
                     "line-gradient":["interpolate",["linear"],["line-progress"],0,t.trace[0],0.55,t.trace[1],0.92,t.trace[2],1,t.trace[3]]]])

        if !t.flat {
            layers.append(["id":"flow-glow","type":"line","source":"flow","layout":["line-cap":"round","line-join":"round"],
                "paint":["line-width":16,"line-blur":8,
                         "line-gradient":["interpolate",["linear"],["line-progress"],0,alpha(t.trace[2],0),1,alpha(t.trace[2],0.9)]]])
        }
        layers.append(["id":"flow-core","type":"line","source":"flow","layout":["line-cap":"round","line-join":"round"],
            "paint":["line-width":5,
                     "line-gradient":["interpolate",["linear"],["line-progress"],0,"rgba(255,255,255,0)",0.7,alpha(t.trace[3],0.8),1,"#ffffff"]]])

        layers.append(contentsOf: [
            ["id":"stop-burst","type":"circle","source":"stops","paint":["circle-radius":["get","br"],"circle-color":"rgba(0,0,0,0)","circle-stroke-color":t.accent,"circle-stroke-width":3,"circle-stroke-opacity":["get","bo"],"circle-pitch-alignment":"map"]],
            ["id":"stop-dot","type":"circle","source":"stops","paint":["circle-radius":8,"circle-color":["case",lit,t.accent,t.stopIdle],"circle-stroke-color":["case",lit,"#ffffff",alpha(t.trace[1],0.6)],"circle-stroke-width":2.5,"circle-pitch-alignment":"map"]],
            ["id":"stop-label","type":"symbol","source":"stops",
             "layout":["text-field":["get","name"],"text-font":["Noto Sans Bold"],"text-size":30,"text-anchor":["get","anchor"],
                 "text-offset":["match",["get","anchor"],"left",["literal",[off,0]],"right",["literal",[-off,0]],"top",["literal",[0,off]],["literal",[0,-off]]],
                 "text-allow-overlap":true,"text-ignore-placement":true],
             "paint":["text-color":["case",lit,textColor,"rgba(\(t.ink),0.75)"],"text-opacity":["get","lo"],
                 "text-halo-color":"rgba(\(t.bgRgb),0.9)","text-halo-width":2.5]],
        ])

        // 车头（对齐 mapStyle.ts：按主题 headIcon 二选一）
        if t.headIcon {
            // 车模主题（mini / toon）：地面投影 + 俯视小车图标（icon-rotate 吃航向）
            layers.append(["id":"head-shadow","type":"circle","source":"head","filter":["==",["get","kind"],"shadow"],
                "paint":["circle-radius":15,"circle-color":"#000000","circle-opacity":0.28,"circle-blur":0.6,"circle-pitch-alignment":"map"]])
            layers.append(["id":"head-car","type":"symbol","source":"head",
                "filter":["==",["get","kind"],"car"],
                "layout":["icon-image":"car-head","icon-size":1.0,
                          "icon-rotate":["get","hd"],
                          "icon-rotation-alignment":"map",
                          "icon-pitch-alignment":"viewport",
                          "icon-allow-overlap":true,"icon-ignore-placement":true],
                "paint":["icon-opacity":1]])
        } else {
            // 其余主题：贴地呼吸波纹 + 发光核心（head-glow 仅非 flat；head-core 白芯描边）
            layers.append(["id":"head-ring","type":"circle","source":"head","filter":["==",["get","kind"],"ring"],
                "paint":["circle-radius":["get","rr"],"circle-color":alpha(t.head,0.08),"circle-stroke-color":t.head,
                         "circle-stroke-width":2.5,"circle-stroke-opacity":["get","ro"],"circle-opacity":["get","ro"],"circle-pitch-alignment":"map"]])
            if !t.flat {
                layers.append(["id":"head-glow","type":"circle","source":"head","filter":["==",["get","kind"],"core"],
                    "paint":["circle-radius":26,"circle-color":t.head,"circle-opacity":0.45,"circle-blur":1]])
            }
            layers.append(["id":"head-core","type":"circle","source":"head","filter":["==",["get","kind"],"core"],
                "paint":["circle-radius":8,"circle-color":"#ffffff","circle-stroke-color":t.head,"circle-stroke-width":3.5]])
        }

        // 车模主题：站名层挪到最顶（对齐原项目 `if (t.headIcon)` 的 splice/push），
        // 小车开到站前不盖住站名文字。
        if t.headIcon,
           let i = layers.firstIndex(where: { ($0 as? JObj)?["id"] as? String == "stop-label" }) {
            let labelLayer = layers.remove(at: i)
            layers.append(labelLayer)
        }

        // MapLibre Native iOS 7.1 未实现 terrain / sky 顶层对象（官方特性表：iOS ✘），
        // 写进去只会被忽略或导致样式告警——这里不写；地形主题仍保留 DEM 的 color-relief / hillshade 呈现浮雕质感。
        return [
            "version": 8,
            "glyphs": glyphs,
            "sources": sources,
            "layers": layers,
            "light": ["anchor":"map","position":[1.4,210,35],"color":t.light,"intensity":t.lightIntensity],
        ]
    }

    static func emptyFC() -> JObj { ["type":"FeatureCollection","features":[] as JArr] }

    /// 坐标折线数组 → GeoJSON FeatureCollection（按断口分段）
    static func routeGeoJSON(segments: [[CLLocationCoordinate2D]]) -> JObj {
        var features: JArr = []
        for seg in segments where seg.count >= 2 {
            var coords: JArr = []
            for c in seg { coords.append([c.longitude, c.latitude]) }
            features.append(["type":"Feature","geometry":["type":"LineString","coordinates":coords],"properties":[:]])
        }
        return ["type":"FeatureCollection","features":features]
    }

    /// 地面网格：包围盒外扩约 0.03°，横纵约 240m 一格
    static func gridGeoJSON(coords: [CLLocationCoordinate2D]) -> JObj {
        guard let first = coords.first else { return emptyFC() }
        var w = first.longitude, e = first.longitude, s = first.latitude, n = first.latitude
        for c in coords { w = min(w, c.longitude); e = max(e, c.longitude); s = min(s, c.latitude); n = max(n, c.latitude) }
        let pad = 0.03
        var features: JArr = []
        var x = w - pad
        while x <= e + pad {
            features.append(["type":"Feature","geometry":["type":"LineString","coordinates":[[x,s-pad],[x,n+pad]]],"properties":[:]])
            x += 0.0025
        }
        var y = s - pad
        while y <= n + pad {
            features.append(["type":"Feature","geometry":["type":"LineString","coordinates":[[w-pad,y],[e+pad,y]]],"properties":[:]])
            y += 0.0022
        }
        return ["type":"FeatureCollection","features":features]
    }
}
