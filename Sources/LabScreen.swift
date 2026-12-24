import Foundation
import SwiftUI
import MapLibre

// MARK: - 地图宿主（MapLibre）

struct LabMapHost: UIViewRepresentable {
    @ObservedObject var core: ReplayCore
    let track: LabTrack

    final class Coordinator {
        let core: ReplayCore
        var appliedSig: String = ""
        init(core: ReplayCore) { self.core = core }
    }

    func makeCoordinator() -> Coordinator { Coordinator(core: core) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero)
        core.attach(map, track: track)
        context.coordinator.appliedSig = track.signature
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        // 底图偏移校准：track 几何变了才替换时间轴（保进度、不重建地图/不重载样式）。
        // 用签名比较而非外部版本号：@Published 触发的 body 重算早于 onChange 更新 track。
        if context.coordinator.appliedSig != track.signature {
            context.coordinator.appliedSig = track.signature
            core.replaceTrack(track)
        }
    }

    static func dismantleUIView(_ map: MLNMapView, coordinator: Coordinator) {
        // 切换轨迹/重建宿主时卸载旧地图；仅当它仍是当前宿主才 detach
        coordinator.core.detachIfCurrent(map)
    }
}

// MARK: - 主界面

struct LabScreen: View {
    @StateObject private var core = ReplayCore()
    @StateObject private var library = TrackLibrary()
    @State private var track: LabTrack?
    @State private var loadedID: String?
    @State private var trackError: String?
    @State private var showSettings = false
    @State private var showTracks = false

    var body: some View {
        GeometryReader { geo in
            let s = HUDMetrics.scale(geo.size.width, geo.size.height)
            ZStack {
                if let track = track {
                    LabMapHost(core: core, track: track)
                        .id("\(loadedID ?? "track")-\(library.reloadToken)")
                        .ignoresSafeArea()

                    // 移轴模糊垫在 HUD 之下（对齐原项目：TiltShift 在 MapLayer 内，只虚化地图、不虚化卡片）
                    if let hf = core.hudFrame, hf.theme.tiltShift {
                        TiltShiftOverlay(strength: 0.75)
                            .ignoresSafeArea()
                    }
                    // 原项目 HUD：与地图同源的成片画面层（安全区高度传给 HUD，顶部避开状态栏）
                    if let hf = core.hudFrame {
                        LabHUD(frame: hf,
                               topInset: geo.safeAreaInsets.top,
                               bottomInset: geo.safeAreaInsets.bottom,
                               bottomExtra: HUDMetrics.bottomBarReserve)
                            .ignoresSafeArea()
                    }
                    // 小红书遮挡区预览（仅 9:16 且开关打开、非纯净预览）
                    if core.showSafeZones, !core.cleanPreview, let hf = core.hudFrame,
                       !hf.layout.safeZones.isEmpty {
                        SafeZonesOverlay(layout: hf.layout).ignoresSafeArea()
                    }

                    if core.cleanPreview {
                        cleanOverlay(s: s)
                    } else {
                        labOverlay(s: s)
                    }
                } else {
                    VStack(spacing: 12) {
                        if let e = trackError {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("轨迹读取失败").font(.headline)
                            Text(e)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("打开轨迹库") { showTracks = true }
                                .buttonStyle(.borderedProminent)
                        } else {
                            ProgressView("加载轨迹…")
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            LabSettingsSheet(core: core)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showTracks) {
            TrackSheet(library: library, currentID: loadedID) { id in
                library.selectedID = id
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onAppear {
            library.refresh()
            if let saved = UserDefaults.standard.string(forKey: "lab.trackID"),
               library.items.contains(where: { $0.id == saved }) {
                library.selectedID = saved
            }
            loadTrack(library.selectedID)
        }
        .onChange(of: library.selectedID) { _, id in loadTrack(id) }
        .onChange(of: library.reloadToken) { _, _ in
            // 同一文件重复导入：强制重建地图与时间轴
            loadedID = nil
            loadTrack(library.selectedID)
        }
        .onChange(of: library.calibVersion) { _, _ in
            // 底图偏移校准：按新偏移重读当前轨迹，只更新 track 触发轻量重贴（不重建地图）
            guard let id = library.selectedID ?? loadedID,
                  let item = library.items.first(where: { $0.id == id }),
                  let t = library.track(for: item) else { return }
            trackError = nil
            track = t
        }
        .onChange(of: core.basemap) { _, b in
            // 底图切换：同步 library 目标坐标系并刷新列表标注，再自增 reloadToken
            // 触发 .onChange(reloadToken) 完整重建地图宿主（route-full 幽灵线 / grid 按新坐标系重生成）
            library.basemap = b
            library.refresh()
            library.reloadToken += 1
            // 矢量模式才跑自动配准；高德模式同源零偏移不需要
            if let id = library.selectedID ?? loadedID { library.autoCalibrateIfNeeded(id: id) }
        }
        .onOpenURL { url in
            // 其他 App「打开方式 / 分享到」或文件 URL 唤起：直接读入轨迹库并切换到它
            if let err = library.importFile(url) {
                trackError = err
            } else if let id = library.selectedID {
                library.selectedID = id
                loadTrack(id)
            }
        }
        .onDisappear { core.detach() }
    }

    // MARK: - 轨迹装载

    private func loadTrack(_ id: String?) {
        guard let id, id != loadedID else { return }
        guard let item = library.items.first(where: { $0.id == id }) else { return }
        guard let t = library.track(for: item) else {
            trackError = "\(id) 解析失败：不是有效的 GPX 轨迹"
            return
        }
        trackError = nil
        loadedID = id
        track = t
        UserDefaults.standard.set(id, forKey: "lab.trackID")
        // 导入 / 首次显示后自动识别坐标系并自动配准到路网（不需要手动点按钮）
        library.autoCalibrateIfNeeded(id: id)
    }

    // MARK: - 实验室层（顶部完整让给 HUD，控件全部收到 HUD 仪表盘上方一条）

    /// 底部单条控制栏：设置 / 播放 / 进度+状态 / 停止 / 预览。
    /// 贴安全区底部，HUD 仪表盘通过 bottomBarReserve 自动抬到它上面，两层不重叠。
    private func labOverlay(s: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            bottomBar
                .padding(.horizontal, 12)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 6) {
            Button {
                showSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.glass)

            Button {
                showTracks = true
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.glass)

            Button {
                core.toggle()
            } label: {
                Image(systemName: core.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.glass)

            VStack(alignment: .leading, spacing: 4) {
                Slider(value: Binding(
                    get: { core.timeProgress },
                    set: { core.seek($0) }
                ), in: 0...1)
                .tint(.primary)

                HStack(spacing: 4) {
                    Text("\(Int((core.timeProgress * 100).rounded()))%")
                    Text("·")
                    Text("\(Int(core.dur))s")
                    Text("·")
                    Text(String(format: "%.2gx", core.mult))
                    if core.speedKmh >= 0 {
                        Text("·")
                        Text("\(core.speedKmh) km/h")
                    }
                }
                .font(.system(.caption2, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            }

            Button {
                core.stop()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.glass)

            Button {
                core.cleanPreview = true
            } label: {
                Image(systemName: "eye.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.glass)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    // MARK: - 纯净预览层（只看成片 HUD，控件同样让开顶部与底部仪表盘）

    private func cleanOverlay(s: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button {
                    core.toggle()
                } label: {
                    Image(systemName: core.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 42, height: 42)
                }
                .buttonStyle(.glass)

                Button {
                    core.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.glass)

                Button {
                    core.cleanPreview = false
                } label: {
                    Image(systemName: "eye")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.glass)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
        }
    }
}

// MARK: - 设置面板（驱动 / 速度时长视角 / 主题 / 画面组件 / 文案 / 诊断）

struct LabSettingsSheet: View {
    @ObservedObject var core: ReplayCore
    @Environment(\.dismiss) private var dismiss

    private let themeGroups: [(String, [String])] = [
        ("夜景霓虹", ["cyan", "neon", "hologram", "blueprint", "xhs"]),
        ("日间清新", ["day", "mini"]),
        ("纸感手绘", ["vintage", "ink", "toon"]),
        ("真实地形", ["terrain", "terrainNight"]),
    ]
    private let themeNames: [String: String] = [
        "cyan":"暗夜青", "neon":"赛博霓虹", "hologram":"全息线框", "blueprint":"工程蓝图", "xhs":"暗夜朱砂",
        "day":"清新日间", "mini":"微缩模型", "vintage":"复古纸图", "ink":"钢笔线稿", "toon":"绘本卡通",
        "terrain":"山野地形", "terrainNight":"夜色山城",
    ]
    private let zoomNames = ["近景", "标准", "远景"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("驱动模式") {
                        Picker("驱动模式", selection: $core.driveMode) {
                            ForEach(ReplayCore.DriveMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: core.driveMode) { _, m in core.setMode(m) }

                        Text(core.driveMode == .trapezoid
                             ? "位移=速度解析积分，车动与速度卡严格一致"
                             : "里程匀速：车匀速前进，速度卡读 GPX 真实值")
                            .font(.caption2).foregroundStyle(.secondary)
                    }

                    section("速度 · 时长 · 视角 · 动感") {
                        HStack(spacing: 6) {
                            Text("倍速").font(.caption).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                            ForEach([0.25, 0.5, 1.0, 2.0, 4.0], id: \.self) { m in
                                chip(String(format: "%.2gx", m), active: abs(core.mult - m) < 0.001) {
                                    core.setMult(m)
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            Text("时长").font(.caption).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                            Slider(value: Binding(get: { core.dur }, set: { core.setDur($0) }), in: 6...14, step: 0.5)
                            Text(String(format: "%.1fs", core.dur))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 38, alignment: .trailing)
                        }
                        HStack(spacing: 6) {
                            Text("视角").font(.caption).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                            ForEach(zoomNames, id: \.self) { name in
                                chip(name, active: zoomIndex == (zoomNames.firstIndex(of: name) ?? 1)) {
                                    core.setZoom(zoomNames.firstIndex(of: name) ?? 1)
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            Text("动感").font(.caption).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
                            Slider(value: Binding(get: { core.dynamics }, set: { core.setDynamics($0) }), in: 0...100, step: 1)
                            Text("\(Int(core.dynamics))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 26, alignment: .trailing)
                        }
                    }

                    section("画幅 · 遮挡区") {
                        HStack(spacing: 6) {
                            ForEach(HUDAspect.allCases) { a in
                                chip(a.title, active: core.aspect == a) { core.setAspect(a) }
                            }
                        }
                        Toggle("显示小红书遮挡区预览（9:16）", isOn: $core.showSafeZones)
                            .font(.subheadline)
                        Text("9:16 竖屏 / 3:4 竖图 / 16:9 横屏各有独立 HUD 坐标、镜头取景框与相机 padding；横屏自动启用左侧压暗，遮挡区预览仅实验室可见。")
                            .font(.caption2).foregroundStyle(.secondary)
                    }

                    section("底图源（偏移 / 流畅度）") {
                        ForEach(MapBasemap.allCases) { b in
                            Button {
                                core.setBasemap(b)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: core.basemap == b
                                          ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(core.basemap == b ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(b.title)
                                            .font(.subheadline.weight(core.basemap == b ? .semibold : .regular))
                                        Text(b.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        Text("默认「高德精准」：国内轨迹与高德底图同在 GCJ-02，零偏移、零配准、极流畅；要看 12 套艺术主题 + 3D 楼群 + 地形可切「矢量艺术」，国内 OSM 道路可能有偏移，会自动配准。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    section("主题") {
                        ForEach(themeGroups, id: \.0) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(group.0).font(.caption2).foregroundStyle(.secondary)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6)], spacing: 6) {
                                    ForEach(group.1, id: \.self) { tid in
                                        chip(themeNames[tid] ?? tid, active: core.themeID == tid) {
                                            core.setTheme(tid)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    section("画面组件") {
                        VStack(spacing: 2) {
                            ForEach(HUDShow.allKeys, id: \.0) { item in
                                Toggle(item.1, isOn: Binding(
                                    get: { core.hudShow.value(item.0) },
                                    set: { _ in core.setHUDShow(item.0) }
                                ))
                                .font(.subheadline)
                            }
                        }
                    }

                    section("文案") {
                        VStack(spacing: 8) {
                            field("标题前半", \.title1)
                            field("标题后半", \.title2)
                            field("GPS 徽标", \.gpsBadge)
                            field("GPS 信息", \.gpsInfo)
                            field("结尾摘要", \.via)
                        }
                    }

                    section("诊断") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(core.info)
                                .font(.caption2.monospaced()).foregroundStyle(.secondary)
                            Text(core.mapDiag)
                                .font(.caption2.monospaced()).foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Button("跳到 3D 穿行帧") { core.seek(0.40) }
                                    .font(.caption)
                                Button("回到开头") { core.seek(0) }
                                    .font(.caption)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .navigationTitle("回溯动画")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var zoomIndex: Int {
        min(max(core.zoomLevel, 0), zoomNames.count - 1)
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func chip(_ text: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.caption.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(
                    active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(active ? Color.accentColor : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func field(_ label: String, _ key: WritableKeyPath<HUDTexts, String>) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .leading)
            TextField(label, text: Binding(
                get: { core.hudTexts[keyPath: key] },
                set: {
                    core.hudTexts[keyPath: key] = $0
                    core.seek(core.timeProgress)
                }
            ))
            .textFieldStyle(.roundedBorder)
            .font(.subheadline)
        }
    }
}

// MARK: - App 入口

@main
struct ReplayLabApp: App {
    var body: some Scene {
        WindowGroup { LabScreen() }
    }
}
