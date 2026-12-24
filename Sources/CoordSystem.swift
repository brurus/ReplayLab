import Foundation
import CoreLocation

// MARK: - 坐标系（WGS-84 / GCJ-02 / BD-09）与转换
//
// MapLibre + OpenFreeMap 底图是 WGS-84。国内导航 App 导出的 GPX（高德/百度）是
// GCJ-02（火星坐标）或 BD-09，直接按经纬度画到 WGS-84 底图上会偏移约 500–600m。
// 读取 GPX 时按 creater/文件名线索自动判定，并精确逆变换回 WGS-84 再渲染。

enum CoordSystem: String, CaseIterable, Identifiable {
    case auto
    case wgs84
    case gcj02
    case bd09

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动识别"
        case .wgs84: return "WGS-84（GPS / 国际底图）"
        case .gcj02: return "GCJ-02（高德 / 火星坐标）"
        case .bd09: return "BD-09（百度坐标）"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "自动"
        case .wgs84: return "WGS-84"
        case .gcj02: return "GCJ-02"
        case .bd09: return "BD-09"
        }
    }

    /// 解析实际使用的坐标系：显式选择直接生效；自动按 GPX creator / 文件名线索判定。
    /// 线索优先级：bd09/baidu → gcj02/amap/gaode/高德/zhudong-speed → wgs → 无 creator 且 [导航] 前缀 → 默认 WGS-84。
    static func resolved(_ choice: CoordSystem, text: String, fileName: String?) -> CoordSystem {
        if choice != .auto { return choice }
        let creator = creatorOf(text).lowercased()
        let name = (fileName ?? "").lowercased()
        if creator.contains("bd09") || creator.contains("baidu") || creator.contains("百度") || name.contains("bd09") {
            return .bd09
        }
        if creator.contains("wgs") || name.contains("wgs84") || name.contains("wgs-84") { return .wgs84 }
        if creator.contains("gcj") || creator.contains("amap") || creator.contains("gaode")
            || creator.contains("autonavi") || creator.contains("高德")
            || creator.contains("zhudong-speed") || name.contains("高德") {
            return .gcj02
        }
        if creator.isEmpty && name.contains("[导航]") { return .gcj02 }
        return .wgs84
    }

    /// 读 GPX 头的 creator 属性（只看前 800 字符，避免扫全文）
    static func creatorOf(_ text: String) -> String {
        let head = String(text.prefix(800))
        guard let re = try? NSRegularExpression(pattern: "creator\\s*=\\s*[\"']([^\"']+)[\"']"),
              let m = re.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)) else { return "" }
        return (head as NSString).substring(with: m.range(at: 1))
    }
}

enum ChinaCoord {
    private static let a = 6378245.0
    private static let ee = 0.00669342162296594323

    static func outOfChina(_ lat: Double, _ lon: Double) -> Bool {
        lon < 72.004 || lon > 137.8347 || lat < 0.8293 || lat > 55.8271
    }

    private static func tLat(_ x: Double, _ y: Double) -> Double {
        var r = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        r += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        r += (20.0 * sin(y * .pi) + 40.0 * sin(y / 3.0 * .pi)) * 2.0 / 3.0
        r += 160.0 * sin(y / 12.0 * .pi) + 320.0 * sin(y * .pi / 30.0) * 2.0 / 3.0
        return r
    }

    private static func tLon(_ x: Double, _ y: Double) -> Double {
        var r = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        r += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        r += (20.0 * sin(x * .pi) + 40.0 * sin(x / 3.0 * .pi)) * 2.0 / 3.0
        r += 150.0 * sin(x / 12.0 * .pi) + 300.0 * sin(x / 30.0 * .pi) * 2.0 / 3.0
        return r
    }

    /// WGS-84 → GCJ-02 的偏移量（度）
    static func delta(_ lat: Double, _ lon: Double) -> (dLat: Double, dLon: Double) {
        let dLat0 = tLat(lon - 105.0, lat - 35.0)
        let dLon0 = tLon(lon - 105.0, lat - 35.0)
        let rad = lat / 180.0 * .pi
        let magic = 1.0 - ee * sin(rad) * sin(rad)
        let sq = sqrt(magic)
        let dLat = dLat0 * 180.0 / ((a * (1.0 - ee)) / (magic * sq) * .pi)
        let dLon = dLon0 * 180.0 / (a / sq * cos(rad) * .pi)
        return (dLat, dLon)
    }

    /// WGS-84 → GCJ-02（正向模型，残差自检用）
    static func wgsToGCJ(_ lat: Double, _ lon: Double) -> (lat: Double, lon: Double) {
        if outOfChina(lat, lon) { return (lat, lon) }
        let d = delta(lat, lon)
        return (lat + d.dLat, lon + d.dLon)
    }

    /// GCJ-02 → WGS-84：对正向模型做定点牛顿迭代求逆，迭代到 1e-13°（≈0.01mm）收敛，上限 12 次
    static func gcjToWGS(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D {
        if outOfChina(lat, lon) { return CLLocationCoordinate2D(latitude: lat, longitude: lon) }
        var wLat = lat
        var wLon = lon
        for _ in 0..<12 {
            let d = delta(wLat, wLon)
            let nLat = lat - d.dLat
            let nLon = lon - d.dLon
            let stepLat = nLat - wLat
            let stepLon = nLon - wLon
            wLat = nLat
            wLon = nLon
            if abs(stepLat) < 1e-13 && abs(stepLon) < 1e-13 { break }
        }
        return CLLocationCoordinate2D(latitude: wLat, longitude: wLon)
    }

    /// GCJ-02 → BD-09（百度正向公式，残差自检用）
    static func bdFromGCJ(_ lat: Double, _ lon: Double) -> (lat: Double, lon: Double) {
        if outOfChina(lat, lon) { return (lat, lon) }
        let xPi = Double.pi * 3000.0 / 180.0
        let z = sqrt(lon * lon + lat * lat) + 0.00002 * sin(lat * xPi)
        let theta = atan2(lat, lon) + 0.000003 * cos(lon * xPi)
        return (z * sin(theta) + 0.006, z * cos(theta) + 0.0065)
    }

    /// BD-09 → GCJ-02：标准近似公式给初值，再按正向残差迭代修正，消除近似公式的米级误差
    static func bdToGCJ(_ lat: Double, _ lon: Double) -> (lat: Double, lon: Double) {
        if outOfChina(lat, lon) { return (lat, lon) }
        let xPi = Double.pi * 3000.0 / 180.0
        let x0 = lon - 0.0065
        let y0 = lat - 0.006
        let z0 = sqrt(x0 * x0 + y0 * y0) - 0.00002 * sin(y0 * xPi)
        let t0 = atan2(y0, x0) - 0.000003 * cos(x0 * xPi)
        var gLat = z0 * sin(t0)
        var gLon = z0 * cos(t0)
        for _ in 0..<8 {
            let f = bdFromGCJ(gLat, gLon)
            let eLat = lat - f.lat
            let eLon = lon - f.lon
            gLat += eLat
            gLon += eLon
            if abs(eLat) < 1e-13 && abs(eLon) < 1e-13 { break }
        }
        return (gLat, gLon)
    }

    /// BD-09 → GCJ-02 → WGS-84
    static func bdToWGS(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D {
        if outOfChina(lat, lon) { return CLLocationCoordinate2D(latitude: lat, longitude: lon) }
        let g = bdToGCJ(lat, lon)
        return gcjToWGS(g.lat, g.lon)
    }

    /// 逆变换回代残差（米）：P → WGS-84 → 正向回源坐标系，与原始 P 的球面偏差。
    /// GCJ-02 应在 0.01mm 以内；BD-09 迭代修正后同样在亚毫米级（境外 / WGS-84 恒为 0）。
    static func roundTripErrorMeters(lat: Double, lon: Double, from sys: CoordSystem) -> Double {
        var back: (lat: Double, lon: Double) = (lat, lon)
        switch sys {
        case .gcj02:
            let w = gcjToWGS(lat, lon)
            back = wgsToGCJ(w.latitude, w.longitude)
        case .bd09:
            let w = bdToWGS(lat, lon)
            let g = wgsToGCJ(w.latitude, w.longitude)
            back = bdFromGCJ(g.lat, g.lon)
        default:
            return 0
        }
        let rad = Double.pi / 180
        let dLat = (back.lat - lat) * rad
        let dLon = (back.lon - lon) * rad
        let x = pow(sin(dLat / 2), 2) + cos(lat * rad) * cos(back.lat * rad) * pow(sin(dLon / 2), 2)
        return 2 * 6371000.0 * asin(min(1, sqrt(x)))
    }

    static func toWGS(lat: Double, lon: Double, from sys: CoordSystem) -> CLLocationCoordinate2D {
        switch sys {
        case .gcj02: return gcjToWGS(lat, lon)
        case .bd09: return bdToWGS(lat, lon)
        default: return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }

    /// 任意源坐标系 → 任意目标坐标系（先归 WGS-84，再正向投到目标）。
    /// 高德栅格底图是 GCJ-02：轨迹统一输出到 .gcj02 与底图同源，零偏移；
    /// OpenFreeMap 矢量底图是 WGS-84：轨迹统一输出到 .wgs84。
    static func convert(lat: Double, lon: Double, from src: CoordSystem, to dst: CoordSystem) -> CLLocationCoordinate2D {
        if outOfChina(lat, lon) || src == dst {
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        let w = toWGS(lat: lat, lon: lon, from: src)
        switch dst {
        case .gcj02:
            let g = wgsToGCJ(w.latitude, w.longitude)
            return CLLocationCoordinate2D(latitude: g.lat, longitude: g.lon)
        case .bd09:
            let g = wgsToGCJ(w.latitude, w.longitude)
            let b = bdFromGCJ(g.lat, g.lon)
            return CLLocationCoordinate2D(latitude: b.lat, longitude: b.lon)
        default:
            return w
        }
    }
}

// MARK: - 底图源（决定底图坐标系与渲染方式）

enum MapBasemap: String, CaseIterable, Identifiable {
    case amap = "amap"         // 高德栅格瓦片（GCJ-02）：与国内轨迹同源，零偏移、极流畅（默认）
    case vector = "vector"     // OpenFreeMap 矢量（WGS-84）：12 套艺术主题 + 3D 楼群 + 地形浮雕

    var id: String { rawValue }

    var title: String {
        switch self {
        case .amap: return "高德精准（零偏移）"
        case .vector: return "矢量艺术（12 主题）"
        }
    }

    var subtitle: String {
        switch self {
        case .amap: return "GCJ-02 栅格底图，与高德/百度导出的轨迹同源，不需配准、不掉帧"
        case .vector: return "OpenMapTiles WGS-84 矢量底图，支持 3D 楼群与地形，国内道路可能有偏移"
        }
    }

    /// 轨迹渲染目标坐标系：必须与底图一致
    var datum: CoordSystem {
        switch self {
        case .amap: return .gcj02
        case .vector: return .wgs84
        }
    }

    static let storeKey = "lab.basemap"
    static var saved: MapBasemap {
        get { MapBasemap(rawValue: UserDefaults.standard.string(forKey: storeKey) ?? "") ?? .amap }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: storeKey) }
    }
}
