import AppKit
import SwiftUI

enum InspectorTab: String, CaseIterable, Identifiable {
    case timeline = "时间线", tasks = "任务", changes = "改动", files = "文件"
    var id: String { rawValue }
}

@MainActor
final class SessionNavigation: ObservableObject {
    enum Source { case timeline, conversation, original, panel }
    struct Jump: Equatable {
        let serial = UUID()
        let id: UUID
        let source: Source
    }
    @Published var tab: InspectorTab = .timeline
    @Published var showInspector = true
    @Published var showSidebar = true
    @Published var panelVisible = false
    @Published private(set) var jump: Jump?
    @Published private(set) var highlighted: UUID?
    private var clearHighlight: Task<Void, Never>?

    func locate(_ id: UUID, from source: Source) {
        clearHighlight?.cancel()
        if source == .conversation {
            if !panelVisible { showInspector = true }
            tab = .timeline
        }
        jump = Jump(id: id, source: source)
        highlighted = id
        clearHighlight = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(1750)) } catch { return }
            self?.highlighted = nil
        }
    }

    func clearJump() {
        clearHighlight?.cancel()
        jump = nil
        highlighted = nil
    }
}

struct SessionSizes: Equatable {
    let sidebar: CGFloat
    let detail: CGFloat
    let inspector: CGFloat
    let overlaySidebar: Bool
    let compact: Bool

    init(width: CGFloat, scale: CGFloat, showSidebar: Bool, showInspector: Bool, preferredSidebar: Double, preferredInspector: Double) {
        let extra = max(0, scale - 1)
        let minimumConversation = 336 + 144 * extra
        let minimumInspector = 316 + 144 * extra
        let minimumSidebar = 202 + 115 * extra
        let space = width - minimumConversation - (showInspector ? minimumInspector : 0)
        let ideal = min(300 + extra * 130, max(226 + extra * 148, width * 0.193 + extra * 132))
        let side = preferredSidebar > 0 ? preferredSidebar : ideal
        compact = space < minimumSidebar
        overlaySidebar = showSidebar && compact
        let drawer = min(width * 0.64, max(side, 284 + extra * 140))
        sidebar = showSidebar ? floor(overlaySidebar ? drawer : min(max(side, minimumSidebar), min(440, space))) : 0
        let available = width - (overlaySidebar ? 0 : sidebar)
        let desired = preferredInspector > 0 ? preferredInspector : min(564, available * 0.419)
        inspector = showInspector ? floor(min(max(desired, minimumInspector), max(0, available - minimumConversation))) : 0
        detail = max(0, available - inspector)
    }
}

struct ControlGlyph: View {
    let symbol: String
    let help: String
    var active = false
    var size: CGFloat = 14
    var action: () -> Void
    @State private var hovered = false
    @Environment(\.workstationPalette) private var colors

    init(_ symbol: String, _ help: String, active: Bool = false, size: CGFloat = 14, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.active = active
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(active ? colors.accent : (hovered ? colors.ink : colors.muted))
                .frame(width: 26, height: 26)
                .background(hovered ? colors.hover : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(help)
        .help(help)
    }
}

private struct PanelGrip: View {
    @Binding var value: Double
    let actual: CGFloat
    let reverse: Bool
    @State private var start: Double?
    @State private var hover = false
    @Environment(\.workstationPalette) private var colors

    var body: some View {
        Color.clear.frame(width: 8)
            .overlay { Rectangle().fill(hover || start != nil ? colors.accent : colors.line).frame(width: hover || start != nil ? 2 : 0.7) }
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != hover else { return }
                hover = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear { if hover { NSCursor.pop(); hover = false } }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { drag in
                    if start == nil { start = actual }
                    let candidate = (start ?? actual) + (reverse ? -1 : 1) * drag.translation.width
                    value = max(reverse ? 316 : 202, min(reverse ? 800 : 440, candidate))
                }
                .onEnded { _ in start = nil })
            .onTapGesture(count: 2) { value = 0 }
            .help("拖动调整宽度，双击恢复")
    }
}

struct BridgeView: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var stage: WindowStageManager
    @ObservedObject var themeStore: WorkstationThemeStore
    @ObservedObject var codexRunner: CodexRunner
    @ObservedObject var navigation: SessionNavigation
    @Environment(\.colorScheme) private var scheme
    @AppStorage("workstation.sidebarWidth") private var preferredSidebar = 0.0
    @AppStorage("workstation.timeline.width") private var preferredInspector = 0.0
    @State private var deleting: ConversationThread?
    @State private var autoCollapsed = false
    @State private var collapsedProjects = Set<String>()
    @FocusState private var searchFocused: Bool
    private var palette: WorkstationPalette { themeStore.palette(for: scheme) }
    private var scale: CGFloat { WorkstationTextSize.scale(for: themeStore.fontPercent) }

    init(model: WorkstationModel) {
        self.model = model
        self.stage = model.stageManager
        self.themeStore = model.themeStore
        self.codexRunner = model.codexRunner
        self.navigation = model.navigation
    }

    var body: some View {
        let tree = model.tree
        VStack(spacing: 0) {
            titleBar
            Rectangle().fill(palette.line).frame(height: 0.7)
            GeometryReader { geometry in
                let widths = SessionSizes(width: geometry.size.width, scale: scale,
                    showSidebar: navigation.showSidebar, showInspector: navigation.showInspector && model.selectedThread != nil,
                    preferredSidebar: preferredSidebar, preferredInspector: preferredInspector)
                mainArea(tree, widths)
            }
        }
        .frame(minWidth: navigation.panelVisible ? 575 : 820, minHeight: 500)
        .background(palette.canvas)
        .foregroundStyle(palette.ink)
        .tint(palette.accent)
        .overlay(alignment: .bottom) {
            if let feedback = model.feedback {
                HStack(spacing: 8) {
                    Image(systemName: feedback.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(feedback.isError ? palette.danger : palette.success)
                    Text(feedback.message).font(.system(size: 12)).lineLimit(3).textSelection(.enabled)
                    ControlGlyph("xmark", "关闭提示", size: 10) { model.feedback = nil }
                }
                .padding(.leading, 13).padding(.trailing, 4).padding(.vertical, 4)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.line))
                .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
                .frame(maxWidth: 530).padding(.bottom, 78)
                .task(id: feedback.message) {
                    do { try await Task.sleep(for: .seconds(feedback.isError ? 8 : 3)) } catch { return }
                    if model.feedback?.message == feedback.message { model.feedback = nil }
                }
            }
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .compose(let draft):
                ComposeView(draft: draft) { try model.saveCompose($0, draft: draft) }
                    .environment(\.workstationPalette, palette)
                    .environment(\.workstationTextScale, scale)
            case .relay(let existing):
                RelaySetup(existing: existing, draft: existing.map { model.drafts[$0.id] ?? "" } ?? model.launchText, lead: model.launchLead) { draft in
                    try model.startRelay(draft, existing: existing)
                }
                    .environment(\.workstationPalette, palette)
                    .environment(\.workstationTextScale, scale)
            case .gemini(let turn):
                GeminiTransferView(model: model, team: model.team, turn: turn)
                    .environment(\.workstationPalette, palette)
            case .comparison(let target):
                ReviewComparisonView(model: model, target: target)
                    .environment(\.workstationPalette, palette)
                    .environment(\.workstationTextScale, scale)
            case .excerpts(let clips):
                RelaySetup(existing: nil, excerpts: clips) { draft in try model.startExcerpts(draft) }
                    .environment(\.workstationPalette, palette)
                    .environment(\.workstationTextScale, scale)
            case .settings:
                SettingsView(
                    themeStore: themeStore, stageManager: stage,
                    stageBarEdge: $model.stageBarEdge, compactDock: $model.compactDock, autoHideDock: $model.autoHideDock,
                    onDockGeometryChanged: { model.onDockGeometryChanged?() }
                )
                .environment(\.workstationPalette, palette)
            }
        }
        .alert("删除这个会话？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { thread in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { model.deleteThread(thread) }
        } message: { thread in
            Text("将删除「\(thread.subject)」及其中的 \(thread.messages.count) 条消息。独立子会话和原文件会保留。")
        }
        .environment(\.workstationPalette, palette)
        .environment(\.workstationTextScale, scale)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
        .onChange(of: model.searchQuery) { matchSelection() }
        .onChange(of: model.statusScope) { matchSelection() }
        .onChange(of: model.clientFilter) { matchSelection() }
        .background {
            Button("搜索会话") { navigation.showSidebar = true; searchFocused = true }
                .keyboardShortcut("f", modifiers: .command).hidden()
        }
    }

    private func matchSelection() {
        let rows = model.filteredThreads
        if !rows.contains(where: { $0.id == model.selectedThreadID }) {
            model.selectedThreadID = rows.first?.id
            navigation.clearJump()
        }
    }

    private var titleBar: some View {
        ZStack {
            HStack(spacing: 6) {
                ControlGlyph("sidebar.left", "显示或隐藏会话列表") { navigation.showSidebar.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                if model.isReadOnly {
                    Button(model.isTranscript ? "退出只读" : "退出示例") { model.toggleExample() }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.accent)
                } else {
                    if model.excerptIDs.isEmpty {
                        Text("无语工作站").font(.system(size: 12, weight: .semibold))
                    } else {
                        Button { model.reviewExcerpts() } label: {
                            Label("摘录 \(model.excerptIDs.count)", systemImage: "bookmark.fill")
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.returnLine)
                        }
                        .buttonStyle(.plain).help("整理选中的摘录，交给新团队")
                        .contextMenu {
                            Button("整理并交接…") { model.reviewExcerpts() }
                            Button("清空已选摘录") { model.clearExcerpts() }
                        }
                    }
                }
                Spacer()
                ControlGlyph("waveform.path.ecg", "接力看板  ⌥⌘B") { model.onShowBoard?(nil) }
                if let thread = model.selectedThread {
                    statusMenu(thread)
                    if !model.isReadOnly { options(thread) }
                    ControlGlyph("sidebar.right", navigation.panelVisible ? "收回独立时间线" : "显示或隐藏时间线", active: navigation.showInspector || navigation.panelVisible) {
                        if navigation.panelVisible { model.onToggleTimelinePanel?() } else { navigation.showInspector.toggle() }
                    }
                        .keyboardShortcut("i", modifiers: [.command, .option])
                }
            }
            .padding(.leading, 80)
            .padding(.trailing, 10)

            if let thread = model.selectedThread {
                let agent = SessionTimeline.mainClient(of: thread)
                HStack(spacing: 6) {
                    ClientGlyph(client: agent, size: 16).foregroundStyle(palette.signal(agent))
                    Text(thread.subject).workstationFont(13, weight: .semibold).lineLimit(1).truncationMode(.middle)
                    if let path = thread.workspacePath, !navigation.panelVisible {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .workstationFont(11.5).foregroundStyle(palette.quiet)
                            .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                            .help(path)
                    }
                }
                .padding(.horizontal, 212)
                .help(thread.subject)
            }
        }
        .frame(height: 44)
        .background(palette.sidebar)
    }

    private func statusMenu(_ thread: ConversationThread) -> some View {
        let active = codexRunner.runningThreadID == thread.id || thread.status == .inProgress
        let color = BoardPhase.read(thread).color(palette)
        return Menu {
            ForEach(PacketStatus.allCases) { status in
                Button(status.label) { model.setStatus(status, for: thread) }
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(thread.root.relay?.displayPhase ?? (active ? "进行中" : thread.status.label)).font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(color.opacity(0.09), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.18)))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(color)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(color.opacity(0.09), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.17)).allowsHitTesting(false))
        .disabled(model.isReadOnly || codexRunner.runningThreadID == thread.id || thread.root.relay?.isActive == true)
        .help("修改会话状态")
    }

    private func options(_ thread: ConversationThread) -> some View {
        let running = thread.root.relay?.isActive == true
        return Menu {
            if running {
                Button("暂停自动协作") { model.team.stop(thread.id) }
            } else {
                Button("在此会话自动接力…") { model.openRelay(thread) }.disabled(thread.status == .archived)
            }
            Button("新建子会话…") { model.openBranch(thread.latest, in: thread) }
            if !running {
                Button("记录客户端消息…") { model.openExchange(thread) }
                Button("写回执…") { model.openReply(thread) }
                Button("将剪贴板内容存为回执") { model.quickCaptureClipboardReply(for: thread) }
                Divider()
                SessionActions(model: model, thread: thread)
            }
            Divider()
            Toggle("显示 Markdown 原文", isOn: $model.showRawMarkdown)
            Button("复制会话 ID") { if model.copy(thread.id.uuidString) { model.report("已复制会话 ID。") } }
            Button("刷新") { model.refresh(reportSuccess: true) }.keyboardShortcut("r", modifiers: .command)
            Divider()
            Button("删除会话…", role: .destructive) { deleting = thread }
                .disabled(codexRunner.runningThreadID == thread.id || running)
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundStyle(palette.muted).frame(width: 23)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("会话操作").help("会话操作")
    }

    @ViewBuilder
    private func mainArea(_ tree: SessionTree, _ widths: SessionSizes) -> some View {
        HStack(spacing: 0) {
            if widths.sidebar > 0 && !widths.overlaySidebar {
                sidebar(tree, widths).frame(width: widths.sidebar)
            }
            if let thread = model.selectedThread, let timeline = model.timeline {
                ConversationPane(model: model, navigation: navigation, runner: codexRunner, timeline: timeline, parent: tree.parent[thread.id])
                    .frame(width: widths.detail)
                    .clipped()
                    .id(thread.id)
                if widths.inspector > 0 {
                    SessionInspector(model: model, navigation: navigation, timeline: timeline, detached: false)
                        .frame(width: widths.inspector)
                        .clipped()
                        .id(thread.id)
                        .overlay(alignment: .leading) {
                            PanelGrip(value: $preferredInspector, actual: widths.inspector, reverse: true)
                                .offset(x: -4)
                        }
                }
            } else {
                startPage
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: widths.compact, initial: true) { _, compact in
            if compact && navigation.showSidebar {
                autoCollapsed = true
                navigation.showSidebar = false
            } else if !compact && autoCollapsed {
                navigation.showSidebar = true
                autoCollapsed = false
            }
        }
        .overlay(alignment: .leading) {
            if widths.sidebar > 0 && !widths.overlaySidebar {
                PanelGrip(value: $preferredSidebar, actual: widths.sidebar, reverse: false)
                    .offset(x: widths.sidebar - 4)
            }
            if widths.overlaySidebar {
                ZStack(alignment: .leading) {
                    Color.black.opacity(0.13).onTapGesture { navigation.showSidebar = false }
                    sidebar(tree, widths).frame(width: widths.sidebar)
                        .shadow(color: .black.opacity(0.14), radius: 14, x: 5)
                }
            }
        }
    }

    private var startPage: some View {
        VStack(spacing: 14) {
            if !model.searchQuery.isEmpty || model.clientFilter != nil || model.statusScope != .all {
                StationBadge(size: 60)
                Text("没有符合条件的会话").workstationFont(17, weight: .semibold)
                Button("清除筛选") { model.searchQuery = ""; model.clientFilter = nil; model.statusScope = .all }
            } else {
                NewSessionView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.conversation)
    }

    private func sidebar(_ tree: SessionTree, _ widths: SessionSizes) -> some View {
        let rows = tree.orderedRows(matching: model.filteredThreads)
        let sections = SidebarProject.sections(rows)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(palette.quiet)
                    TextField("搜索会话", text: $model.searchQuery)
                        .textFieldStyle(.plain).workstationFont(12).focused($searchFocused)
                    if !model.searchQuery.isEmpty {
                        Button { model.searchQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.quiet) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9).frame(height: max(31, 28 * scale))
                .background(palette.hover.opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
                ControlGlyph("square.and.pencil", "新建会话", size: min(17, 14 * scale)) { model.openCompose(.custom) }
                    .keyboardShortcut("n", modifiers: .command)
            }
            .padding(.horizontal, 13).padding(.top, 13)
            if !model.isReadOnly {
                Button { model.openRelay() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 14, weight: .semibold))
                        Text(GoogleRoute.saved() == .desktop ? "新建协作" : "自动协作").workstationFont(12, weight: .semibold).lineLimit(1)
                        Spacer(minLength: 2)
                        Image(systemName: "plus").font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 9).padding(.vertical, 8)
                    .background(palette.accentWash.opacity(0.77), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 12).padding(.top, 9)
                    .help("新建协作（⇧⌘N）")
            }
            HStack(spacing: 4) {
                Menu {
                    Picker("状态", selection: $model.statusScope) {
                        ForEach(StatusScope.allCases) { scope in Text(scope.label).tag(scope) }
                    }.pickerStyle(.inline)
                    Divider()
                    Picker("客户端", selection: $model.clientFilter) {
                        Text("所有客户端").tag(Client?.none)
                        ForEach(Client.groups) { client in Text(client.groupName).tag(Client?.some(client)) }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing: 5) {
                        Text(model.clientFilter?.groupShortName ?? "\(model.statusScope.label)会话")
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                    }.workstationFont(11, weight: .medium).foregroundStyle(palette.muted)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(palette.muted)
                Spacer(minLength: 2)
                Text("\(rows.count)").workstationFont(10.5).monospacedDigit().foregroundStyle(palette.quiet)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(sections) { group in
                            let folded = collapsedProjects.contains(group.id) && model.searchQuery.isEmpty
                            Button {
                                if folded { collapsedProjects.remove(group.id) }
                                else { collapsedProjects.insert(group.id) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: folded ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold)).frame(width: 10)
                                    Image(systemName: "folder").font(.system(size: 12))
                                    Text(group.title).workstationFont(11.2, weight: .medium).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 2)
                                    if folded { Text("\(group.rows.count)").font(.system(size: 11)).monospacedDigit() }
                                }
                                .foregroundStyle(palette.muted).contentShape(Rectangle())
                                .padding(.horizontal, 8).padding(.vertical, 7)
                            }
                            .buttonStyle(.plain).help(group.id.isEmpty ? group.title : group.id)
                            if !folded {
                                ForEach(group.rows) { row in
                                    let thread = row.thread
                                    SidebarRow(thread: thread, selected: model.selectedThreadID == thread.id,
                                               isChild: tree.parent[thread.id] != nil, depth: row.depth, width: widths.sidebar) {
                                        model.selectThread(thread.id)
                                        if widths.overlaySidebar { navigation.showSidebar = false }
                                    }.id(thread.id)
                                }
                            }
                        }
                    }.padding(.horizontal, 8).padding(.bottom, 15)
                }
                .onChange(of: model.selectedThreadID) { _, id in
                    if let id {
                        if let section = sections.first(where: { $0.rows.contains { $0.id == id } }) {
                            collapsedProjects.remove(section.id)
                        }
                        proxy.scrollTo(id)
                    }
                }
            }

            Button { model.toggleExample() } label: {
                Label(model.isReadOnly ? "返回我的会话" : "时间线示例", systemImage: model.isReadOnly ? "arrow.uturn.left" : "play.circle")
                    .workstationFont(11.5, weight: .medium)
                    .foregroundStyle(model.isReadOnly ? palette.accent : palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 13).padding(.vertical, 9).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Rectangle().fill(palette.line).frame(height: 0.7)
            HStack(spacing: 9) {
                ControlGlyph("gearshape", "工作站设置") { model.openSettings() }
                ControlGlyph("folder", "打开本地会话记录（⌘O）", size: 13) { model.openTranscript() }
                ControlGlyph(model.isStageBarVisible ? "menubar.dock.rectangle" : "menubar.rectangle", "切换悬浮栏", active: model.isStageBarVisible) { model.onToggleStageBar?() }
                Spacer(minLength: 3)
                ControlGlyph("rectangle.split.2x1", "分屏与接力", size: 13) {
                    if model.isReadOnly { model.toggleExample() }
                    model.applySplit(.codex, GoogleRoute.saved().client)
                }.disabled(model.isReadOnly)
                if !stage.isAccessibilityTrusted {
                    ControlGlyph("lock", "授权窗口分屏", size: 12) { stage.requestAccessibilityPermission() }
                }
            }.padding(.horizontal, 13).frame(height: max(44, 39 * scale))
        }
        .background(palette.sidebar)
    }
}

private struct SidebarProject: Identifiable {
    struct Row: Identifiable {
        let thread: ConversationThread
        let depth: Int
        var id: UUID { thread.id }
    }
    let id: String
    var title: String { id.isEmpty ? "本地会话" : URL(fileURLWithPath: id).lastPathComponent }
    var rows: [Row]

    static func sections(_ ordered: [(thread: ConversationThread, depth: Int)]) -> [Self] {
        var result = [Self]()
        for row in ordered {
            let path = row.thread.workspacePath ?? ""
            if result.isEmpty || (row.depth == 0 && result.last?.id != path) {
                result.append(Self(id: path, rows: []))
            }
            result[result.count - 1].rows.append(Row(thread: row.thread, depth: row.depth))
        }
        return result
    }
}

private struct SidebarRow: View {
    let thread: ConversationThread
    let selected: Bool
    let isChild: Bool
    let depth: Int
    let width: CGFloat
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.workstationPalette) private var palette
    @Environment(\.workstationTextScale) private var scale

    private var failed: Bool {
        thread.latest.delivery?.state == .failed || thread.latest.executionFailure != nil || thread.root.relay?.phase == .failed
    }
    private var label: String {
        if failed { return thread.latest.delivery?.state == .failed ? "未送达" : "执行失败" }
        if let state = thread.root.relay { return state.phase == .completed ? "已完成" : state.displayPhase }
        if let agent = thread.waitingFor, thread.status == .open { return "待 \(agent.groupShortName)" }
        return thread.status.label
    }
    private var tone: Color {
        if failed { return palette.danger }
        if thread.root.relay?.waitingForDesktop == true { return palette.warning }
        if let phase = thread.root.relay?.phase, [.paused, .needsUser, .limit].contains(phase) { return palette.warning }
        return thread.isActive ? palette.returnLine : palette.quiet
    }
    private var stamp: String {
        if Calendar.current.isDateInToday(thread.updatedAt) {
            return thread.updatedAt.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        let c = Calendar.current.dateComponents([.month, .day], from: thread.updatedAt)
        return "\(c.month ?? 1)/\(c.day ?? 1)"
    }

    var body: some View {
        let agent = SessionTimeline.mainClient(of: thread)
        let avatar = min(39, max(27, round(29 * scale))) - (isChild ? 3 : 0)
        let inset = CGFloat(min(depth, 2)) * (width < 270 ? 9 : 13)
        let metaSize = min(13, 10.5 * scale)
        return Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                AgentAvatar(client: agent, diameter: avatar, active: selected)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(thread.subject)
                        .workstationFont(12.4, weight: selected ? .semibold : .medium)
                        .foregroundStyle(palette.ink)
                        .lineLimit(selected ? 3 : 2).multilineTextAlignment(.leading)
                        .lineSpacing(1).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        if isChild { Image(systemName: "arrow.turn.down.right").font(.system(size: 9.5, weight: .medium)).foregroundStyle(palette.quiet) }
                        if failed { Image(systemName: "exclamationmark.circle.fill").font(.system(size: 10)).foregroundStyle(tone) }
                        else if thread.isActive { Circle().fill(tone).frame(width: 5, height: 5) }
                        Text(label).font(.system(size: metaSize, weight: .medium)).foregroundStyle(tone).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(stamp).font(.system(size: metaSize)).monospacedDigit().foregroundStyle(palette.quiet).fixedSize()
                    }
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 8)
            .background(selected ? palette.hover : hovered ? palette.hover.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .padding(.leading, inset)
            .overlay(alignment: .leading) {
                if depth > 0 { Rectangle().fill(palette.line).frame(width: 1).padding(.leading, inset * 0.48) }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(thread.subject) · \(agent.groupName) · \(label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(thread.subject) · \(label) · \(thread.messages.count) 条消息")
    }
}

struct SessionActions: View {
    @ObservedObject var model: WorkstationModel
    let thread: ConversationThread

    var body: some View {
        Button("接力给 \((thread.waitingFor ?? thread.latest.to).label)") { model.dispatchThread(thread, splitWithSender: false) }
        Button("双拼并复制接力指令") { model.dispatchThread(thread, splitWithSender: true) }
        if GoogleRoute.saved() == .antigravity {
            Button("复制全自动协同指令并打开 Antigravity") { model.launchAutoPilotInAntigravity(for: thread) }
        }
        Menu("直跑 Codex") {
            Button("只读审查") { model.runCodexAutonomously(for: thread, sandbox: .readOnly) }
            Button("允许修改项目代码") { model.runCodexAutonomously(for: thread, sandbox: .workspaceWrite) }
        }
        .disabled(model.codexRunner.isRunning || thread.waitingFor != .codex)
    }
}

private struct NewSessionView: View {
    @ObservedObject var model: WorkstationModel
    @Environment(\.workstationPalette) private var palette
    @Environment(\.workstationTextScale) private var scale
    @FocusState private var focused: Bool
    @State private var hovering: Client?

    var body: some View {
        GeometryReader { proxy in
            let area = max(300, min(proxy.size.width - 48, 628))
            let small = proxy.size.height < 535 || area < 510
            let diameter = min(small ? 60 : 84, max(45, area / 7.7))
            VStack(spacing: 0) {
                Spacer(minLength: 10)
                if GoogleRoute.saved() == .desktop {
                    Label(GoogleRoute.autoEnabled() ? "Gemini 桌面自动交接" : "Gemini 桌面交接", systemImage: "macwindow")
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.returnLine)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(palette.successWash, in: Capsule())
                        .padding(.bottom, small ? 9 : 13)
                }
                Text("让谁先接手？")
                    .font(.system(size: small ? 20 : min(30, 22 * scale), weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .padding(.bottom, small ? 17 : 26)
                HStack(spacing: 4) {
                    ForEach(Client.groups) { client in
                        let chosen = model.launchLead == client
                        Button { model.launchLead = client; focused = true } label: {
                            VStack(spacing: 9) {
                                AgentAvatar(client: client, diameter: diameter, active: chosen)
                                    .padding(4)
                                    .overlay(Circle().strokeBorder(chosen ? palette.signal(client) : .clear, lineWidth: 1.6))
                                    .scaleEffect(hovering == client ? 1.045 : 1)
                                Text(client.groupShortName)
                                    .font(.system(size: min(small ? 13 : 15.5, 13 * scale), weight: chosen ? .semibold : .medium))
                                    .foregroundStyle(chosen ? palette.signal(client) : palette.muted)
                            }
                            .frame(maxWidth: .infinity).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .animation(.easeOut(duration: 0.13), value: hovering)
                        .onHover { inside in
                            if inside { hovering = client } else if hovering == client { hovering = nil }
                        }
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .disabled(GoogleRoute.saved() == .desktop && client == .claude)
                        .help(GoogleRoute.saved() == .desktop && client == .claude ? "Claude 的自动协作需在设置中启用反重力" : "选择 \(client.dockLabel) 负责本次任务")
                    }
                }.frame(maxWidth: min(area, 528))
                VStack(alignment: .leading, spacing: 12) {
                    TextField("描述任务和完成标准…", text: $model.launchText, axis: .vertical)
                        .lineLimit(2...4).textFieldStyle(.plain).workstationFont(13.5)
                        .focused($focused).onSubmit { model.openRelay() }
                    HStack {
                        Button { model.openCompose(.custom) } label: { Label("手动交接", systemImage: "square.and.pencil") }
                            .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.muted)
                        Spacer()
                        Button { model.openRelay() } label: {
                            HStack(spacing: 6) {
                                Text("配置协作").font(.system(size: 12.5, weight: .semibold))
                                Image(systemName: "arrow.right").font(.system(size: 11.5, weight: .semibold))
                            }.padding(.horizontal, 13).frame(height: 32).foregroundStyle(palette.accentText)
                                .background(palette.accent, in: Capsule())
                        }.buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .padding(small ? 13 : 17)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(focused ? palette.accent.opacity(0.85) : palette.line))
                .shadow(color: .black.opacity(0.044), radius: 9, y: 3)
                .padding(.top, small ? 20 : 32)
                HStack(spacing: 15) {
                    Button { model.onShowTour?() } label: {
                        Label("试试接力看板", systemImage: "waveform.path.ecg").foregroundStyle(palette.returnLine)
                    }.help("四步并行接力演示，不调用模型")
                    Rectangle().fill(palette.line).frame(width: 1, height: 12)
                    Button { model.toggleExample() } label: { Label("查看时间线示例", systemImage: "play.circle") }
                }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.muted)
                    .padding(.top, small ? 14 : 21)
                Spacer(minLength: 16)
            }
            .frame(width: area)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
