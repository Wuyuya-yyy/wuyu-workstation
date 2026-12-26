import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var themeStore: WorkstationThemeStore
    @ObservedObject var stageManager: WindowStageManager
    @Binding var stageBarEdge: StageBarEdge
    @Binding var compactDock: Bool
    @Binding var autoHideDock: Bool
    var onDockGeometryChanged: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.workstationPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    @AppStorage("workstation.codexReasoningEffort") private var codexEffort = "medium"
    @AppStorage("workstation.hud.letters") private var animateLetters = true
    @AppStorage(AvatarStyle.key) private var avatarStyle: AvatarStyle = .chibi
    @AppStorage("workstation.codexProxyURL") private var codexProxyURL = ""
    @AppStorage(StageBarMetrics.verticalWidthKey) private var dockVerticalWidth: Double = 88
    @AppStorage(StageBarMetrics.verticalLengthPercentKey) private var dockVerticalLengthPercent: Double = 76
    @AppStorage(StageBarMetrics.horizontalHeightKey) private var dockHorizontalHeight: Double = 46
    @AppStorage(StageBarMetrics.horizontalLengthPercentKey) private var dockHorizontalLengthPercent: Double = 98
    @State private var appPaths: [Client: String] = [:]
    @State private var mcpStatus: MCPHealthStatus = .inspect()
    @State private var bgHexInput = ""
    @State private var fgHexInput = ""
    @State private var accentHexInput = ""

    private var fontSlider: Binding<Double> {
        Binding(
            get: { Double(themeStore.fontPercent) },
            set: { themeStore.fontPercent = Int($0.rounded()) }
        )
    }

    private var currentRGB: (bg: RGBColor, fg: RGBColor, accent: RGBColor, isDark: Bool) {
        themeStore.effectiveRGB(for: scheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            divider

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    appearanceSection
                    BoardSettings()
                    themeSection
                    accessibilitySection
                    clientBindingsSection
                    mcpAndUpdateSection
                }
                .padding(22)
            }

            divider
            HStack {
                Text("配色与设置即时生效并保存在本机")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.quiet)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(WorkstationButtonStyle(.primary))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 13)
        }
        .frame(width: 620, height: min(680, max(440, (NSScreen.main?.visibleFrame.height ?? 800) - 108)))
        .foregroundStyle(palette.ink)
        .background(palette.canvas)
        .tint(palette.accent)
        .environment(\.workstationTextScale, 1)
        .onAppear {
            loadCurrentPaths()
            syncHexInputs()
            syncDockSliders()
            stageManager.refreshStatus()
            mcpStatus = .inspect()
        }
        .onChange(of: themeStore.preset) { syncHexInputs() }
        .onChange(of: themeStore.appearance) { syncHexInputs() }
        .onChange(of: themeStore.customBackgroundHex) { syncHexInputs() }
        .onChange(of: themeStore.customForegroundHex) { syncHexInputs() }
        .onChange(of: themeStore.customAccentHex) { syncHexInputs() }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: "paintpalette.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 34, height: 34)
                .background(palette.accentWash, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text("工作站设置")
                    .font(.system(size: 17, weight: .semibold))
                Text("多套配色主题、自定义色值、窗口分屏权限与客户端绑定")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.muted)
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private var divider: some View {
        Rectangle().fill(palette.line).frame(height: 1)
    }

    // MARK: - Appearance Card (Antigravity-style grouped rows)

    var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Appearance · 外观与排版")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.muted)

            VStack(spacing: 0) {
                settingRow("外观模式") {
                    Picker("外观模式", selection: $themeStore.appearance) {
                        ForEach(WorkstationAppearance.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }

                divider.padding(.horizontal, 14)

                settingRow("对比度") {
                    Picker("对比度", selection: $themeStore.contrast) {
                        ForEach(WorkstationContrast.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }

                divider.padding(.horizontal, 14)

                settingRow("客户端头像") {
                    Picker("客户端头像", selection: $avatarStyle) {
                        ForEach(AvatarStyle.allCases) { item in Text(item.title).tag(item) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 280)
                }
                HStack(spacing: 10) {
                    StationBadge(size: 30)
                    ForEach(Client.groups) { client in AgentAvatar(client: client, diameter: 30) }
                }.padding(.horizontal, 14).padding(.bottom, 10)
                divider.padding(.horizontal, 14)
                settingRow("悬浮栏样式") {
                    Picker("悬浮栏样式", selection: $compactDock) {
                        Text("头像胶囊").tag(true)
                        Text("完整工具栏").tag(false)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 225)
                }
                divider.padding(.horizontal, 14)

                settingRow("鼠标到边缘时显示悬浮栏") {
                    Toggle("靠边唤出，移开自动收起", isOn: $autoHideDock).labelsHidden().toggleStyle(.switch)
                }
                Text(autoHideDock ? "客户端使用整个可用屏幕。指针移到停靠边缘时，悬浮栏会覆盖在窗口上方。" : "悬浮栏常驻，客户端为其保留位置。")
                    .font(.system(size: 11)).foregroundStyle(palette.muted).padding(.horizontal, 14).padding(.bottom, 12)
                divider.padding(.horizontal, 14)
                settingRow("悬浮切换栏停靠位置") {
                    Picker("停靠位置", selection: $stageBarEdge) {
                        ForEach(StageBarEdge.allCases) { edge in
                            Text(edge.label).tag(edge)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }

                divider.padding(.horizontal, 14)

                if compactDock {
                    CapsuleControls(edge: stageBarEdge, onChange: onDockGeometryChanged)
                    divider.padding(.horizontal, 14)
                    settingRow("收到消息时显示纸飞机") {
                        Toggle("收到消息时显示纸飞机", isOn: $animateLetters).labelsHidden().toggleStyle(.switch)
                    }
                    Text("拖动长边调粗细，拖动两端调长度。四角可一起调整，双击边缘恢复默认尺寸。")
                        .font(.system(size: 11)).foregroundStyle(palette.muted).padding(14)
                } else if stageBarEdge.isVertical {
                    settingRow("左右悬浮栏宽度（\(Int(dockVerticalWidth.rounded()))px）") {
                        HStack(spacing: 8) {
                            Slider(value: $dockVerticalWidth, in: 56...180, step: 2)
                                .frame(width: 175)
                                .onChange(of: dockVerticalWidth) { onDockGeometryChanged?() }
                            Button("重置") {
                                stageManager.resetBarDimensions()
                                syncDockSliders()
                                onDockGeometryChanged?()
                            }
                            .buttonStyle(WorkstationButtonStyle(.quiet, compact: true))
                        }
                    }

                    divider.padding(.horizontal, 14)

                    settingRow("左右悬浮栏长度（\(Int(dockVerticalLengthPercent.rounded()))% 屏高）") {
                        Slider(value: $dockVerticalLengthPercent, in: 45...100, step: 1)
                            .frame(width: 225)
                            .onChange(of: dockVerticalLengthPercent) { onDockGeometryChanged?() }
                    }
                } else {
                    settingRow("顶底悬浮栏长度（\(Int(dockHorizontalLengthPercent.rounded()))% 屏宽）") {
                        HStack(spacing: 8) {
                            Slider(value: $dockHorizontalLengthPercent, in: 55...100, step: 1)
                                .frame(width: 175)
                                .onChange(of: dockHorizontalLengthPercent) { onDockGeometryChanged?() }
                            Button("重置") {
                                stageManager.resetBarDimensions()
                                syncDockSliders()
                                onDockGeometryChanged?()
                            }
                            .buttonStyle(WorkstationButtonStyle(.quiet, compact: true))
                        }
                    }

                    divider.padding(.horizontal, 14)

                    settingRow("顶底悬浮栏高度（\(Int(dockHorizontalHeight.rounded()))px）") {
                        Slider(value: $dockHorizontalHeight, in: 40...64, step: 1)
                            .frame(width: 225)
                            .onChange(of: dockHorizontalHeight) { onDockGeometryChanged?() }
                    }
                }

                divider.padding(.horizontal, 14)

                settingRow("界面字号（\(themeStore.fontPercent)%）") {
                    HStack(spacing: 8) {
                        Text("A").font(.system(size: 10.5)).foregroundStyle(palette.quiet)
                        Slider(
                            value: fontSlider,
                            in: Double(WorkstationTextSize.range.lowerBound)...Double(WorkstationTextSize.range.upperBound),
                            step: Double(WorkstationTextSize.step)
                        )
                        .frame(width: 165)
                        Text("A").font(.system(size: 15)).foregroundStyle(palette.quiet)
                    }
                }
            }
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(palette.line) }
        }
    }

    // MARK: - Multi-Theme Studio Card (Matches Antigravity's Theme Picker!)

    private var themeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Theme · 主题配色")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.muted)
                Spacer()
                if themeStore.hasCustomOverrides {
                    Button("恢复预设默认") {
                        themeStore.clearCustomOverrides()
                    }
                    .buttonStyle(WorkstationButtonStyle(.quiet, compact: true))
                }
            }

            VStack(spacing: 0) {
                settingRow("Preset · 配色预设") {
                    Picker("配色预设", selection: Binding(
                        get: { themeStore.preset },
                        set: { themeStore.selectPreset($0) }
                    )) {
                        ForEach(WorkstationThemePreset.allCases) { preset in
                            Text(preset.label).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 195)
                }

                divider.padding(.horizontal, 14)

                // 3-column wide swatch grid so long preset names (Gruvbox Material / Tokyo Night / One Dark Pro) never truncate
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                    spacing: 8
                ) {
                    ForEach(WorkstationThemePreset.allCases) { preset in
                        presetSwatchTile(preset)
                    }
                }
                .padding(14)

                divider.padding(.horizontal, 14)

                colorOverrideRow(
                    title: "Background",
                    rgb: currentRGB.bg,
                    hexText: $bgHexInput,
                    onApplyHex: { themeStore.customBackgroundHex = $0 }
                )

                divider.padding(.horizontal, 14)

                colorOverrideRow(
                    title: "Foreground",
                    rgb: currentRGB.fg,
                    hexText: $fgHexInput,
                    onApplyHex: { themeStore.customForegroundHex = $0 }
                )

                divider.padding(.horizontal, 14)

                colorOverrideRow(
                    title: "Accent",
                    rgb: currentRGB.accent,
                    hexText: $accentHexInput,
                    onApplyHex: { themeStore.customAccentHex = $0 }
                )
            }
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(palette.line) }
        }
    }

    private func presetSwatchTile(_ preset: WorkstationThemePreset) -> some View {
        let triplet = preset.triplet(dark: currentRGB.isDark)
        let active = themeStore.preset == preset && !themeStore.hasCustomOverrides
        return Button {
            themeStore.selectPreset(preset)
        } label: {
            HStack(spacing: 7) {
                HStack(spacing: 3) {
                    Circle().fill(RGBColor(hex: triplet.background).color).frame(width: 10, height: 10)
                        .overlay { Circle().strokeBorder(palette.line, lineWidth: 0.8) }
                    Circle().fill(RGBColor(hex: triplet.foreground).color).frame(width: 10, height: 10)
                    Circle().fill(RGBColor(hex: triplet.accent).color).frame(width: 10, height: 10)
                }
                .fixedSize()
                Text(preset.label)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? palette.accent : palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(active ? palette.accentWash : palette.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(active ? palette.accent : palette.line, lineWidth: active ? 1.3 : 1)
            }
        }
        .buttonStyle(.plain)
    }

    private func colorOverrideRow(
        title: String,
        rgb: RGBColor,
        hexText: Binding<String>,
        onApplyHex: @escaping (String) -> Void
    ) -> some View {
        settingRow(title) {
            HStack(spacing: 10) {
                // Crisp 18x18 rounded-square swatch backed by a full hit-target native ColorPicker
                RoundedRectangle(cornerRadius: 5)
                    .fill(rgb.color)
                    .frame(width: 18, height: 18)
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(palette.ink.opacity(0.22), lineWidth: 1)
                    }
                    .overlay {
                        ColorPicker("", selection: Binding(
                            get: { rgb.color },
                            set: { newColor in
                                let ns = NSColor(newColor)
                                let hex = RGBColor(nsColor: ns).hexString
                                hexText.wrappedValue = hex
                                onApplyHex(hex)
                            }
                        ), supportsOpacity: false)
                        .labelsHidden()
                        .opacity(0.02)
                        .frame(width: 24, height: 24)
                        .clipped()
                    }
                    .help("点击打开系统取色器")

                TextField("#RRGGBB", text: hexText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.ink)
                    .frame(width: 72, alignment: .leading)
                    .onSubmit {
                        if let parsed = RGBColor(hexString: hexText.wrappedValue) {
                            hexText.wrappedValue = parsed.hexString
                            onApplyHex(parsed.hexString)
                        } else {
                            hexText.wrappedValue = rgb.hexString
                        }
                    }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(palette.field, in: Capsule())
            .overlay { Capsule().strokeBorder(palette.line) }
        }
    }

    private func settingRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.ink)
            Spacer()
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Accessibility & Stage

    private var accessibilitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("窗口编排与一键分屏权限")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.muted)
                Spacer()
                Label(
                    stageManager.isAccessibilityTrusted ? "已授权" : "未授权",
                    systemImage: stageManager.isAccessibilityTrusted ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(stageManager.isAccessibilityTrusted ? palette.success : palette.warning)
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("在「系统设置 → 隐私与安全性 → 设备控制和数据访问（辅助功能）」中授权本应用。如列表中已有旧的「无语工作站」，先点「−」删除，再把 Finder 中的 ~/Applications/无语工作站.app 拖入列表。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
                HStack(spacing: 8) {
                    Button("打开系统设置") { stageManager.requestAccessibilityPermission() }
                        .buttonStyle(WorkstationButtonStyle(.primary, compact: true))
                    Button("Finder 定位应用") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                    .buttonStyle(WorkstationButtonStyle(.secondary, compact: true))
                    Button("重新检测") { stageManager.refreshStatus() }
                        .buttonStyle(WorkstationButtonStyle(.quiet, compact: true))
                }
            }
            .padding(13)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(palette.line) }
        }
    }

    // MARK: - Client Bindings

    private var clientBindingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("桌面客户端路径绑定")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.muted)

            VStack(spacing: 6) {
                ForEach(Client.allCases) { client in
                    let candidates = client.candidateAppURLs()
                    let currentPath = appPaths[client] ?? client.resolvedAppURL()?.path ?? "未找到"
                    HStack(spacing: 10) {
                        ClientGlyph(client: client, size: 15)
                            .foregroundStyle(palette.clientColor(client))
                            .frame(width: 26, height: 26)
                            .background(palette.clientWash(client), in: RoundedRectangle(cornerRadius: 6))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(client.label).font(.system(size: 12.5, weight: .semibold))
                            Text(currentPath).font(.system(size: 10.5)).foregroundStyle(palette.muted).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()

                        if candidates.count > 1 {
                            Menu("切换") {
                                ForEach(candidates, id: \.path) { url in
                                    Button(url.lastPathComponent) { saveCustomPath(url.path, for: client) }
                                }
                                Divider()
                                Button("浏览其他 .app…") { pickApp(for: client) }
                            }
                            .menuStyle(.borderlessButton)
                            .frame(width: 56)
                        } else {
                            Button("选择…") { pickApp(for: client) }
                                .buttonStyle(WorkstationButtonStyle(.quiet, compact: true))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(palette.line) }
                }
            }
        }
    }

    // MARK: - MCP & Update Info

    var mcpAndUpdateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("MCP 集成与本地更新目录")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.muted)
                Spacer()
                Button("打开源码目录") {
                    let src = Bundle.main.object(forInfoDictionaryKey: "WuyuSourceDir") as? String
                        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity/scratch/wuyu-workstation").path
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: src)
                }
                .buttonStyle(WorkstationButtonStyle(.quiet, compact: true))
                Button("刷新检测") { mcpStatus = .inspect() }
                    .buttonStyle(WorkstationButtonStyle(.quiet, compact: true))
            }
            VStack(alignment: .leading, spacing: 7) {
                statusRow("Antigravity 挂载无语黑板 MCP（wuyu-workstation）", ok: mcpStatus.antigravityHasWuyu)
                statusRow("Antigravity 直连官方 Codex MCP（codex mcp-server）", ok: mcpStatus.antigravityHasCodex)
                statusRow("Codex 挂载无语黑板 MCP（wuyu-workstation）", ok: mcpStatus.codexHasWuyu)
                divider.padding(.vertical, 2)
                HStack(spacing: 10) {
                    Text("直跑 Codex 推理强度")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    WorkstationSegments(selection: $codexEffort, levels: ["low", "medium", "high", "xhigh"], title: "直跑 Codex 推理强度")
                        .frame(width: 294)
                }
                HStack(spacing: 10) {
                    Text("Codex 代理（留空自动读系统代理）")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    TextField("例如 http://127.0.0.1:7890", text: $codexProxyURL)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .frame(width: 294)
                        .background(palette.field, in: RoundedRectangle(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(palette.line) }
                }
                divider.padding(.vertical, 2)
                HStack(spacing: 6) {
                    Image(systemName: "app.badge.checkmark").font(.system(size: 11)).foregroundStyle(palette.quiet)
                    Text("当前应用：\(Bundle.main.bundleURL.path)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.quiet)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(12)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(palette.line) }
        }
    }

    private func statusRow(_ title: String, ok: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(ok ? palette.success : palette.quiet)
                .font(.system(size: 12))
            Text(title).font(.system(size: 11.5)).foregroundStyle(ok ? palette.ink : palette.muted)
            Spacer()
            Text(ok ? "已就绪" : "未配置")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ok ? palette.success : palette.quiet)
        }
    }

    private func syncDockSliders() {
        let m = StageBarMetrics.forScreen(NSScreen.main)
        dockVerticalWidth = Double(m.verticalWidth)
        dockVerticalLengthPercent = Double(StageBarMetrics.savedVerticalLengthPercent())
        dockHorizontalHeight = Double(m.horizontalHeight)
        dockHorizontalLengthPercent = Double(StageBarMetrics.savedHorizontalLengthPercent())
    }

    private func syncHexInputs() {
        let rgb = currentRGB
        bgHexInput = rgb.bg.hexString
        fgHexInput = rgb.fg.hexString
        accentHexInput = rgb.accent.hexString
    }

    private func loadCurrentPaths() {
        var map: [Client: String] = [:]
        for c in Client.allCases { map[c] = c.resolvedAppURL()?.path ?? "未检测到" }
        appPaths = map
    }

    private func saveCustomPath(_ path: String, for client: Client) {
        UserDefaults.standard.set(path, forKey: client.customAppPathKey)
        appPaths[client] = path
        stageManager.refreshStatus()
    }

    private func pickApp(for client: Client) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "绑定 \(client.label)"
        if panel.runModal() == .OK, let url = panel.url { saveCustomPath(url.path, for: client) }
    }
}

struct MCPHealthStatus {
    let antigravityHasWuyu: Bool
    let antigravityHasCodex: Bool
    let codexHasWuyu: Bool

    static func inspect() -> MCPHealthStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let agyConfigURL = home.appendingPathComponent(".gemini/config/mcp_config.json")
        var agyWuyu = false
        var agyCodex = false
        if let data = try? Data(contentsOf: agyConfigURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let servers = json["mcpServers"] as? [String: Any] {
            agyWuyu = servers["wuyu-workstation"] != nil
            agyCodex = servers["codex"] != nil
        }

        let codexConfigURL = home.appendingPathComponent(".codex/config.toml")
        var codexWuyu = false
        if let text = try? String(contentsOf: codexConfigURL, encoding: .utf8) {
            codexWuyu = text.contains("mcp_servers.wuyu-workstation")
                || text.contains("mcp_servers.\"wuyu-workstation\"")
                || text.contains("[mcp_servers.wuyu_workstation]")
        }
        return MCPHealthStatus(antigravityHasWuyu: agyWuyu, antigravityHasCodex: agyCodex, codexHasWuyu: codexWuyu)
    }
}

/// Each segment gets exactly a quarter of the proposed content width. The native
/// segmented picker's intrinsic width can exceed its SwiftUI frame on macOS.
struct WorkstationSegments: View {
    @Binding var selection: String
    @Environment(\.workstationPalette) private var palette
    let levels: [String]
    let title: String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(levels, id: \.self) { level in
                let selected = level == selection
                Button { selection = level } label: {
                    Text(level)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(selected ? palette.accentText : palette.ink)
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .frame(height: 24)
                        .background(selected ? palette.accent : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(level)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(palette.hover, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.line, lineWidth: 0.7).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

struct CapsuleControls: View {
    let edge: StageBarEdge
    let onChange: (() -> Void)?
    @Environment(\.workstationPalette) private var palette
    @AppStorage(CapsuleGeometry.widthKey) private var verticalWidth = 0.0
    @AppStorage(CapsuleGeometry.heightKey) private var horizontalHeight = 0.0
    @AppStorage(CapsuleGeometry.horizontalLengthKey) private var horizontalLength = 0.0
    @AppStorage(CapsuleGeometry.verticalLengthKey) private var verticalLength = 0.0

    private var vertical: Bool { edge.isVertical }
    private var screenFrame: CGRect {
        NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
    private var width: Double {
        let raw = vertical ? verticalWidth : horizontalHeight
        let metrics = StageBarMetrics.forScreen(NSScreen.main)
        let initial = vertical ? min(86, metrics.verticalWidth) : max(42, metrics.horizontalHeight)
        return CapsuleGeometry.clamp(raw > 0 ? raw : initial, CapsuleGeometry.breadthRange(vertical))
    }
    private var length: Double {
        let raw = vertical ? verticalLength : horizontalLength
        return CapsuleGeometry.clamp(raw > 0 ? raw : width * 5, CapsuleGeometry.extentRange(vertical, visible: screenFrame))
    }
    private var breadthBinding: Binding<Double> {
        Binding(get: { width }, set: { value in
            let prior = length
            if vertical { verticalLength = prior; verticalWidth = value.rounded() }
            else { horizontalLength = prior; horizontalHeight = value.rounded() }
            onChange?()
        })
    }
    private var lengthBinding: Binding<Double> {
        Binding(get: { length }, set: { value in
            if vertical { verticalLength = value.rounded() } else { horizontalLength = value.rounded() }
            onChange?()
        })
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("头像胶囊").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("重置尺寸和位置") {
                    CapsuleGeometry.reset(vertical: vertical)
                    onChange?()
                }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(palette.accent)
            }
            slider(vertical ? "宽度" : "高度", value: breadthBinding, range: CapsuleGeometry.breadthRange(vertical))
            slider("长度", value: lengthBinding, range: CapsuleGeometry.extentRange(vertical, visible: screenFrame))
        }.padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<CGFloat>) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 11.5, weight: .medium))
            Spacer()
            Text("\(Int(value.wrappedValue.rounded())) pt").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(palette.muted)
            Slider(value: value, in: Double(range.lowerBound)...Double(range.upperBound))
                .frame(width: 220).accessibilityLabel("头像胶囊\(title)")
        }
    }
}

struct BoardSettings: View {
    @Environment(\.workstationPalette) private var palette
    @AppStorage(GoogleRoute.key) private var route = GoogleRoute.antigravity
    @AppStorage(GoogleRoute.autoKey) private var automatic = false
    @State private var checking = false
    @State private var connectionNote: String?
    @State private var checkFailed = false
    @AppStorage(BoardPreferences.hover) private var boardTrigger = BoardPreferences.Trigger.dwell.rawValue
    @AppStorage(BoardPreferences.alerts) private var boardAlerts = true
    @AppStorage(BoardPreferences.titles) private var showNoticeTitles = false
    @AppStorage(BoardPreferences.sound) private var boardSound = true

    private var divider: some View { Rectangle().fill(palette.line).frame(height: 1) }

    private func checkDesktop() {
        guard !checking else { return }
        checking = true
        connectionNote = nil
        Task { @MainActor in
            defer { checking = false }
            do {
                try await NativeGeminiDesktop.shared.checkComposer()
                connectionNote = "Gemini 已隐藏，空白对话可用。已清除检测文字，没有发送。"
                checkFailed = false
            } catch {
                checkFailed = true
                connectionNote = error.localizedDescription
            }
        }
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(palette.ink)
            Spacer()
            control()
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("接力看板与提醒").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.muted)
            VStack(spacing: 0) {
                row("Gemini 运行端") {
                    WorkstationSegments(selection: Binding(get: { route.label }, set: { title in
                        if let target = GoogleRoute.allCases.first(where: { $0.label == title }) { route = target }
                    }), levels: GoogleRoute.allCases.map(\.label), title: "Gemini 运行端").frame(width: 295)
                }
                if route == .desktop {
                    row("新任务默认后台交接 Gemini") {
                        Button(checking ? "检测中…" : "检测后台") { checkDesktop() }
                            .buttonStyle(WorkstationButtonStyle(.secondary, compact: true))
                            .disabled(checking).help("只检查已经隐藏的空白对话，不启动应用，不打开窗口。")
                        Toggle("后台交接 Gemini", isOn: $automatic).labelsHidden().toggleStyle(.switch)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(automatic ? "在 Gemini 主窗口留一个空白对话，按 ⌘H 隐藏。收发只在后台进行，进度显示在悬浮栏。未就绪时等待，不会弹出窗口。"
                                       : "使用独立 Gemini，在交接卡里核对任务和回复。")
                        if let connectionNote {
                            Text(connectionNote).foregroundStyle(checkFailed ? palette.warning : palette.returnLine)
                        }
                        if !AXIsProcessTrusted() {
                            Button("前往系统设置允许「无语工作站」使用辅助功能") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }.buttonStyle(.plain).foregroundStyle(palette.replyHighlight)
                        }
                    }
                    .font(.system(size: 11.5)).foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 11)
                } else {
                    Text("使用反重力的 ACP 运行端，可选两个 Gemini 实例和 Claude。切换不改写既有任务。")
                        .font(.system(size: 11)).foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 11)
                }
                divider.padding(.horizontal, 14)
                row("在头像上打开看板") {
                    WorkstationSegments(selection: $boardTrigger, levels: BoardPreferences.Trigger.allCases.map(\.rawValue),
                                        title: "看板打开方式").frame(width: 295)
                }
                Text("悬停无语头像看全员，悬停成员看相关任务。也可以从菜单栏打开，或在工作站按 ⌥⌘B。")
                    .font(.system(size: 11)).foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 11)
                divider.padding(.horizontal, 14)
                row("收到回信、完成或遇阻时显示边缘提醒") {
                    Toggle("边缘提醒", isOn: $boardAlerts).labelsHidden().toggleStyle(.switch)
                }
                divider.padding(.horizontal, 14)
                row("在提醒里显示会话标题") {
                    Toggle("提醒里显示标题", isOn: $showNoticeTitles).labelsHidden().toggleStyle(.switch)
                }.disabled(!boardAlerts)
                divider.padding(.horizontal, 14)
                row("来信与完成提示音") {
                    Toggle("提示音", isOn: $boardSound).labelsHidden().toggleStyle(.switch)
                }
                Text("提醒不显示正文。近 24 小时统计仅来自工作站的未归档回信，不读取其他应用的聊天记录。")
                    .font(.system(size: 11)).foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 12)
            }
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(palette.line) }
        }
    }
}
