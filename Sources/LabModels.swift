import Foundation
import CoreLocation

// MARK: - 数据模型（独立回溯实验室专用，不依赖主 App 源码）

/// 单个轨迹采样点：坐标 + 真实时间 + 累计里程 + 累计时间 + 速度 + 断口标记
struct LabSample {
    let coord: CLLocationCoordinate2D
    let time: Date?
    let cumDist: Double     // 累计里程（米）
    let cumTime: Double     // 相对起点的累计时间（秒）
    let speedMS: Double?    // GPX 速度（m/s）
    let broken: Bool        // 该点与上一点之间是否为 GPS 瞬移断口
}

struct LabTrack {
    let name: String
    let samples: [LabSample]
    let totalDist: Double
    let totalTime: Double

    var count: Int { samples.count }

    /// 完整几何签名（对齐原项目 routeGeometryHash 的 FNV 双哈希）：
    /// 对全部采样点经纬度按 1e-6 度量化做 64 位 FNV-1a + 32 位二次哈希，
    /// 点数 / 首点 / 中间点 / 校准偏移任一变化都会变，避免旧签名漏判导致时间轴不重贴。
    var signature: String {
        var h1: UInt64 = 14695981039346656037
        var h2: UInt64 = 14695981039346656037
        let p1: UInt64 = 1099511628211
        let p2: UInt64 = 1099511628211 ^ 0x9E3779B97F4A7C15
        for s in samples {
            let lat = UInt64(bitPattern: Int64((s.coord.latitude * 1e6).rounded()))
            let lon = UInt64(bitPattern: Int64((s.coord.longitude * 1e6).rounded()))
            for v in [lat, lon] {
                h1 = (h1 ^ v) &* p1
                h2 = (h2 &+ v) &* p2
            }
        }
        h1 = (h1 ^ UInt64(samples.count)) &* p1
        h1 = (h1 ^ UInt64(bitPattern: Int64((totalDist * 1000.0).rounded()))) &* p1
        return String(format: "%016llx-%016llx", h1, h2)
    }
}

// MARK: - GPX 解析（正则直扫，支持内置 demo.gpx）

enum LabGPX {
    static func loadBundled(target: CoordSystem = .wgs84) -> LabTrack? {
        // 主通道：内嵌数据（编译进二进制，不依赖 Bundle 资源，绝无打包遗漏）
        let embedded = LabEmbedded.points
        if embedded.count >= 2 {
            var samples: [LabSample] = []
            var cumD = 0.0
            let R = 6371000.0, rad = Double.pi / 180
            for (i, p) in embedded.enumerated() {
                // 内嵌 114 点取自高德导出（GCJ-02），按底图目标坐标系转换（高德栅格→GCJ-02 零偏移；矢量→WGS-84）
                let coord = ChinaCoord.convert(lat: p.0, lon: p.1, from: .gcj02, to: target)
                if i > 0 {
                    let prev = samples[i-1].coord
                    let dla = (coord.latitude - prev.latitude) * rad
                    let dlo = (coord.longitude - prev.longitude) * rad
                    let x = pow(sin(dla/2), 2) + cos(prev.latitude*rad)*cos(coord.latitude*rad)*pow(sin(dlo/2), 2)
                    cumD += 2 * R * asin(sqrt(x))
                }
                // 时间轴：按里程/速度积分出累计时间，保证「时间轴模式」速度真实一致
                let cumT: Double
                if i == 0 { cumT = 0 }
                else {
                    let v = max(p.2, 0.5)
                    let segD = cumD - samples[i-1].cumDist
                    cumT = samples[i-1].cumTime + segD / v
                }
                samples.append(LabSample(coord: coord, time: nil,
                                         cumDist: cumD, cumTime: cumT,
                                         speedMS: p.2, broken: false))
            }
            return LabTrack(name: "上海闵行 → 玉佛禅寺", samples: samples,
                            totalDist: cumD, totalTime: samples.last?.cumTime ?? 0)
        }
        // 兜底：合成环形轨迹
        return synthesize()
    }

    /// 合成轨迹：城市路网般的正弦环形，80 点，0~60km/h 变速，5 分钟
    private static func synthesize() -> LabTrack {
        var samples: [LabSample] = []
        var cumD = 0.0
        let n = 80
        for i in 0..<n {
            let a = Double(i) / Double(n-1) * .pi * 2
            let lat = 31.20 + 0.012 * sin(a) + 0.004 * sin(a * 3)
            let lon = 121.45 + 0.015 * cos(a) + 0.005 * cos(a * 2)
            if i > 0 {
                let p = samples[i-1].coord
                let dla = (lat - p.latitude) * .pi / 180
                let dlo = (lon - p.longitude) * .pi / 180
                let x = pow(sin(dla/2), 2) + cos(p.latitude * .pi/180) * cos(lat * .pi/180) * pow(sin(dlo/2), 2)
                cumD += 2 * 6371000 * asin(sqrt(x))
            }
            let spd = 8 + 9 * (0.5 + 0.5 * sin(a * 2))   // 8~17 m/s ≈ 29~61 km/h
            samples.append(LabSample(
                coord: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                time: Date(timeIntervalSince1970: 1630000000 + Double(i) * 375),
                cumDist: cumD, cumTime: Double(i) * 375, speedMS: spd, broken: false))
        }
        return LabTrack(name: "合成演示轨迹", samples: samples,
                        totalDist: cumD, totalTime: Double(n-1) * 375)
    }

    /// 解析 GPX：优先 <trkpt>（轨迹），无则 <rtept>（路线）→ <wpt>（航点）；容忍命名空间前缀。
    /// coord 为源坐标系（.auto 按 creator/文件名自动判定），GCJ-02 / BD-09 统一转成 WGS-84 后再参与渲染。
    static func parse(_ text: String, fallbackName: String? = nil,
                      coord: CoordSystem = .auto,
                      shiftEast: Double = 0, shiftNorth: Double = 0,
                      target: CoordSystem = .wgs84) -> LabTrack? {
        var raw = collect(text, tag: "trkpt")
        if raw.count < 2 { raw = collect(text, tag: "rtept") }
        if raw.count < 2 { raw = collect(text, tag: "wpt") }
        guard raw.count >= 2 else { return nil }

        // 坐标系归算：源坐标系 → 底图目标坐标系（高德栅格是 GCJ-02，矢量底图是 WGS-84）
        // 高德栅格下 GCJ-02 轨迹原样输出，与高德底图同源实现零偏移；矢量底图统一转 WGS-84。
        let sys = CoordSystem.resolved(coord, text: text, fileName: fallbackName)
        if sys != target {
            raw = raw.map { p in
                let c = ChinaCoord.convert(lat: p.lat, lon: p.lon, from: sys, to: target)
                return (lat: c.latitude, lon: c.longitude, time: p.time, speed: p.speed)
            }
        }

        // 底图配准偏移（米）：OSM/OpenFreeMap 与国内路网的局部差异，整条轨迹按东/北平移
        // 逐点按当地纬度换算度（WGS-84 椭球每度米数），避免跨纬度取常数的比例误差
        if shiftEast != 0 || shiftNorth != 0 {
            raw = raw.map { p in
                let phi = p.lat * .pi / 180
                let mPerLat = 111132.92 - 559.82 * cos(2 * phi) + 1.175 * cos(4 * phi) - 0.0023 * cos(6 * phi)
                let mPerLon = max(1.0, 111412.84 * cos(phi) - 93.5 * cos(3 * phi) + 0.118 * cos(5 * phi))
                return (lat: p.lat + shiftNorth / mPerLat, lon: p.lon + shiftEast / mPerLon,
                        time: p.time, speed: p.speed)
            }
        }

        let R = 6371000.0, rad = Double.pi / 180
        func hav(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Double {
            let dla = (b.lat - a.lat) * rad, dlo = (b.lon - a.lon) * rad
            let x = pow(sin(dla/2), 2) + cos(a.lat*rad) * cos(b.lat*rad) * pow(sin(dlo/2), 2)
            return 2 * R * asin(sqrt(x))
        }

        var samples: [LabSample] = []
        var cumD = 0.0
        var t0: Date? = raw.first(where: { $0.time != nil })?.time
        var cumT = 0.0
        for (i, p) in raw.enumerated() {
            var broken = false
            if i > 0 {
                let step = hav((lat: raw[i-1].lat, lon: raw[i-1].lon), (lat: p.lat, lon: p.lon))
                // 断口判据：距离 > 500m 且（时间极短即速度>216km/h，或无时间>5km）
                if step > 500 {
                    if let t0p = raw[i-1].time, let t1p = p.time {
                        let dt = t1p.timeIntervalSince(t0p)
                        broken = dt > 0 ? (step / dt > 60) : (step > 5000)
                    } else {
                        broken = step > 5000
                    }
                }
                if !broken { cumD += step }
            }
            if let t = p.time {
                if let base = t0 { cumT = t.timeIntervalSince(base) } else { t0 = t }
            } else if i > 0 {
                // 无 <time> 的点：按里程/速度积分累计时间（速度也缺失时用 5m/s 兜底）
                let prev = samples[i - 1]
                let ds = cumD - prev.cumDist
                let v = max(p.speed ?? raw[i - 1].speed ?? 5.0, 0.3)
                cumT = prev.cumTime + ds / v
            }
            samples.append(LabSample(
                coord: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon),
                time: p.time, cumDist: cumD, cumTime: cumT,
                speedMS: p.speed, broken: broken))
        }

        // 轨迹名优先级：<trk><name> → <rte><name> → <metadata><name> → 文件名
        let rawName = containerName(text, block: "trk")
            ?? containerName(text, block: "rte")
            ?? containerName(text, block: "metadata")
        let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (trimmed?.isEmpty == false ? trimmed : nil) ?? fallbackName ?? "未命名轨迹"
        return LabTrack(name: decodeEntities(name), samples: samples,
                        totalDist: cumD, totalTime: cumT)
    }

    /// 首个原始轨迹点（转换前，用于坐标系逆变换回代自检）
    static func rawFirstPoint(_ text: String) -> (lat: Double, lon: Double)? {
        var raw = collect(text, tag: "trkpt")
        if raw.isEmpty { raw = collect(text, tag: "rtept") }
        if raw.isEmpty { raw = collect(text, tag: "wpt") }
        guard let p = raw.first else { return nil }
        return (p.lat, p.lon)
    }

    /// 抽取指定标签（trkpt / rtept / wpt）的点，支持自闭合与命名空间前缀
    private static func collect(_ text: String, tag: String)
        -> [(lat: Double, lon: Double, time: Date?, speed: Double?)] {
        let p = "<(?:[A-Za-z0-9_]+:)?\(tag)\\b([^>]*?)(?:/>|>([\\s\\S]*?)</(?:[A-Za-z0-9_]+:)?\(tag)>)"
        guard let re = try? NSRegularExpression(pattern: p) else { return [] }
        let ns = text as NSString
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let iso2 = ISO8601DateFormatter()
        iso2.formatOptions = [.withInternetDateTime]
        var out: [(lat: Double, lon: Double, time: Date?, speed: Double?)] = []
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let attr = ns.substring(with: m.range(at: 1))
            let lat = attrNum(attr, "lat"), lon = attrNum(attr, "lon")
            guard lat != 0 || lon != 0 else { continue }
            var t: Date? = nil, s: Double? = nil
            if m.range(at: 2).location != NSNotFound {
                let body = ns.substring(with: m.range(at: 2))
                if let ts = innerTag(body, "time") { t = iso.date(from: ts) ?? iso2.date(from: ts) }
                if let ss = innerTag(body, "speed") { s = Double(ss) }
            }
            out.append((lat, lon, t, s))
        }
        return out
    }

    private static func containerName(_ text: String, block: String) -> String? {
        let p = "<(?:[A-Za-z0-9_]+:)?\(block)\\b[^>]*>([\\s\\S]*?)</(?:[A-Za-z0-9_]+:)?\(block)>"
        guard let re = try? NSRegularExpression(pattern: p),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let body = (text as NSString).substring(with: m.range(at: 1))
        return innerTag(body, "name")
    }

    private static func attrNum(_ s: String, _ key: String) -> Double {
        let re = try! NSRegularExpression(pattern: "\(key)\\s*=\\s*[\"']([^\"']+)[\"']")
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return 0 }
        return Double((s as NSString).substring(with: m.range(at: 1))) ?? 0
    }

    private static func innerTag(_ s: String, _ tag: String) -> String? {
        let re = try! NSRegularExpression(pattern:
            "<(?:[A-Za-z0-9_]+:)?\(tag)\\b[^>]*>([\\s\\S]*?)</(?:[A-Za-z0-9_]+:)?\(tag)>")
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        let v = (s as NSString).substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    private static func decodeEntities(_ s: String) -> String {
        var out = s
        for (k, v) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out
    }
}

// MARK: - 插值工具（时间轴 / 里程轴双通道）

extension LabTrack {
    struct Sample {
        let coord: CLLocationCoordinate2D
        let speedMS: Double?
        let heading: Double
        let index: Int
        let broken: Bool
    }

    /// 预计算平滑航向（正北起顺时针），首尾用邻点补齐
    func headings() -> [Double] {
        let n = samples.count
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let prev = samples[max(0, i-1)].coord
            let next = samples[min(n-1, i+1)].coord
            out[i] = bearing(prev, next)
        }
        return out
    }

    /// 按里程取样（旧式里程匀速高德 Linear 语义）
    func atDistance(_ meters: Double, headings: [Double]) -> Sample {
        let n = samples.count
        if meters <= 0 { return sampleAt(0, frac: 0, headings: headings) }
        if meters >= totalDist { return sampleAt(n-1, frac: 0, headings: headings) }
        var lo = 0, hi = n - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if samples[mid].cumDist <= meters { lo = mid } else { hi = mid }
        }
        let d0 = samples[lo].cumDist, d1 = samples[hi].cumDist
        let frac = d1 > d0 ? (meters - d0) / (d1 - d0) : 0
        return sampleAt(lo, frac: frac, headings: headings)
    }

    /// 按真实时间取样（新设计：视觉速度 = 真实速度，速度卡与车动一致）
    func atTime(_ seconds: Double, headings: [Double]) -> Sample {
        let n = samples.count
        if seconds <= 0 { return sampleAt(0, frac: 0, headings: headings) }
        if seconds >= totalTime { return sampleAt(n-1, frac: 0, headings: headings) }
        var lo = 0, hi = n - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if samples[mid].cumTime <= seconds { lo = mid } else { hi = mid }
        }
        let t0 = samples[lo].cumTime, t1 = samples[hi].cumTime
        let frac = t1 > t0 ? (seconds - t0) / (t1 - t0) : 0
        return sampleAt(lo, frac: frac, headings: headings)
    }

    private func sampleAt(_ i: Int, frac: Double, headings: [Double]) -> Sample {
        let n = samples.count
        let a = samples[i]
        let b = samples[min(i+1, n-1)]
        // 断口：不跨段插值，直接吸附到端点（车头瞬移，不画假轨迹）
        let f = a.broken ? 1 : frac
        let lat = a.coord.latitude + (b.coord.latitude - a.coord.latitude) * f
        let lon = a.coord.longitude + (b.coord.longitude - a.coord.longitude) * f
        let h = headings[i] + wrap180(headings[min(i+1, n-1)] - headings[i]) * f
        return Sample(coord: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                      speedMS: a.speedMS, heading: h, index: i, broken: a.broken)
    }

    /// 已走线：按断口分段，返回 0..index 的坐标折线
    func doneSegments(upTo index: Int, extra: CLLocationCoordinate2D?) -> [[CLLocationCoordinate2D]] {
        var segs: [[CLLocationCoordinate2D]] = []
        var cur: [CLLocationCoordinate2D] = []
        for i in 0...min(index, samples.count - 1) {
            if samples[i].broken && !cur.isEmpty { segs.append(cur); cur = [] }
            cur.append(samples[i].coord)
        }
        if let e = extra { cur.append(e) }
        if !cur.isEmpty { segs.append(cur) }
        return segs
    }

    /// 幽灵全程线：按断口分段
    func fullSegments() -> [[CLLocationCoordinate2D]] {
        var segs: [[CLLocationCoordinate2D]] = []
        var cur: [CLLocationCoordinate2D] = []
        for s in samples {
            if s.broken && !cur.isEmpty { segs.append(cur); cur = [] }
            cur.append(s.coord)
        }
        if !cur.isEmpty { segs.append(cur) }
        return segs
    }

    private func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let r = Double.pi / 180
        let y = sin((b.longitude - a.longitude) * r) * cos(b.latitude * r)
        let x = cos(a.latitude * r) * sin(b.latitude * r)
              - sin(a.latitude * r) * cos(b.latitude * r) * cos((b.longitude - a.longitude) * r)
        return (atan2(y, x) / r + 360).truncatingRemainder(dividingBy: 360)
    }
    private func wrap180(_ x: Double) -> Double {
        var v = x.truncatingRemainder(dividingBy: 360)
        if v > 180 { v -= 360 }; if v < -180 { v += 360 }; return v
    }
}
