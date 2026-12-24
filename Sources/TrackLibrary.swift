import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 轨迹读取（GPX 导入 / 持久化 / 列表 / 切换）

extension UTType {
    /// GPX 专用 UTI：Info.plist 已声明 com.topografix.gpx（导入类型），解析不到时退回 XML
    static var gpx: UTType { UTType(filenameExtension: "gpx") ?? .xml }
}

struct TrackItem: Identifiable, Equatable {
    let id: String          // 文件名（含 .gpx），同时作为唯一键
    let url: URL
    let name: String        // GPX <trk><name> 或文件名
    let points: Int
    let km: Double
    let seconds: Double
    let size: Int64
    let added: Date
    /// 坐标系标注（自动判定 / 手动指定后的实际来源）
    let coordNote: String

    var durationText: String {
        let sec = max(1, Int(seconds.rounded()))
        if sec >= 3600 { return String(format: "%.1f 小时", Double(sec) / 3600) }
        if sec >= 60 { return "\(sec / 60) 分钟" }
        return "\(sec) 秒"
    }
    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

/// 自动识别 + 自动配准的产物
struct AutoAlignOutcome {
    let solution: AutoAlign.Solution
    let system: CoordSystem   // 几何识别最终采用的源坐标系
    let switched: Bool        // 与原线索判定不同、已写回该文件坐标系设置
}

@MainActor
final class TrackLibrary: ObservableObject {

    /// 轨迹存放目录：Documents/Tracks（UIFileSharingEnabled 打开，可直接从「文件」App 放入 GPX）
    static let folderName = "Tracks"
    private static let seededKey = "lab.seededDemo.v1"
    private static let lastKey = "lab.trackID"

    @Published var items: [TrackItem] = []
    @Published var selectedID: String?
    @Published var lastError: String?
    /// 当前底图源：决定轨迹输出坐标系（高德=.gcj02 零偏移；矢量=.wgs84 + 自动配准）
    @Published var basemap: MapBasemap = .saved {
        didSet { MapBasemap.saved = basemap }
    }

    /// 按当前底图目标坐标系解析 GPX（高德栅格→GCJ-02 与底图同源零偏移；矢量→WGS-84）
    private func parse(_ text: String, name: String, id: String? = nil,
                       coord: CoordSystem? = nil,
                       east: Double = 0, north: Double = 0) -> LabTrack? {
        LabGPX.parse(text, fallbackName: name, coord: coord ?? setting(for: id ?? name),
                     shiftEast: east, shiftNorth: north, target: basemap.datum)
    }
    /// 同一文件重复导入 / 重载时自增，触发界面重建地图
    @Published var reloadToken = 0
    /// 底图配准偏移变化时自增，触发当前轨迹轻量重贴（不重建地图、不重载样式）
    @Published var calibVersion = 0

    private static let coordMapKey = "lab.coordMap"
    private static let calibMapKey = "lab.calibMap"

    /// 单条轨迹的坐标系指定（auto 走自动识别）；未设置默认 auto
    func setting(for id: String) -> CoordSystem {
        let map = UserDefaults.standard.dictionary(forKey: Self.coordMapKey) as? [String: String] ?? [:]
        return CoordSystem(rawValue: map[id] ?? "") ?? .auto
    }

    /// 手动指定某条轨迹的坐标系并立即按新坐标重读（列表/当前地图同步刷新）
    func setSetting(_ sys: CoordSystem, for id: String) {
        var map = UserDefaults.standard.dictionary(forKey: Self.coordMapKey) as? [String: String] ?? [:]
        map[id] = sys.rawValue
        UserDefaults.standard.set(map, forKey: Self.coordMapKey)
        lastError = nil
        refresh()
        if selectedID == id { reloadToken += 1 }
    }

    private func writeSetting(_ sys: CoordSystem, for id: String) {
        var map = UserDefaults.standard.dictionary(forKey: Self.coordMapKey) as? [String: String] ?? [:]
        map[id] = sys.rawValue
        UserDefaults.standard.set(map, forKey: Self.coordMapKey)
    }

    // MARK: 底图配准偏移（米，东 + / 北 +，按文件记忆）

    /// 某条轨迹的底图配准偏移；未设置返回 (0, 0)
    func calibration(for id: String) -> (east: Double, north: Double) {
        let map = UserDefaults.standard.dictionary(forKey: Self.calibMapKey) as? [String: [Double]] ?? [:]
        guard let a = map[id], a.count == 2 else { return (0, 0) }
        return (a[0], a[1])
    }

    // MARK: 自动识别与自动配准（导入后自动执行，无需手动选择）

    /// 某条轨迹自动识别的进度 / 结果 / 失败原因（轨迹列表与校正面板直接显示）
    @Published var autoCalib: [String: String] = [:]
    /// 正在自动求解的轨迹 id 集合
    @Published var autoRunning: Set<String> = []
    private var autoTasks: [String: Task<Void, Never>] = [:]
    private var autoGen: [String: Int] = [:]
    private static let autoTriedKey = "lab.autoCalibTried.v1"

    private func autoTried() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.autoTriedKey) ?? [])
    }

    private func markAutoTried(_ id: String) {
        var s = autoTried()
        if s.insert(id).inserted {
            UserDefaults.standard.set(Array(s), forKey: Self.autoTriedKey)
        }
    }

    /// 导入 / 首次显示后自动调用：没跑过、且当前没有偏移记录的文件自动跑一次。
    /// 坐标系先按 creator/文件名线索定，线索不贴合路网时自动枚举 WGS-84 / GCJ-02 / BD-09 按高斯分择优。
    func autoCalibrateIfNeeded(id: String) {
        // 高德栅格底图与国内轨迹同源 GCJ-02，零偏移，无需配准
        guard basemap == .vector else { return }
        guard autoTasks[id] == nil else { return }
        let c = calibration(for: id)
        if abs(c.east) >= 0.01 || abs(c.north) >= 0.01 { return }   // 已有偏移：不覆盖
        if autoTried().contains(id) { return }                      // 自动跑过（含失败）：不重复打扰
        startAutoCalibrate(id: id, deadlineSeconds: 22)
    }

    /// 校正面板「重新配准」按钮：失败后手动重跑
    func retryAutoCalibrate(id: String) {
        startAutoCalibrate(id: id, deadlineSeconds: 25)
    }

    /// 自动流程：等地图把轨迹渲染出来、视口路网加载到街道级后解算，通常 1–3 次尝试即成功。
    /// 到时限仍未通过则记一次失败并保留原值（不写偏移），用户仍可在校正面板重新配准或手调滑杆。
    private func startAutoCalibrate(id: String, deadlineSeconds: Double) {
        autoTasks[id]?.cancel()
        let gen = (autoGen[id] ?? 0) + 1
        autoGen[id] = gen
        autoRunning.insert(id)
        autoCalib[id] = "自动识别坐标系并配准路网中…"
        let deadline = Date().addingTimeInterval(deadlineSeconds)
        let task = Task { @MainActor [weak self] in
            var lastError = "地图还没就绪"
            var done = false
            var reachedSolve = false   // 是否真的拿到路网做过解算（区分「路网没就绪」与「拟合不通过」）
            while !Task.isCancelled {
                guard let s = self else { break }
                if s.autoGen[id] != gen { return }
                if s.selectedID == id, s.items.contains(where: { $0.id == id }) {
                    let r = s.autoAlign(id: id)
                    if let out = r.outcome {
                        let sol = out.solution
                        let c = s.calibration(for: id)
                        s.autoCalib[id] = String(
                            format: "已自动识别 %@ · 配准 东%+.1f 北%+.1f m｜命中 %.0f%%｜残差 %.1f m（配准前 %.1f m）｜%d 点/%d 段",
                            out.system.shortTitle, c.east, c.north,
                            sol.matched * 100, sol.residual, sol.before, sol.samples, sol.segments)
                        s.markAutoTried(id)
                        done = true
                        break
                    }
                    if let e = r.error {
                        lastError = e
                        if e.contains("匹配未通过") || e.contains("解析失败") || e.contains("读取文件失败") {
                            reachedSolve = true
                        }
                    }
                }
                if Date() >= deadline { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            // 只有最新一代任务才收尾：旧任务被 cancel 后的清理不能覆盖新任务的运行状态
            guard let s = self, s.autoGen[id] == gen else { return }
            if !done && !Task.isCancelled {
                if reachedSolve {
                    s.markAutoTried(id)   // 真实拟合不通过：不再每次自动重跑
                    s.autoCalib[id] = "自动配准未通过：\(lastError)"
                } else {
                    // 地图 / 路网一直没就绪：不记失败，下次再显示这条轨迹自动重试
                    s.autoCalib[id] = "自动配准暂未完成（路网未就绪），下次显示这条轨迹会再自动配准"
                }
            }
            s.autoRunning.remove(id)
            s.autoTasks[id] = nil
        }
        autoTasks[id] = task
    }

    /// 自动解算：按候选坐标系把轨迹解析为 WGS-84（不带旧偏移）再与当前视口路网做平移拟合，
    /// 取高斯分最高且通过验收（命中 ≥50%、残差 ≤8 m、高斯分 ≥0.30）的候选；auto 模式下几何
    /// 识别结果与原线索不同时写回该文件坐标系。解出的东/北偏移按 0.1 m 落盘并触发轻量重贴。
    func autoAlign(id: String) -> (outcome: AutoAlignOutcome?, error: String?) {
        guard basemap == .vector else { return (nil, "高德精准底图与轨迹同源零偏移，无需配准；切到矢量艺术底图才会配准") }
        guard selectedID == id else {
            return (nil, "先点选这条轨迹（让地图显示它）再自动配准")
        }
        guard let item = items.first(where: { $0.id == id }) else { return (nil, "轨迹不在列表中") }
        guard let data = try? Data(contentsOf: item.url) else { return (nil, "读取文件失败") }
        guard let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else { return (nil, "文件编码无法识别") }
        guard let host = MapLibreHost.current else { return (nil, "地图还没就绪") }
        let roads = host.roadPolylines()
        guard roads.count >= 8 else { return (nil, "视口路网还没加载完") }

        let choice = setting(for: id)
        let clue = CoordSystem.resolved(choice, text: text, fileName: item.id)
        var candidates: [CoordSystem] = [clue]
        if choice == .auto {
            for c in [CoordSystem.wgs84, .gcj02, .bd09] where !candidates.contains(c) {
                candidates.append(c)
            }
        }

        var best: (sol: AutoAlign.Solution, sys: CoordSystem)?
        for sys in candidates {
            // 自动配准在矢量底图（WGS-84）下做，把各候选源坐标系统一转成 WGS-84 再拟合路网
            guard let base = LabGPX.parse(text, fallbackName: item.name, coord: sys,
                                          shiftEast: 0, shiftNorth: 0, target: .wgs84) else { continue }
            guard let sol = AutoAlign.solve(trace: base.samples.map { $0.coord }, roads: roads) else { continue }
            if best == nil || sol.score > best!.sol.score { best = (sol, sys) }
            // 线索候选贴合已经很紧：坐标系判定可信，不再枚举其它坐标系（省 2–3 次解算）
            if sys == clue && sol.matched >= 0.80 && sol.score >= 0.60 { break }
        }
        guard let found = best else {
            return (nil, "路网不足或匹配未通过（命中<50% 或残差>8m）")
        }

        var switched = false
        if choice == .auto && found.sys != clue {
            writeSetting(found.sys, for: id)
            refresh()               // 列表坐标系标注同步为几何识别结果
            switched = true
        }
        setCalibration(east: found.sol.east, north: found.sol.north, for: id)
        return (AutoAlignOutcome(solution: found.sol, system: found.sys, switched: switched), nil)
    }

    /// 保存偏移（吸附到 0.1m 步进）并即时重贴：refresh 重算列表标注 + calibVersion 通知界面轻量重载
    func setCalibration(east: Double, north: Double, for id: String) {
        let e = (east * 10).rounded() / 10
        let n = (north * 10).rounded() / 10
        var map = UserDefaults.standard.dictionary(forKey: Self.calibMapKey) as? [String: [Double]] ?? [:]
        if abs(e) < 0.01 && abs(n) < 0.01 {
            map.removeValue(forKey: id)
        } else {
            map[id] = [e, n]
        }
        UserDefaults.standard.set(map, forKey: Self.calibMapKey)
        lastError = nil
        // 列表标注就地更新（不重读全部文件；平移不改变里程）
        if let i = items.firstIndex(where: { $0.id == id }) {
            let it = items[i]
            var note = it.coordNote.components(separatedBy: " · 校准 ").first ?? it.coordNote
            if abs(e) >= 0.01 || abs(n) >= 0.01 {
                note += String(format: " · 校准 东%+.1f 北%+.1f m", e, n)
            }
            items[i] = TrackItem(id: it.id, url: it.url, name: it.name, points: it.points,
                                 km: it.km, seconds: it.seconds, size: it.size, added: it.added,
                                 coordNote: note)
        }
        calibVersion += 1
    }

    var dir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = docs.appendingPathComponent(Self.folderName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        return d
    }

    // MARK: 列表刷新

    func refresh() {
        seedDemoIfNeeded()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                options: [.skipsHiddenFiles])) ?? []
        var out: [TrackItem] = []
        for u in urls where u.pathExtension.lowercased() == "gpx" {
            guard let data = try? Data(contentsOf: u) else { continue }
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            let fallback = u.deletingPathExtension().lastPathComponent
            let cal = calibration(for: u.lastPathComponent)
            let parsed = text.flatMap { parse($0, name: fallback, id: u.lastPathComponent, east: cal.east, north: cal.north) }
            let sys = CoordSystem.resolved(setting(for: u.lastPathComponent), text: text ?? "", fileName: fallback)
            let rv = try? u.resourceValues(forKeys: Set(keys))
            let datum = basemap.datum
            var coordNote = sys == datum ? datum.shortTitle : "\(sys.shortTitle)→\(datum.shortTitle)"
            // 逆变换回代自检：P → WGS-84 → 正向回源坐标系，残差直接标在列表上（亚毫米才算对齐）
            if sys != .wgs84, let fp = text.flatMap({ LabGPX.rawFirstPoint($0) }) {
                let mm = ChinaCoord.roundTripErrorMeters(lat: fp.lat, lon: fp.lon, from: sys) * 1000
                coordNote += String(format: " · 回代 %.4fmm", mm)
            }
            if basemap == .vector && (abs(cal.east) >= 0.01 || abs(cal.north) >= 0.01) {
                coordNote += String(format: " · 校准 东%+.1f 北%+.1f m", cal.east, cal.north)
            }
            out.append(TrackItem(
                id: u.lastPathComponent,
                url: u,
                name: parsed?.name ?? fallback,
                points: parsed?.count ?? 0,
                km: (parsed?.totalDist ?? 0) / 1000,
                seconds: parsed?.totalTime ?? 0,
                size: Int64(rv?.fileSize ?? data.count),
                added: rv?.contentModificationDate ?? .distantPast,
                coordNote: coordNote))
        }
        // 内置演示固定排第一，其余按修改时间倒序
        items = out.sorted { a, b in
            if a.id == "demo.gpx" { return b.id != "demo.gpx" }
            if b.id == "demo.gpx" { return false }
            return a.added > b.added
        }
        if selectedID == nil || !items.contains(where: { $0.id == selectedID }) {
            selectedID = items.first?.id
        }
    }

    func track(for item: TrackItem) -> LabTrack? {
        guard let data = try? Data(contentsOf: item.url) else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        let cal: (east: Double, north: Double) = basemap == .vector
            ? calibration(for: item.id) : (east: 0, north: 0)
        return text.flatMap { parse($0, name: item.name, id: item.id, east: cal.east, north: cal.north) }
    }

    // MARK: 导入 / 删除

    /// 导入一个外部 GPX（文件选择器 / 其他 App 打开 / 分享）。成功返回 nil，失败返回错误文案。
    /// coord 为源文件坐标系（默认自动）；原始文件按原样保存，不破坏字节。
    @discardableResult
    func importFile(_ url: URL, coord: CoordSystem = .auto) -> String? {
        lastError = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            return store("无法读取文件（权限不足或文件已移动）")
        }
        guard data.count <= 32 * 1024 * 1024 else {
            return store("文件过大（上限 32MB）")
        }
        guard let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else {
            return store("文件编码无法识别")
        }
        let base = sanitize(url.deletingPathExtension().lastPathComponent)
        guard LabGPX.parse(text, fallbackName: base, coord: coord, target: basemap.datum) != nil else {
            return store("不是有效的 GPX 轨迹（至少需要 2 个点）")
        }
        var target = dir.appendingPathComponent(base + ".gpx")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            if let old = try? Data(contentsOf: target), old == data { break }  // 同一文件重复导入：直接选中
            target = dir.appendingPathComponent("\(base)-\(n).gpx")
            n += 1
        }
        do {
            let old = try? Data(contentsOf: target)
            if old != data { try data.write(to: target, options: .atomic) }
        } catch {
            return store("保存失败：\(error.localizedDescription)")
        }
        let newID = target.lastPathComponent
        let oldSelected = selectedID
        writeSetting(coord, for: newID)
        refresh()
        selectedID = newID
        if oldSelected == newID { reloadToken += 1 }
        lastError = nil
        return nil
    }

    func delete(_ id: String) {
        guard id != "demo.gpx" else { return }
        let u = dir.appendingPathComponent(id)
        try? FileManager.default.removeItem(at: u)
        var map = UserDefaults.standard.dictionary(forKey: Self.coordMapKey) as? [String: String] ?? [:]
        if map.removeValue(forKey: id) != nil {
            UserDefaults.standard.set(map, forKey: Self.coordMapKey)
        }
        lastError = nil
        refresh()
    }

    private func store(_ msg: String) -> String {
        lastError = msg
        return msg
    }

    private func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let t = s.components(separatedBy: bad).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var out = t.isEmpty ? "轨迹" : String(t.prefix(60))
        if out.lowercased() == "demo" { out = "demo-导入" }
        return out
    }

    // MARK: 首次启动种入内置演示轨迹

    private func seedDemoIfNeeded() {
        let fm = FileManager.default
        let u = dir.appendingPathComponent("demo.gpx")
        if fm.fileExists(atPath: u.path) { return }
        if UserDefaults.standard.bool(forKey: Self.seededKey) { return }
        var data: Data?
        if let b = Bundle.main.url(forResource: "demo", withExtension: "gpx") {
            data = try? Data(contentsOf: b)
        }
        if data == nil { data = Self.generatedDemoGPX().data(using: .utf8) }
        try? data?.write(to: u, options: .atomic)
        UserDefaults.standard.set(true, forKey: Self.seededKey)
    }

    /// 资源缺失兜底：用内嵌 114 点重建 GPX 文本
    static func generatedDemoGPX() -> String {
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="ReplayLab-gcj02" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>上海闵行 → 玉佛禅寺</name><trkseg>
        """
        for p in LabEmbedded.points {
            s += String(format: "<trkpt lat=\"%.6f\" lon=\"%.6f\"><speed>%.3f</speed></trkpt>\n",
                        p.0, p.1, p.2)
        }
        s += "</trkseg></trk></gpx>"
        return s
    }
}

// MARK: - 轨迹库面板（导入 / 选择 / 删除）

struct TrackSheet: View {
    @ObservedObject var library: TrackLibrary
    let currentID: String?
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showImporter = false
    @State private var errorText: String?
    @State private var calibItem: TrackItem?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        errorText = nil
                        library.lastError = nil
                        showImporter = true
                    } label: {
                        Label("导入 GPX 轨迹…", systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.semibold))
                    }
                    if let e = errorText ?? library.lastError {
                        Text(e)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Text("支持 .gpx（自动识别 <trkpt>/<rtept>/<wpt>），可从「文件」多选导入。默认「高德精准」底图：按 creator / 文件名线索识别 GCJ-02 / BD-09 / WGS-84 并统一归算到高德 GCJ-02 坐标系，与底图同源、零偏移、无需配准、不卡顿；切到「矢量艺术」底图时才会统一转 WGS-84 并自动配准 OSM 路网。文件保存在 Documents/Tracks，也可在「文件」App 的 ReplayLab 文件夹放入 GPX；其他 App「打开方式 → 回溯动画实验室」同样自动读入。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if library.items.isEmpty {
                        Text("暂无轨迹").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(library.items) { item in
                        Button {
                            onPick(item.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: item.id == "demo.gpx"
                                      ? "sparkles"
                                      : "point.topleft.down.to.point.bottomright.curvepath")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(item.id == currentID ? Color.accentColor : Color.secondary)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(item.points) 点 · \(String(format: "%.2f", item.km)) km · \(item.durationText) · \(item.sizeText)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text("\(item.id) · \(item.coordNote)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                    if let st = library.autoCalib[item.id] {
                                        Text(st)
                                            .font(.caption2)
                                            .foregroundStyle(st.contains("未通过") ? Color.red : Color.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 4)
                                if item.id == currentID {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            if item.id != "demo.gpx" {
                                Button(role: .destructive) {
                                    library.delete(item.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                        .contextMenu {
                            Text("坐标系（当前解析：\(item.coordNote)）")
                            ForEach(CoordSystem.allCases) { c in
                                Button {
                                    library.setSetting(c, for: item.id)
                                } label: {
                                    if library.setting(for: item.id) == c {
                                        Label(c.title, systemImage: "checkmark")
                                    } else {
                                        Text(c.title)
                                    }
                                }
                            }
                            Divider()
                            Button {
                                DispatchQueue.main.async { calibItem = item }
                            } label: {
                                Label("底图偏移校准…", systemImage: "scope")
                            }
                            if item.id != "demo.gpx" {
                                Button(role: .destructive) {
                                    library.delete(item.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    Text("已读取轨迹（\(library.items.count)）")
                } footer: {
                    Text("每条轨迹导入后自动识别坐标系并自动配准到路网，不需要手动选择；少数识别偏差很大时可长按这条用「坐标系」强制指定（会按新坐标系重算）或打开「底图偏移校准」手动微调/重新配准。")
                        .font(.caption2)
                }
            }
            .navigationTitle("轨迹读取")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.gpx, .xml, .data],
                          allowsMultipleSelection: true) { result in
                handleImport(result)
            }
            .sheet(item: $calibItem) { item in
                TrackCalibrationSheet(library: library, item: item)
                    .presentationDetents([.height(470), .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let e):
            errorText = "选择文件失败：\(e.localizedDescription)"
        case .success(let urls):
            var errs: [String] = []
            var lastID: String?
            for u in urls {
                if let e = library.importFile(u) {
                    errs.append("\(u.lastPathComponent)：\(e)")
                } else {
                    lastID = library.selectedID
                }
            }
            errorText = errs.isEmpty ? nil : errs.joined(separator: "\n")
            if let id = lastID {
                onPick(id)
                dismiss()
            }
        }
    }
}

// MARK: - 底图偏移校准（MapLibre OSM 底图 vs 国内路网的局部配准）

struct TrackCalibrationSheet: View {
    @ObservedObject var library: TrackLibrary
    let item: TrackItem

    @Environment(\.dismiss) private var dismiss
    @State private var east: Double = 0
    @State private var north: Double = 0
    @State private var loaded = false

    private let lim: Double = 50

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("轨迹").foregroundStyle(.secondary)
                        Spacer()
                        Text(item.name).lineLimit(1)
                    }
                    HStack {
                        Text("当前偏移").foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "东 %+.1f m · 北 %+.1f m", east, north))
                            .monospacedDigit()
                    }
                    Text("整条轨迹按东/北平移贴到底图路网上：向东为正、向北为正，步进 0.5 m，范围 ±\(Int(lim)) m。按文件名记忆，只作用于这一条；松手即重贴（保留进度，不重建地图、不重载样式）。默认「高德精准」底图与国内轨迹同源 GCJ-02，零偏移、无需校准；此面板只在「矢量艺术」底图下生效。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Section {
                    HStack(spacing: 8) {
                        Label("自动识别 · 自动配准", systemImage: "wand.and.stars")
                        Spacer()
                        if library.autoRunning.contains(item.id) {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("重新配准") {
                                library.retryAutoCalibrate(id: item.id)
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    if let n = library.autoCalib[item.id] {
                        Text(n)
                            .font(.caption2)
                            .foregroundStyle(n.contains("未通过") ? Color.red : Color.secondary)
                            .monospacedDigit()
                    } else {
                        Text("导入后已自动执行，无需手动选择。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text("导入时已自动跑完：先按 creator / 文件名线索判定坐标系，再用当前视口 OSM 路网做平移拟合（2.5 m 格投票 + 鲁棒 ICP + 高斯打分，命中 ≥50%、残差 ≤8 m、高斯分 ≥0.30 才采纳）；线索判定不贴合时自动枚举 WGS-84 / GCJ-02 / BD-09 按贴合度择优并写回该文件。只有自动未通过或想手动修正时才需要下面的滑杆 / 重新配准。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("自动识别与配准")
                }

                Section("东西方向（东 + / 西 −）") {
                    axisRow($east, suffix: "东")
                }

                Section("南北方向（北 + / 南 −）") {
                    axisRow($north, suffix: "北")
                }

                Section {
                    Button("重置为 0（贴回原始坐标）") {
                        east = 0
                        north = 0
                        apply()
                    }
                }
            }
            .navigationTitle("底图偏移校准")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                let c = library.calibration(for: item.id)
                east = c.east
                north = c.north
            }
            .onChange(of: library.calibVersion) { _, _ in
                // 自动配准 / 重新配准写入落盘后同步滑杆，避免 onDisappear 用旧 state 覆盖新值
                let c = library.calibration(for: item.id)
                east = c.east
                north = c.north
            }
            .onDisappear { apply() }
        }
    }

    private func axisRow(_ value: Binding<Double>, suffix: String) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    nudge(value, -1)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Slider(value: value, in: -lim...lim, step: 0.5, onEditingChanged: { editing in
                    if !editing { apply() }
                })

                Button {
                    nudge(value, 1)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            HStack {
                Text("−\(Int(lim)) m")
                Spacer()
                Text(String(format: "%@ %+.1f m", suffix, value.wrappedValue)).monospacedDigit()
                Spacer()
                Text("+\(Int(lim)) m")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func nudge(_ v: Binding<Double>, _ d: Double) {
        v.wrappedValue = min(lim, max(-lim, v.wrappedValue + d * 0.5))
        apply()
    }

    private func apply() {
        let cur = library.calibration(for: item.id)
        if abs(cur.east - east) < 0.01 && abs(cur.north - north) < 0.01 { return }
        library.setCalibration(east: east, north: north, for: item.id)
    }
}
