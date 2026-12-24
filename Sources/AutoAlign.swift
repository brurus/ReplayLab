import Foundation
import CoreLocation

/// 自动配准：把轨迹点与地图当前视口渲染出的 OSM 路网折线做平移拟合
/// （残差投票给候选初值 → 每个候选做鲁棒 ICP → 高斯距离打分选最优）。
/// 输出与手动校准同口径的东/北偏移（米，东 + / 北 +），范围 ±limit。
/// 只解刚体平移（旋转/缩放不变），对应 OSM 底图 vs 国内路网的局部整体错位。
enum AutoAlign {

    struct Solution {
        let east: Double
        let north: Double
        let matched: Double   // 命中率 0…1（偏移后距路网 ≤ 10 m 的采样点占比）
        let residual: Double  // 命中点平均残差（m）
        let before: Double    // 未偏移时平均残差（m，封顶 100）
        let score: Double     // 高斯距离分（σ=3 m，1 为全部点正好压在线上）
        let samples: Int
        let segments: Int
    }

    private struct Seg {
        let ax: Double, ay: Double, bx: Double, by: Double
    }

    private struct Nearest {
        let dx: Double, dy: Double, d2: Double, ok: Bool
    }

    static func solve(trace: [CLLocationCoordinate2D],
                      roads: [[CLLocationCoordinate2D]],
                      limit: Double = 50) -> Solution? {
        guard trace.count >= 2 else { return nil }

        // ① 局部 ENU：以轨迹首点为原点，按 WGS-84 椭球每度米数换算（与 LabGPX 平移同一公式）
        let lat0 = trace[0].latitude
        let lon0 = trace[0].longitude
        let (mLat, mLon) = metersPerDegree(lat0)
        func toXY(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
            ((c.longitude - lon0) * mLon, (c.latitude - lat0) * mLat)
        }

        // ② 路网 → 米制线段（去掉退化段）；段数过多时按步长抽稀，防止整屏路网拖慢主线程
        var segs: [Seg] = []
        segs.reserveCapacity(8192)
        for line in roads where line.count >= 2 {
            var prev = toXY(line[0])
            for c in line.dropFirst() {
                let cur = toXY(c)
                let dx = cur.x - prev.x, dy = cur.y - prev.y
                if dx * dx + dy * dy >= 0.04 {
                    segs.append(Seg(ax: prev.x, ay: prev.y, bx: cur.x, by: cur.y))
                }
                prev = cur
            }
        }
        guard segs.count >= 8 else { return nil }
        if segs.count > 60000 {
            let src = segs
            let step = src.count / 30000 + 1
            segs = Swift.stride(from: 0, to: src.count, by: step).map { src[$0] }
        }

        // ③ 空间网格（40 m 格）：最近线段只扫邻近环
        let cell = 40.0
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for s in segs {
            minX = min(minX, min(s.ax, s.bx))
            minY = min(minY, min(s.ay, s.by))
            maxX = max(maxX, max(s.ax, s.bx))
            maxY = max(maxY, max(s.ay, s.by))
        }
        var grid: [Int64: [Int]] = [:]
        grid.reserveCapacity(segs.count)
        func key(_ ix: Int, _ iy: Int) -> Int64 {
            (Int64(ix) << 32) | Int64(UInt32(bitPattern: Int32(iy)))
        }
        for (idx, s) in segs.enumerated() {
            let ix0 = Int(floor((min(s.ax, s.bx) - minX) / cell))
            let ix1 = Int(floor((max(s.ax, s.bx) - minX) / cell))
            let iy0 = Int(floor((min(s.ay, s.by) - minY) / cell))
            let iy1 = Int(floor((max(s.ay, s.by) - minY) / cell))
            if (ix1 - ix0 + 1) * (iy1 - iy0 + 1) > 64 {
                let mx = Int(floor(((s.ax + s.bx) / 2 - minX) / cell))
                let my = Int(floor(((s.ay + s.by) / 2 - minY) / cell))
                grid[key(mx, my), default: []].append(idx)
                continue
            }
            for iy in iy0...iy1 {
                for ix in ix0...ix1 {
                    grid[key(ix, iy), default: []].append(idx)
                }
            }
        }

        /// 局部米制坐标 (x, y) 到最近路网线段的投影残差（proj - p）与距离平方；maxR 外视为无路
        func nearest(_ x: Double, _ y: Double, maxR: Double) -> Nearest {
            let px = Int(floor((x - minX) / cell))
            let py = Int(floor((y - minY) / cell))
            let maxRing = Int(ceil(maxR / cell))
            var bestD2 = Double.greatestFiniteMagnitude
            var bx = 0.0, by = 0.0
            var found = false
            var ring = 0
            while ring <= maxRing {
                var ix = px - ring
                while ix <= px + ring {
                    var iy = py - ring
                    while iy <= py + ring {
                        if abs(ix - px) == ring || abs(iy - py) == ring,
                           let list = grid[key(ix, iy)] {
                            for idx in list {
                                let s = segs[idx]
                                let vx = s.bx - s.ax, vy = s.by - s.ay
                                let wx = x - s.ax, wy = y - s.ay
                                let L = vx * vx + vy * vy
                                var t = L > 1e-12 ? (wx * vx + wy * vy) / L : 0
                                if t < 0 { t = 0 } else if t > 1 { t = 1 }
                                let ex = s.ax + vx * t - x
                                let ey = s.ay + vy * t - y
                                let d2 = ex * ex + ey * ey
                                if d2 < bestD2 {
                                    bestD2 = d2; bx = ex; by = ey; found = true
                                }
                            }
                        }
                        iy += 1
                    }
                    ix += 1
                }
                let reach = Double(ring) * cell
                if found && reach * reach >= bestD2 { break }
                ring += 1
            }
            if !found || bestD2 > maxR * maxR {
                return Nearest(dx: 0, dy: 0, d2: Double.greatestFiniteMagnitude, ok: false)
            }
            return Nearest(dx: bx, dy: by, d2: bestD2, ok: true)
        }

        // ④ 轨迹采样：按点序均匀抽最多 160 点
        let k = min(160, trace.count)
        var pts: [(x: Double, y: Double)] = []
        pts.reserveCapacity(k)
        if k == trace.count {
            for c in trace { pts.append(toXY(c)) }
        } else {
            for i in 0..<k {
                let idx = Int((Double(i) * Double(trace.count - 1) / Double(k - 1)).rounded())
                pts.append(toXY(trace[min(trace.count - 1, max(0, idx))]))
            }
        }

        // 只评审落在路网包围盒（外扩 80 m）内的轨迹点：长轨迹出视口段没有路网可比，
        // 不参与命中率分母，避免视口只覆盖轨迹一部分时把整条轨迹误判失败
        let pad = 80.0
        pts = pts.filter {
            $0.x >= minX - pad && $0.x <= maxX + pad && $0.y >= minY - pad && $0.y <= maxY + pad
        }
        guard pts.count >= min(12, trace.count), pts.count >= 2 else { return nil }

        /// 评分：σ=3 m 高斯距离分（越高越贴路），并返回命中率/残差（≤10 m）
        func evaluate(_ e: Double, _ n: Double) -> (score: Double, matched: Double, resid: Double) {
            var g = 0.0
            var hit = 0
            var hitD = 0.0
            for p in pts {
                let r = nearest(p.x + e, p.y + n, maxR: 24)
                if r.ok {
                    g += exp(-r.d2 / 18.0)   // 2σ² = 18
                    let d = r.d2.squareRoot()
                    if d <= 10 { hit += 1; hitD += d }
                }
            }
            let m = Double(hit) / Double(pts.count)
            return (g / Double(pts.count), m, hit > 0 ? hitD / Double(hit) : 999)
        }

        /// 鲁棒 ICP：内点（≤16 m）残差中位数作步长，单步限幅 6 m，收敛到 0.05 m 或 8 轮
        func refine(_ startE: Double, _ startN: Double) -> (Double, Double) {
            var e = startE, n = startN
            for _ in 0..<8 {
                var rxs: [Double] = []
                var rys: [Double] = []
                rxs.reserveCapacity(pts.count)
                rys.reserveCapacity(pts.count)
                for p in pts {
                    let r = nearest(p.x + e, p.y + n, maxR: 16)
                    if r.ok { rxs.append(r.dx); rys.append(r.dy) }
                }
                if rxs.count < max(8, pts.count / 4) { break }
                let stepE = max(-6, min(6, median(rxs)))
                let stepN = max(-6, min(6, median(rys)))
                e = max(-limit, min(limit, e + stepE))
                n = max(-limit, min(limit, n + stepN))
                if abs(stepE) < 0.05 && abs(stepN) < 0.05 { break }
            }
            return (e, n)
        }

        // 未偏移基准残差（展示对比用）
        var beforeSum = 0.0
        var beforeN = 0
        for p in pts {
            let r = nearest(p.x, p.y, maxR: 110)
            if r.ok { beforeSum += min(100, r.d2.squareRoot()); beforeN += 1 }
        }
        let before = beforeN > 0 ? beforeSum / Double(beforeN) : 100

        // ⑤ 残差投票：2.5 m 格网，±limit 范围；真偏移处票数一致成峰
        let bin = 2.5
        let nb = Int((limit * 2 / bin).rounded()) + 1
        let half = nb / 2
        var votes = [Double](repeating: 0, count: nb * nb)
        for p in pts {
            let r = nearest(p.x, p.y, maxR: limit * 1.5)
            guard r.ok else { continue }
            let ix = Int((r.dx / bin).rounded()) + half
            let iy = Int((r.dy / bin).rounded()) + half
            if ix >= 0, ix < nb, iy >= 0, iy < nb {
                votes[iy * nb + ix] += 1
            }
        }

        // ⑥ 3×3 平滑后取票数前 40 的格心作候选（含 (0,0)），间距 ≥5 m 去重
        var scored: [(Double, Double, Double)] = []
        for iy in 0..<nb {
            for ix in 0..<nb {
                var s = 0.0
                for dy in -1...1 {
                    for dx in -1...1 {
                        let jx = ix + dx, jy = iy + dy
                        if jx >= 0, jx < nb, jy >= 0, jy < nb {
                            s += votes[jy * nb + jx]
                        }
                    }
                }
                if s > 0 {
                    scored.append((s, Double(ix - half) * bin, Double(iy - half) * bin))
                }
            }
        }
        guard !scored.isEmpty else { return nil }
        scored.sort { $0.0 > $1.0 }

        var candidates: [(Double, Double)] = [(0, 0)]
        for (_, x, y) in scored.prefix(40) {
            let dup = candidates.contains { ($0.0 - x) * ($0.0 - x) + ($0.1 - y) * ($0.1 - y) < 25 }
            if !dup { candidates.append((x, y)) }
        }

        // ⑦ 每个候选 ICP + 高斯打分，取最优
        var bestE = 0.0, bestN = 0.0
        var bestScore = -1.0
        for c in candidates {
            let (e, n) = refine(c.0, c.1)
            let ev = evaluate(e, n)
            if ev.score > bestScore {
                bestScore = ev.score; bestE = e; bestN = n
            }
        }
        let east = (bestE * 10).rounded() / 10
        let north = (bestN * 10).rounded() / 10
        let final = evaluate(east, north)

        // ⑧ 验收：命中 ≥50%（≤10 m）、平均残差 ≤8 m、高斯分 ≥0.30；否则判失败保留原偏移
        guard final.matched >= 0.50, final.resid <= 8, final.score >= 0.30 else { return nil }
        return Solution(east: east, north: north,
                        matched: final.matched, residual: final.resid,
                        before: before, score: final.score,
                        samples: pts.count, segments: segs.count)
    }

    private static func median(_ a: [Double]) -> Double {
        let s = a.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    /// WGS-84 椭球每度米数（与 LabGPX.parse 的平移换算公式一致）
    static func metersPerDegree(_ lat: Double) -> (lat: Double, lon: Double) {
        let phi = lat * .pi / 180
        let mLat = 111132.92 - 559.82 * cos(2 * phi) + 1.175 * cos(4 * phi) - 0.0023 * cos(6 * phi)
        let mLon = 111412.84 * cos(phi) - 93.5 * cos(3 * phi) + 0.118 * cos(5 * phi)
        return (mLat, max(1, mLon))
    }
}
