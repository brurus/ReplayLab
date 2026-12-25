import Foundation
import CoreLocation
import SwiftUI
import UIKit

// MARK: - HUD 数据模型（对齐 config.ts / timeline.ts / Hud.tsx）
//
// 所有数值来自同一帧的 HUDFrame，与地图严格同源；颜色来自主题，显隐来自组件开关。
// 逐组件移植 route-map-studio/src/video/Hud.tsx。

/// 8 个画面组件开关（对齐 config.ts ComponentToggles）
struct HUDShow {
    var title = true
    var gpsBar = true
    var stepper = true
    var cards = true
    var mapLabels = true
    var dashboard = true
    var flow = true
    var summary = true

    static let allKeys: [(String, String)] = [
        ("title", "大标题"), ("gpsBar", "GPS 条"), ("stepper", "站点条"),
        ("cards", "地标卡"), ("mapLabels", "地图站名"), ("dashboard", "仪表盘"),
        ("flow", "流光"), ("summary", "总结卡"),
    ]
    func value(_ key: String) -> Bool {
        switch key {
        case "title": return title
        case "gpsBar": return gpsBar
        case "stepper": return stepper
        case "cards": return cards
        case "mapLabels": return mapLabels
        case "dashboard": return dashboard
        case "flow": return flow
        case "summary": return summary
        default: return false
        }
    }
}

/// 文案（对齐 config.ts Texts）
struct HUDTexts {
    var title1 = "路线回溯"
    var title2 = " · 3D 动画"
    var gpsBadge = "GPS TRACKING"
    var gpsInfo = "SAT 12 · ±3m"
    var via = ""
}

/// 当前帧 HUD 快照（与地图同源）
struct HUDFrame {
    let theme: LabTheme
    let layout: LabLayout
    let t: Double
    let progress: Double
    let km: Double
    let routeKM: Double
    let speedKmh: Double
    let tripSeconds: Double
    let tripSecondsTotal: Double
    let head: CLLocationCoordinate2D
    let activeStop: Int
    let summary: Double
    let stops: [ReplayTimeline.Stop]
    let stopsLo: [Double]
    let stopsBurst: [Double]
    let frame: Int
    let show: HUDShow
    let texts: HUDTexts
}

// MARK: - 颜色工具（对齐 themes.ts alpha / Hud.tsx fg / glass）

enum HUDColor {
    /// '#rrggbb' → Color
    static func hex(_ s: String) -> Color {
        var h = s
        if h.hasPrefix("#") { h = String(h.dropFirst()) }
        guard h.count == 6, let n = Int(h, radix: 16) else { return .white }
        return Color(red: Double((n >> 16) & 255) / 255,
                     green: Double((n >> 8) & 255) / 255,
                     blue: Double(n & 255) / 255)
    }
    /// 'r,g,b' → Color（可选 alpha）
    static func rgb(_ s: String, alpha: Double = 1) -> Color {
        let p = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard p.count >= 3 else { return .white }
        return Color(red: p[0] / 255, green: p[1] / 255, blue: p[2] / 255, opacity: alpha)
    }
    /// 主文字色：flat 主题用深色 text，其余白色
    static func fg(_ t: LabTheme) -> Color { t.flat ? hex(t.text) : .white }
    /// 卡片渐变背景（glass 二元组）
    static func glass(_ t: LabTheme) -> LinearGradient {
        let a = rgb(t.glass[0], alpha: 0.72)
        let b = rgb(t.glass[1], alpha: 0.64)
        return LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    static func accent(_ t: LabTheme, _ a: Double = 1) -> Color { hex(t.accent).opacity(a) }
    static func ink(_ t: LabTheme, _ a: Double = 1) -> Color { rgb(t.ink, alpha: a) }

    /// 解析 CSS `rgba(...)` / `rgb(...)` / `#rrggbb`
    static func cssColor(_ s: String) -> Color {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("rgb") {
            let inner = t.dropFirst(t.hasPrefix("rgba") ? 5 : 4).dropLast()
            let p = inner.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard p.count >= 3 else { return .black }
            let a = p.count >= 4 ? p[3] : 1
            return Color(red: p[0] / 255, green: p[1] / 255, blue: p[2] / 255, opacity: a)
        }
        return hex(t)
    }
}

/// 逐主题 CSS box-shadow 解析（对齐 themes.ts shadow，含 ink 漫画硬描边投影）
enum HUDShadow {
    struct Layer {
        let dx: CGFloat, dy: CGFloat, blur: CGFloat, spread: CGFloat
        let color: Color
    }
    static func parse(_ css: String, s: CGFloat) -> [Layer] {
        // 只按括号外逗号切分，避免 rgba(30,50,80,0.18) 内部逗号把颜色切碎
        var parts: [String] = []
        var depth = 0
        var cur = ""
        for ch in css {
            if ch == "(" { depth += 1; cur.append(ch) }
            else if ch == ")" { depth = max(0, depth - 1); cur.append(ch) }
            else if ch == "," && depth == 0 { parts.append(cur); cur = "" }
            else { cur.append(ch) }
        }
        if !cur.isEmpty { parts.append(cur) }
        var out: [Layer] = []
        for raw in parts {
            let str = raw.trimmingCharacters(in: .whitespaces)
            var color: Color = .black.opacity(0.5)
            var head = str
            if let r = str.range(of: "rgba?\\([^)]*\\)", options: .regularExpression) {
                color = HUDColor.cssColor(String(str[r]))
                head = String(str[..<r.lowerBound]) + " " + String(str[r.upperBound...])
            } else if let r = str.range(of: "#[0-9a-fA-F]{6}", options: .regularExpression) {
                color = HUDColor.hex(String(str[r]))
                head = String(str[..<r.lowerBound]) + " " + String(str[r.upperBound...])
            }
            let nums = head.split(separator: " ")
                .compactMap { Double($0.replacingOccurrences(of: "px", with: "")) }
            guard nums.count >= 2 else { continue }
            let dx = nums[0], dy = nums[1]
            let blur = nums.count >= 3 ? nums[2] : 0
            let spread = nums.count >= 4 ? nums[3] : 0
            out.append(Layer(dx: CGFloat(dx) * s, dy: CGFloat(dy) * s, blur: CGFloat(blur) * s,
                             spread: CGFloat(spread) * s, color: color))
        }
        return out
    }
}

extension View {
    /// 按主题 CSS 投影逐层施加（blur 半径 CSS≈2×SwiftUI；spread>0 画成圆角描边，还原 ink 漫画投影）
    func hudShadow(_ t: LabTheme, s: CGFloat, corner: CGFloat) -> some View {
        let layers = HUDShadow.parse(t.hudShadow, s: s)
        var v = AnyView(self)
        for l in layers where l.blur > 0 || l.dx != 0 || l.dy != 0 {
            v = AnyView(v.shadow(color: l.color, radius: l.blur / 2, x: l.dx, y: l.dy))
        }
        return AnyView(v.overlay(
            ZStack {
                ForEach(Array(layers.enumerated()), id: \.offset) { _, l in
                    if l.spread > 0 {
                        RoundedRectangle(cornerRadius: corner)
                            .stroke(l.color, lineWidth: l.spread)
                    }
                }
            }
        ))
    }
}

// MARK: - spring 动画（对齐 remotion spring：damping/stiffness/mass）
//
// remotion spring 是临界阻尼弹簧的物理积分。这里用解析指数包络近似：
// 欠阻尼时产生轻微回弹（overshoot），与 Hud.tsx 卡片弹入手感一致。
enum HUDSpring {
    static func value(frame: Double, fps: Double = 60, damping: Double = 12,
                      stiffness: Double = 170, mass: Double = 0.7) -> Double {
        guard frame > 0 else { return 0 }
        let t = frame / fps
        let omega = sqrt(stiffness / mass)
        let zeta = damping / (2 * sqrt(stiffness * mass))
        if zeta < 1 {
            let wd = omega * sqrt(1 - zeta * zeta)
            return 1 - exp(-zeta * omega * t) * (cos(wd * t) + (zeta * omega / wd) * sin(wd * t))
        } else {
            return 1 - exp(-omega * t) * (1 + omega * t)
        }
    }
}

// MARK: - 纸张纹理（对齐 Hud.tsx PAPER：静态噪点，multiply 混合）
//
// 一次性生成 320×320 噪点图并缓存（Hud.tsx PAPER 同为 320×320 静态 SVG）。
// 用 UIImage 平铺而非 Canvas 逐帧重绘，避免 HUD 每帧更新时掉帧。

struct PaperTexture: View {
    var body: some View {
        if let img = PaperTexture.cache {
            Image(uiImage: img)
                .resizable(resizingMode: .tile)
                .blendMode(.multiply)
                .opacity(0.5)
        }
    }

    private static let cache: UIImage? = {
        let size = CGSize(width: 320, height: 320)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: fmt)
        return renderer.image { ctx in
            var rng = SeedRandom(seed: 7)
            let step = 3
            var x = 0
            while x < Int(size.width) {
                var y = 0
                while y < Int(size.height) {
                    let v = rng.next()
                    let a = 0.10 + 0.16 * v
                    UIColor(red: 0.45, green: 0.33, blue: 0.20, alpha: a).setFill()
                    ctx.fill(CGRect(x: x, y: y, width: step, height: step))
                    y += step
                }
                x += step
            }
        }
    }()
}

/// 轻量确定性随机数（纸张噪点可复现，不随帧变化）
private struct SeedRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double((state >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
    }
}

// MARK: - 主 HUD 容器（对齐 Hud.tsx Hud）

/// HUD 尺寸基准（LabHUD 与实验室底部控件共用，保证留白对齐）
enum HUDMetrics {
    /// 参考画幅 1080×1920 → 设备缩放
    static func scale(_ W: CGFloat, _ H: CGFloat) -> CGFloat { min(W / 1080, H / 1920) * 2.2 }
    /// 底部仪表盘总高（含上下 padding）：与 BottomPanel 的实际排版一致
    static func bottomPanelHeight(_ s: CGFloat) -> CGFloat { 100 * s }
    /// 实验室底部悬浮条（控制栏 / 纯净预览胶囊）的高度 + 与仪表盘的间隙
    static let bottomBarReserve: CGFloat = 66
}

struct LabHUD: View {
    let frame: HUDFrame
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    /// 实验室底部悬浮条占用的高度（HUD 仪表盘抬到它上面，避免互相遮挡）
    var bottomExtra: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            let W = g.size.width
            let H = g.size.height
            let s = HUDMetrics.scale(W, H)
            // 与 TopBar 同一套排版估算：顶栏真实高度，决定地标卡起始 y（不再与标题条重叠）
            let titleChars = (frame.texts.title1 + frame.texts.title2).reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
            let titleSize = min(62, Int((W - 40 * s) / CGFloat(max(1, titleChars)) / 1.06))
            let hasStepper = frame.show.stepper && frame.stops.count >= 2
            let gpsH: CGFloat = frame.show.gpsBar ? 24 * s : 0
            let titleH: CGFloat = frame.show.title ? CGFloat(titleSize) * s * 1.3 : 0
            let stepH: CGFloat = hasStepper ? 60 * s : 0
            let rows = (frame.show.gpsBar ? 1 : 0) + (frame.show.title ? 1 : 0) + (hasStepper ? 1 : 0)
            let gaps = CGFloat(max(0, rows - 1)) * 14 * s
            let topPad = topInset + 6
            let topBarH = topPad + gpsH + titleH + stepH + gaps
            let cardTop = topBarH + 10

            ZStack(alignment: .topLeading) {
                Grade(frame: frame, W: W, H: H)
                if frame.show.title || frame.show.gpsBar || frame.show.stepper {
                    TopBar(frame: frame, W: W, s: s, topPad: topPad)
                }
                if frame.show.cards { LandmarkCards(frame: frame, W: W, s: s, cardTop: cardTop) }
                if frame.show.summary {
                    SummaryCard(frame: frame, W: W, s: s)
                        .offset(y: cardTop)
                }
                Attribution(frame: frame, W: W, s: s, H: H, bottomInset: bottomInset + bottomExtra)
                if frame.show.dashboard {
                    BottomPanel(frame: frame, W: W, s: s, H: H, bottomInset: bottomInset + bottomExtra)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Grade：四角压暗 + 上下渐变 + 暗角 + 纸张（对齐 Hud.tsx Grade）

private struct Grade: View {
    let frame: HUDFrame
    let W: CGFloat, H: CGFloat
    var body: some View {
        let t = frame.theme
        let L = frame.layout
        let c = HUDColor.rgb(t.bgRgb)
        // 按当前画幅的 fade 位置（layout.ts topFadeEnd / bottomFadeStart 归一化）
        let topEnd = min(0.55, Double(L.topFadeEnd / L.canvas.height))
        let botStart = min(0.55, Double(L.bottomFadeStart / L.canvas.height))
        ZStack {
            // 顶部压暗：全屏 180° 渐变，自顶向下 0 → 40% → 80% → 100% 渐隐
            LinearGradient(stops: [
                .init(color: c.opacity(0.97), location: 0),
                .init(color: c.opacity(0.82), location: topEnd * 0.4),
                .init(color: c.opacity(0.25), location: topEnd * 0.8),
                .init(color: c.opacity(0), location: topEnd),
                .init(color: c.opacity(0), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            // 底部压暗：等价原项目 linear-gradient(0deg,...)，自底向上 0 → 46% → 100%
            LinearGradient(stops: [
                .init(color: c.opacity(0), location: 0),
                .init(color: c.opacity(0), location: 1 - botStart),
                .init(color: c.opacity(0.75), location: 1 - botStart * 0.46),
                .init(color: c.opacity(0.95), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            // 横屏 leftFade：额外压暗左侧（对齐 layout.ts leftFade）
            if L.leftFade {
                LinearGradient(stops: [
                    .init(color: c.opacity(0.85), location: 0),
                    .init(color: c.opacity(0), location: 0.36),
                    .init(color: c.opacity(0), location: 1),
                ], startPoint: .leading, endPoint: .trailing)
            }
            // 暗角：radial-gradient(ellipse 85% 60% at 50% 58%, 透明 55% → 黑 vignette 100%)
            RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: Color.black.opacity(0), location: 0.55),
                    .init(color: Color.black.opacity(t.vignette), location: 1),
                ]),
                center: UnitPoint(x: 0.5, y: 0.58),
                startRadius: 0,
                endRadius: max(W, H) * 0.62)
            if t.paper { PaperTexture() }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - TopBar：GPS 条 + 双色标题 + 站点进度条（对齐 Hud.tsx TopBar/Stepper）

private struct TopBar: View {
    let frame: HUDFrame
    let W: CGFloat, s: CGFloat
    let topPad: CGFloat
    var body: some View {
        let t = frame.theme
        let enter = min(1, max(0, HUDSpring.value(frame: Double(frame.frame), damping: 200, stiffness: 210)))
        let tc = String(format: "T+%02d:%02d",
                        Int(frame.t) % 60,
                        Int((frame.t.truncatingRemainder(dividingBy: 1)) * 100))
        let chars = (frame.texts.title1 + frame.texts.title2).reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
        let titleSize = min(62, Int((W - 40 * s) / CGFloat(max(1, chars)) / 1.06))

        VStack(alignment: .leading, spacing: 14 * s) {
            if frame.show.gpsBar {
                HStack(spacing: 8 * s) {
                    HStack(spacing: 6 * s) {
                        Circle().fill(t.flat ? HUDColor.accent(t) : HUDColor.accent(t))
                            .frame(width: 7 * s, height: 7 * s)
                            .opacity(Int(frame.t * 2) % 2 == 0 ? 1 : 0.35)
                        Text(frame.texts.gpsBadge)
                    }
                    .font(.system(size: 13 * s, weight: .bold, design: .monospaced))
                    .foregroundStyle(HUDColor.accent(t))
                    .padding(.horizontal, 10 * s).padding(.vertical, 4 * s)
                    .background(HUDColor.accent(t, 0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 6 * s))
                    .overlay(RoundedRectangle(cornerRadius: 6 * s)
                        .stroke(HUDColor.accent(t, 0.45), lineWidth: 1))
                    Text(frame.texts.gpsInfo)
                        .font(.system(size: 13 * s, design: .monospaced))
                        .foregroundStyle(HUDColor.ink(t, 0.6))
                    Spacer()
                    Text(tc)
                        .font(.system(size: 13 * s, design: .monospaced))
                        .foregroundStyle(HUDColor.ink(t, 0.75))
                }
            }
            if frame.show.title {
                HStack(spacing: 0) {
                    Text(frame.texts.title1)
                    Text(frame.texts.title2).foregroundStyle(HUDColor.accent(t))
                }
                .font(.system(size: CGFloat(titleSize) * s, weight: .heavy))
                .foregroundStyle(HUDColor.fg(t))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            }
            if frame.show.stepper && frame.stops.count >= 2 {
                StepperBar(frame: frame, W: W, s: s)
            }
        }
        .padding(.horizontal, 16 * s)
        .padding(.top, topPad)
        .frame(width: W, alignment: .leading)
        .opacity(enter)
    }
}

/// 站点进度条（对齐 Hud.tsx Stepper）：等距排布，按真实里程分段插值填充
private struct StepperBar: View {
    let frame: HUDFrame
    let W: CGFloat, s: CGFloat
    var body: some View {
        let t = frame.theme
        let n = frame.stops.count
        let width = W - 32 * s
        let xs = (0..<n).map { CGFloat($0) / CGFloat(n - 1) * width }
        var kms = frame.stops.map { $0.km }
        if n > 0 { kms[n - 1] = max(kms[n - 1], frame.routeKM) }
        for i in 1..<n { kms[i] = max(kms[i], kms[i - 1] + 1e-6) }
        let fill = interp(frame.km, kms, xs)

        return VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                Capsule().fill(HUDColor.ink(t, 0.22)).frame(height: 2 * s)
                Capsule().fill(HUDColor.accent(t)).frame(width: fill, height: 2 * s)
            }
            ZStack(alignment: .topLeading) {
                ForEach((0..<n).map { $0 }, id: \.self) { i in
                    let lit = i <= frame.activeStop
                    let align: Alignment = i == 0 ? .topLeading : (i == n - 1 ? .topTrailing : .top)
                    VStack(spacing: 3 * s) {
                        Circle()
                            .fill(lit ? HUDColor.accent(t) : HUDColor.hex(t.stopIdle))
                            .frame(width: 10 * s, height: 10 * s)
                            .overlay(Circle().stroke(lit ? .white : HUDColor.accent(t, 0.5), lineWidth: 2 * s))
                        Text(frame.stops[i].name)
                            .font(.system(size: 12 * s, weight: .semibold))
                            .foregroundStyle(lit ? HUDColor.fg(t) : HUDColor.ink(t, 0.5))
                            .lineLimit(1)
                    }
                    .frame(width: 90 * s, alignment: i == 0 ? .leading : (i == n - 1 ? .trailing : .center))
                    .position(x: xs[i], y: 14 * s + 30 * s)
                }
            }
            .frame(height: 60 * s)
        }
        .frame(width: width)
    }

    func interp(_ x: Double, _ xs: [Double], _ ys: [CGFloat]) -> CGFloat {
        guard xs.count >= 2 else { return 0 }
        if x <= xs[0] { return ys[0] }
        if x >= xs[xs.count - 1] { return ys[ys.count - 1] }
        for i in 0..<(xs.count - 1) {
            if x >= xs[i] && x <= xs[i + 1] {
                let k = (x - xs[i]) / max(xs[i + 1] - xs[i], 1e-9)
                return ys[i] + (ys[i + 1] - ys[i]) * CGFloat(k)
            }
        }
        return 0
    }
}

// MARK: - 地标卡（对齐 Hud.tsx LandmarkCard：弹入弹出，交接不重叠）

private struct LandmarkCards: View {
    let frame: HUDFrame
    let W: CGFloat, s: CGFloat
    let cardTop: CGFloat
    var body: some View {
        let t = frame.theme
        let n = frame.stops.count
        return ZStack(alignment: .topLeading) {
            ForEach((0..<n).map { $0 }, id: \.self) { i in
                let popStart = i == 0 ? frame.stops[i].reachFrame : frame.stops[i].reachFrame + 7
                let pop = HUDSpring.value(frame: Double(frame.frame - popStart),
                                          damping: 12, stiffness: 170, mass: 0.7)
                let out: Double = i + 1 < n
                    ? min(1, max(0, Double(frame.frame - frame.stops[i + 1].reachFrame) / 7))
                    : (frame.show.summary ? frame.summary : 0)
                if frame.frame >= popStart && out < 1 && pop > 0 {
                    LandmarkCard(frame: frame, i: i, pop: pop, out: out)
                        .offset(y: cardTop + CGFloat((1 - pop) * 28 - out * 18) * s)
                        .scaleEffect(0.86 + 0.14 * CGFloat(pop), anchor: .topLeading)
                        .opacity(min(1, pop * 1.4) * (1 - out))
                }
            }
        }
        .frame(width: W, alignment: .leading)
    }
}

private struct LandmarkCard: View {
    let frame: HUDFrame
    let i: Int
    let pop: Double, out: Double
    var body: some View {
        let t = frame.theme
        let s = min(UIScreen.main.bounds.width / 1080, UIScreen.main.bounds.height / 1920) * 2.2
        let st = frame.stops[i]
        let label = i == 0 ? "起点 DEPART" : (i == frame.stops.count - 1 ? "终点 ARRIVED" : "途经 VIA")
        VStack(alignment: .leading, spacing: 5 * s) {
            HStack {
                Text(label)
                Spacer()
                Text(String(format: "%02d/%02d", i + 1, frame.stops.count))
                    .foregroundStyle(HUDColor.ink(t, 0.6))
            }
            .font(.system(size: 13 * s, weight: .medium, design: .monospaced))
            .foregroundStyle(HUDColor.accent(t))
            Text(st.name)
                .font(.system(size: 38 * s, weight: .heavy))
                .foregroundStyle(HUDColor.fg(t))
                .lineLimit(1)
            Text(st.en)
                .font(.system(size: 16 * s, weight: .medium, design: .rounded))
                .foregroundStyle(HUDColor.ink(t, 0.65))
            Text(String(format: "%.6f°E %.6f°N · %.1f KM",
                        st.coord.longitude, st.coord.latitude, st.km))
                .font(.system(size: 13 * s, design: .monospaced))
                .foregroundStyle(HUDColor.ink(t, 0.7))
        }
        .padding(.leading, 24 * s)
        .padding(.vertical, 14 * s)
        .padding(.trailing, 20 * s)
        .frame(width: min(UIScreen.main.bounds.width - 32 * s, 420 * s), alignment: .leading)
        .background(HUDColor.glass(t))
        .clipShape(RoundedRectangle(cornerRadius: 16 * s))
        .overlay(RoundedRectangle(cornerRadius: 16 * s)
            .stroke(HUDColor.accent(t, 0.28), lineWidth: 1))
        .overlay(alignment: .leading) {
            HUDColor.accent(t).frame(width: 4 * s)
                .padding(.vertical, 0)
        }
        .hudShadow(t, s: s, corner: 16 * s)
    }
}

// MARK: - 总结卡（对齐 Hud.tsx SummaryCard：三个数字依次弹出）

private struct SummaryCard: View {
    let frame: HUDFrame
    let W: CGFloat, s: CGFloat
    var body: some View {
        let t = frame.theme
        guard frame.summary > 0 else { return AnyView(EmptyView()) }
        let pop = HUDSpring.value(frame: frame.summary * 30, damping: 14, stiffness: 160, mass: 0.8)
        let mm = frame.tripSecondsTotal / 60
        let items = [
            (l: "全程", v: String(format: "%.1f", frame.routeKM), u: "KM"),
            (l: "途经地标", v: String(frame.stops.count), u: "站"),
            (l: "模拟车程", v: "约 \(max(1, Int(mm.rounded())))", u: "分钟"),
        ]
        return AnyView(
            VStack(alignment: .leading, spacing: 10 * s) {
                HStack {
                    Text("ROUTE COMPLETE · 全程完成")
                    Spacer()
                    Text(String(format: "%02d/%02d", frame.stops.count, frame.stops.count))
                        .foregroundStyle(HUDColor.ink(t, 0.6))
                }
                .font(.system(size: 13 * s, design: .monospaced))
                .foregroundStyle(HUDColor.accent(t))
                HStack(spacing: 10 * s) {
                    ForEach([0, 1, 2], id: \.self) { i in
                        let delay = 6.0 + Double(i) * 5.0
                        let k = HUDSpring.value(frame: frame.summary * 30 - delay,
                                                damping: 13, stiffness: 180, mass: 0.6)
                        VStack(alignment: .leading, spacing: 4 * s) {
                            Text(items[i].l)
                                .font(.system(size: 13 * s))
                                .foregroundStyle(HUDColor.ink(t, 0.6))
                            HStack(alignment: .firstTextBaseline, spacing: 4 * s) {
                                Text(items[i].v)
                                    .font(.system(size: 38 * s, weight: .heavy, design: .rounded))
                                    .foregroundStyle(i == 0 ? HUDColor.accent(t) : HUDColor.fg(t))
                                Text(items[i].u)
                                    .font(.system(size: 15 * s))
                                    .foregroundStyle(HUDColor.ink(t, 0.65))
                            }
                        }
                        .opacity(min(1, k * 1.4))
                        .offset(y: CGFloat((1 - k) * 16) * s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !frame.texts.via.isEmpty {
                    Text(frame.texts.via)
                        .font(.system(size: 14 * s))
                        .foregroundStyle(HUDColor.ink(t, 0.7))
                        .lineLimit(1)
                }
            }
            .padding(16 * s)
            .frame(width: min(W - 32 * s, 420 * s), alignment: .leading)
            .background(HUDColor.glass(t))
            .clipShape(RoundedRectangle(cornerRadius: 16 * s))
            .overlay(RoundedRectangle(cornerRadius: 16 * s).stroke(HUDColor.accent(t, 0.28), lineWidth: 1))
            .hudShadow(t, s: s, corner: 16 * s)
            .opacity(min(1, pop * 1.5))
            .offset(y: CGFloat((1 - pop) * 26) * s)
        )
    }
}

// MARK: - 地图署名（对齐 Hud.tsx Attribution：许可要求，始终显示）

private struct Attribution: View {
    let frame: HUDFrame
    let W: CGFloat, s: CGFloat
    let H: CGFloat
    let bottomInset: CGFloat
    var body: some View {
        let t = frame.theme
        // 原项目：enter = spring(frame - 6, damping 200, duration 24)，opacity = max(0.6, enter)
        let enter = min(1, max(0, HUDSpring.value(frame: Double(frame.frame - 6), damping: 200, stiffness: 210)))
        let txt = "© OpenStreetMap contributors · OpenMapTiles · OpenFreeMap"
            + (t.terrain != nil ? " · Terrain Tiles © Mapzen" : "")
        return VStack {
            Spacer(minLength: 0)
            HStack {
                Text(txt)
                    .font(.system(size: 10 * s, design: .monospaced))
                    .foregroundStyle(HUDColor.ink(t, 0.4))
                Spacer()
            }
            .padding(.horizontal, 16 * s)
            .padding(.bottom, bottomInset
                     + (frame.show.dashboard ? HUDMetrics.bottomPanelHeight(s) + 8 * s : 12 * s))
            .opacity(0.6 + 0.4 * CGFloat(enter))
        }
        .frame(width: W, height: H, alignment: .bottom)
    }
}

// MARK: - 底部仪表盘（对齐 Hud.tsx BottomPanel：经纬度/速度/里程/进度 + 进度条）

private struct BottomPanel: View {
    let frame: HUDFrame
    let W: CGFloat, s: CGFloat
    let H: CGFloat
    let bottomInset: CGFloat
    var body: some View {
        let t = frame.theme
        let enter = min(1, max(0, HUDSpring.value(frame: Double(frame.frame - 6), damping: 200, stiffness: 210)))
        let mm = frame.tripSeconds / 60
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 8 * s) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4 * s) {
                        Text("LNG / LAT")
                            .font(.system(size: 11 * s, design: .monospaced))
                            .foregroundStyle(HUDColor.ink(t, 0.55))
                        Text(String(format: "%.6f°E\n%.6f°N", frame.head.longitude, frame.head.latitude))
                            .font(.system(size: 15 * s, design: .monospaced))
                            .foregroundStyle(HUDColor.fg(t))
                            .lineSpacing(4 * s)
                    }
                    Spacer()
                    Metric(t: t, label: "SPEED", value: String(Int(frame.speedKmh.rounded())), unit: "KM/H", accent: true, s: s)
                    Spacer()
                    Metric(t: t, label: "DIST", value: String(format: "%.1f", frame.km), unit: "/\(String(format: "%.1f", frame.routeKM))", s: s)
                    Spacer()
                    Metric(t: t, label: "PROGRESS", value: String(Int(frame.progress * 100)), unit: "%", s: s)
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(HUDColor.ink(t, 0.2)).frame(height: 4 * s)
                    Capsule()
                        .fill(LinearGradient(colors: [HUDColor.hex(t.halo), HUDColor.accent(t)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(0, CGFloat(frame.progress)) * (W - 64 * s), height: 4 * s)
                }
            }
            .padding(.horizontal, 20 * s)
            .padding(.vertical, 14 * s)
            .frame(width: W - 24 * s)
            .background(HUDColor.glass(t))
            .clipShape(RoundedRectangle(cornerRadius: 16 * s))
            .overlay(RoundedRectangle(cornerRadius: 16 * s).stroke(HUDColor.accent(t, 0.28), lineWidth: 1))
            .hudShadow(t, s: s, corner: 16 * s)
            .overlay(alignment: .topTrailing) {
                Text(String(format: "TRIP %02d:%02d", Int(mm) % 60, Int((mm.truncatingRemainder(dividingBy: 1)) * 60)))
                    .font(.system(size: 11 * s, design: .monospaced))
                    .foregroundStyle(HUDColor.ink(t, 0.5))
                    .padding(.trailing, 20 * s)
                    .offset(y: -22 * s)
            }
            .opacity(enter)
            .offset(y: CGFloat((1 - enter) * 20) * s)
            .padding(.bottom, bottomInset + 4)
        }
        .frame(width: W, height: H, alignment: .bottom)
    }
}

private struct Metric: View {
    let t: LabTheme
    let label: String, value: String, unit: String
    var accent: Bool = false
    let s: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 4 * s) {
            Text(label)
                .font(.system(size: 11 * s, design: .monospaced))
                .foregroundStyle(HUDColor.ink(t, 0.55))
            HStack(alignment: .firstTextBaseline, spacing: 4 * s) {
                Text(value)
                    .font(.system(size: 30 * s, weight: .bold, design: .rounded))
                    .foregroundStyle(accent ? HUDColor.accent(t) : HUDColor.fg(t))
                Text(unit)
                    .font(.system(size: 13 * s))
                    .foregroundStyle(HUDColor.ink(t, 0.6))
            }
        }
    }
}

// MARK: - 移轴模糊（对齐 TravelMap.tsx TiltShift：backdrop-filter: blur(7px) saturate(115%) + 渐变遮罩）

/// 背景模糊（真 backdrop-filter，而非 .ultraThinMaterial 的磨砂加亮）：
/// 用 UIVisualEffectView 对身后地图做真实模糊，并按 strength 选模糊档位。
private struct BackdropBlur: UIViewRepresentable {
    let style: UIBlurEffect.Style
    func makeUIView(context: Context) -> UIVisualEffectView {
        let v = UIVisualEffectView(effect: UIBlurEffect(style: style))
        v.backgroundColor = .clear
        return v
    }
    func updateUIView(_ v: UIVisualEffectView, context: Context) {
        let e = UIBlurEffect(style: style)
        if v.effect?.isEqual(e) != true { v.effect = e }
    }
}

struct TiltShiftOverlay: View {
    let strength: CGFloat
    var body: some View {
        GeometryReader { g in
            let H = g.size.height
            let blurStyle: UIBlurEffect.Style = strength >= 0.7 ? .regular
                : (strength >= 0.4 ? .systemThinMaterial : .systemUltraThinMaterial)
            VStack {
                band(height: H * 0.32, top: true, blurStyle: blurStyle)
                Spacer()
                band(height: H * 0.32, top: false, blurStyle: blurStyle)
            }
        }
        .allowsHitTesting(false)
    }
    private func band(height: CGFloat, top: Bool, blurStyle: UIBlurEffect.Style) -> some View {
        ZStack {
            BackdropBlur(style: blurStyle)
            // 近似 saturate(115%)：极低透明度暖色叠加，抬升模糊区饱和度而不偏色
            Color(white: 1.0).opacity(0.03)
        }
        .frame(height: height)
        .mask(LinearGradient(colors: top
                             ? [Color.black.opacity(strength), .clear]
                             : [.clear, Color.black.opacity(strength)],
                             startPoint: top ? .top : .bottom,
                             endPoint: top ? .bottom : .top))
    }
}
