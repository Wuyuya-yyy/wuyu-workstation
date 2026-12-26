import AppKit
import QuartzCore
import UniformTypeIdentifiers
import SwiftUI

enum WorkstationSheet: Identifiable {
    case compose(Composer)
    case relay(ConversationThread?)
    case excerpts([RelayExcerpt])
    case comparison(BoardTarget)
    case gemini(GeminiTurn)
    case settings

    var id: String {
        switch self {
        case .compose(let draft): "compose-\(draft.id)"
        case .relay(let thread): "relay-\(thread?.id.uuidString ?? "new")"
        case .settings: "settings"
        case .excerpts: "relay-excerpts"
        case .gemini(let turn): "gemini-\(turn.id)"
        case .comparison(let target): "review-\(target.packetID)"
        }
    }
}

enum StatusScope: String, CaseIterable, Identifiable {
    case active, all, archived
    var id: String { rawValue }
    var label: String {
        switch self {
        case .active: "进行中"
        case .all: "全部"
        case .archived: "归档"
        }
    }
}

@MainActor
final class WorkstationModel: ObservableObject {
    let store: BridgeStore
    let stageManager = WindowStageManager()
    let themeStore = WorkstationThemeStore()
    let codexRunner = CodexRunner()
    let team: TeamRelay
    let quotaMonitor = QuotaMonitor()

    @Published var threads: [ConversationThread] = [] {
        didSet {
            board = RelayBoard(threads)
            if !excerptIDs.isEmpty {
                let packets = Set(threads.flatMap { $0.messages.map(\.id) })
                let kept = excerptIDs.filter(packets.contains)
                if kept != excerptIDs { excerptIDs = kept }
            }
            if !isReadOnly { rebuildWorkspace() }
        }
    }
    @Published var selectedThreadID: UUID? {
        didSet { if oldValue != selectedThreadID { rebuildTimeline() } }
    }
    @Published var clientFilter: Client?
    @Published var statusScope: StatusScope = .all
    @Published private(set) var preview: SessionPreview? {
        didSet { rebuildWorkspace() }
    }
    private var openingFile: Task<Void, Never>?
    var isReadOnly: Bool { preview != nil }
    var isTranscript: Bool { preview?.source != nil }
    var isReplay: Bool { preview?.source?.pathExtension.lowercased() == "wuyu" }
    private(set) var tree = SessionTree([])
    private(set) var timeline: SessionTimeline?

    private func rebuildWorkspace() {
        tree = SessionTree(workspaceThreads)
        rebuildTimeline()
    }

    private func rebuildTimeline() {
        timeline = selectedThreadID.flatMap { tree.byID[$0] }.map { SessionTimeline(root: $0, tree: tree) }
    }

    private(set) var board = RelayBoard([])
    @Published private(set) var excerptIDs: [UUID] = []
    // Only the bundled tour is mirrored on the HUD. Files opened for private
    // inspection do not become part of the live board or its activity totals.
    var showingTour: Bool { isReadOnly && preview?.source == nil }
    var displayedBoard: RelayBoard { showingTour ? RelayBoard(workspaceThreads) : board }
    var onShowBoard: ((Client?) -> Void)?
    var onShowTour: (() -> Void)?
    var onBoardHover: ((Client?, Bool) -> Void)?
    var onBoardUpdate: (([BoardNotice]) -> Void)?
    var onDismissBoard: (() -> Void)?

    func locateOnBoard(_ target: BoardTarget, tour: Bool = false) {
        guard sheet == nil else { return }
        let pool = tour ? workspaceThreads : threads
        guard (!tour || showingTour), let thread = pool.first(where: { $0.id == target.threadID }),
              thread.messages.contains(where: { $0.id == target.packetID }) else {
            report("原消息已不可用。", isError: true)
            return
        }
        onDismissBoard?()
        openingFile?.cancel()
        if isReadOnly && !tour { toggleExample() }
        selectThread(thread.id)
        navigation.tab = .timeline
        navigation.showInspector = !navigation.panelVisible
        onShowMainWindow?()
        navigation.locate(target.packetID, from: .original)
    }

    func openGemini(_ turn: GeminiTurn) {
        guard sheet == nil, team.desktopTurns[turn.threadID]?.id == turn.id else { return }
        onDismissBoard?()
        if isReadOnly { toggleExample() }
        selectThread(turn.threadID)
        onShowMainWindow?()
        sheet = .gemini(turn)
    }

    func compareReviews(_ target: BoardTarget) {
        guard sheet == nil, ReviewPair(target, tree: tree) != nil else { return }
        onDismissBoard?()
        if isReadOnly { selectedThreadID = target.threadID }
        else { selectThread(target.threadID) }
        onShowMainWindow?()
        sheet = .comparison(target)
    }

    private var allowsExcerpts: Bool {
        if isReadOnly { return false }
        if case .comparison = sheet { return true }
        return sheet == nil
    }

    func toggleExcerpt(_ id: UUID) {
        guard allowsExcerpts else { return }
        if let index = excerptIDs.firstIndex(of: id) { excerptIDs.remove(at: index); return }
        guard excerptIDs.count < RelayExcerpt.limit else {
            report("最多选 \(RelayExcerpt.limit) 条，先在摘录交接中整理。", isError: true)
            return
        }
        guard threads.contains(where: { $0.messages.contains(where: { $0.id == id }) }) else { return }
        excerptIDs.append(id)
    }

    func clearExcerpts() { excerptIDs = [] }

    func reviewExcerpts() {
        guard allowsExcerpts, !excerptIDs.isEmpty else { return }
        let selection = excerptIDs.compactMap { id -> RelayExcerpt? in
            guard let owner = threads.first(where: { $0.messages.contains(where: { $0.id == id }) }),
                  let packet = owner.messages.first(where: { $0.id == id }) else { return nil }
            let parent = tree.parent[owner.id].flatMap { tree.byID[$0] }
            let plan = parent?.root.relay?.plan ?? owner.root.relay?.plan
            return RelayExcerpt(packet, plan: plan)
        }
        guard selection.count == excerptIDs.count else { return }
        onDismissBoard?()
        onShowMainWindow?()
        sheet = .excerpts(selection)
    }

    func startExcerpts(_ draft: RelayDraft) throws {
        guard !isReadOnly, case .excerpts(let clips) = sheet,
              !clips.isEmpty, clips.map(\.id) == excerptIDs else {
            throw BridgeError("摘录来源已变化，请返回重新选择。")
        }
        // Revalidate from disk. A watcher may still be coalescing a deletion.
        let packets = try store.threads(includeArchived: true).flatMap(\.messages)
        guard clips.allSatisfy({ quote in packets.contains { $0.id == quote.id && $0.body == quote.text } }) else {
            throw BridgeError("摘录原文已变化，请返回重新选择。")
        }
        let savedText = launchText, savedLead = launchLead
        try startRelay(draft, existing: nil)
        launchText = savedText
        launchLead = savedLead
        clearExcerpts()
    }

    @Published var latestArrival: Packet?
    @Published var autoHideDock = DockReveal.enabled() {
        didSet {
            UserDefaults.standard.set(autoHideDock, forKey: DockReveal.preferenceKey)
            onAutoHideChanged?()
        }
    }
    var reservesDesktop: Bool { isStageBarVisible && !autoHideDock }
    @Published var compactDock = UserDefaults.standard.object(forKey: "workstation.hud.compact") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(compactDock, forKey: "workstation.hud.compact")
            onDockStyleChanged?()
        }
    }
    let navigation = SessionNavigation()
    private var savedSelection: (UUID?, StatusScope, Client?, String)?
    var drafts: [UUID: String] = [:]
    @Published var launchText = ""
    @Published var launchLead: Client = .codex
    var workspaceThreads: [ConversationThread] { preview?.threads ?? threads }
    @Published var searchQuery = ""
    @Published var feedback: (message: String, isError: Bool)?
    @Published var stageBanner: String?
    @Published var showRawMarkdown = false
    @Published var sheet: WorkstationSheet? {
        didSet { if sheet != nil { onDismissBoard?() } }
    }
    @Published var isStageBarVisible = true
    @Published var isMainWindowVisible = true
    @Published var stageBarEdge: StageBarEdge = StageBarEdge.saved() {
        didSet {
            UserDefaults.standard.set(stageBarEdge.rawValue, forKey: StageBarEdge.preferenceKey)
            onStageBarEdgeChanged?(stageBarEdge)
        }
    }

    var onToggleMainWindow: (() -> Void)?
    var onShowMainWindow: (() -> Void)?
    var onHideMainWindow: (() -> Void)?
    var onToggleStageBar: (() -> Void)?
    var onRaiseStageBar: (() -> Void)?
    var onStageBarEdgeChanged: ((StageBarEdge) -> Void)?
    var onDockGeometryChanged: (() -> Void)?
    var onToggleDockSizeHud: (() -> Void)?
    var onDockStyleChanged: (() -> Void)?
    var onAutoHideChanged: (() -> Void)?
    var onDockActions: ((DockPage) -> Void)?
    var onHideTransientDock: (() -> Void)?
    var onToggleTimelinePanel: (() -> Void)?
    var onNewPacket: ((Packet) -> Void)?
    var onUpdateBadge: ((Int) -> Void)?
    var activeScreenProvider: (() -> NSScreen?)?

    private var activeScreen: NSScreen? { activeScreenProvider?() ?? NSScreen.main }

    private var watcher: MailboxWatcher?
    private var knownPacketIDs: Set<UUID> = []
    private var hasBaseline = false
    private var bannerClearTask: Task<Void, Never>?

    init(store: BridgeStore, transport: any AgentTransport = NativeAgentTransport(),
         gemini: any GeminiDesktopChannel = NativeGeminiDesktop.shared) {
        self.store = store
        team = TeamRelay(store: store, transport: transport, gemini: gemini)
        team.onRefresh = { [weak self] in self?.refresh() }
        team.onFinish = { [weak self] id, info, failed in
            guard let self else { return }
            if self.threads.first(where: { $0.id == id })?.root.relay?.plan.quietHandoff == true { return }
            if self.selectedThreadID == id { self.report(info, isError: failed) }
            self.showBanner(info)
            if !failed && BoardPreferences.enabled(BoardPreferences.sound) { NSSound(named: .init("Glass"))?.play() }
        }
    }

    func start() {
        refresh(initial: true)
        if threads.contains(where: { $0.root.relay?.isActive == true }) {
            team.recoverInterrupted(threads)
            refresh(initial: true)
        }
        let watcher = MailboxWatcher(directory: store.directory) { [weak self] in
            self?.refresh(fromWatcher: true)
        }
        watcher.start()
        self.watcher = watcher
        stageManager.startMonitoringTrust { [weak self] in
            self?.showBanner("分屏权限已生效，浏览器式切换与一键分屏已就绪！")
            self?.report("分屏权限已生效，现在可以直接使用一键分屏。")
        }
    }

    var filteredThreads: [ConversationThread] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return workspaceThreads.filter { thread in
            switch statusScope {
            case .active: if !thread.isActive { return false }
            case .archived: if thread.status != .archived { return false }
            case .all: break
            }
            if let clientFilter {
                let matches = thread.waitingFor?.group == clientFilter.group
                    || thread.latest.to.group == clientFilter.group
                    || thread.participants.contains { $0.group == clientFilter.group }
                if !matches { return false }
            }
            if !needle.isEmpty {
                let hit = thread.subject.lowercased().contains(needle)
                    || (thread.workspacePath?.lowercased().contains(needle) ?? false)
                    || thread.messages.contains { $0.body.lowercased().contains(needle) }
                    || thread.attachedFiles.contains { $0.lowercased().contains(needle) }
                if !hit { return false }
            }
            return true
        }
    }

    var selectedThread: ConversationThread? {
        selectedThreadID.flatMap { tree.byID[$0] }
    }

    func selectThread(_ id: UUID) {
        if isReadOnly && threads.contains(where: { $0.id == id }) { toggleExample() }
        if !filteredThreads.contains(where: { $0.id == id }) {
            statusScope = .all
            clientFilter = nil
            searchQuery = ""
        }
        selectedThreadID = id
        navigation.clearJump()
    }

    func toggleExample() {
        onDismissBoard?()
        openingFile?.cancel()
        if isReadOnly {
            preview = nil
            if let (selection, scope, filter, query) = savedSelection {
                statusScope = scope
                clientFilter = filter
                searchQuery = query
                selectedThreadID = threads.contains(where: { $0.id == selection }) ? selection : filteredThreads.first?.id
            }
            savedSelection = nil
        } else {
            present(.example)
        }
        feedback = nil
        navigation.tab = .timeline
        navigation.showInspector = !navigation.panelVisible
        navigation.clearJump()
    }

    func present(_ source: SessionPreview) {
        onDismissBoard?()
        if !isReadOnly { savedSelection = (selectedThreadID, statusScope, clientFilter, searchQuery) }
        preview = source
        searchQuery = ""
        clientFilter = nil
        statusScope = .all
        selectedThreadID = source.initialID
        feedback = nil
        navigation.tab = .timeline
        navigation.showInspector = !navigation.panelVisible
        navigation.clearJump()
    }

    func openTranscript() {
        onShowMainWindow?()
        let panel = NSOpenPanel()
        panel.title = "打开本地会话记录"
        panel.prompt = "只读打开"
        panel.message = "选择无语工作站回放，或 Codex、Claude Code 的 JSONL 文件。只在本机查看，不写入共享黑板。"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["wuyu", "jsonl", "ndjson"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        readTranscript(url)
    }

    func readTranscript(_ url: URL) {
        openingFile?.cancel()
        let parse = Task.detached(priority: .userInitiated) { try LocalTranscript.open(url) }
        openingFile = Task { [weak self] in
            do {
                let source = try await withTaskCancellationHandler(operation: { try await parse.value }, onCancel: { parse.cancel() })
                guard !Task.isCancelled, let self else { return }
                self.present(source)
                if source.omittedLargeLines > 0 {
                    self.report("已略过 \(source.omittedLargeLines) 条超过 4 MiB 的记录。")
                }
            } catch {
                if !Task.isCancelled { self?.report(error.localizedDescription, isError: true) }
            }
        }
    }

    var activePendingThread: ConversationThread? {
        if !isReadOnly, let selectedThread, selectedThread.isActive, selectedThread.root.relay == nil { return selectedThread }
        return threads.first { $0.isActive && $0.root.relay == nil }
    }

    func refresh(initial: Bool = false, fromWatcher: Bool = false, reportSuccess: Bool = false) {
        do {
            let loaded = try store.threads(includeArchived: true)
            let newIDs = Set(loaded.flatMap { $0.messages.map(\.id) })

            let baseline = initial || !hasBaseline
            if !baseline {
                let added = newIDs.subtracting(knownPacketIDs)
                if !added.isEmpty,
                   let newest = loaded.flatMap(\.messages)
                    .filter({ added.contains($0.id) })
                    .sorted(by: { $0.createdAt > $1.createdAt })
                    .first {
                    let quiet = loaded.first(where: { $0.id == newest.effectiveThreadId })?.root.relay?.plan.quietHandoff == true
                    if !quiet && (newest.relayRecord == nil || newest.relayRecord?.target != nil) {
                        latestArrival = newest
                        onNewPacket?(newest)
                    }
                    if !quiet && fromWatcher && newest.author != .user && newest.relayRecord == nil && newest.templateId != "relay_review" {
                        showBanner("收到 \(newest.senderLabel) → \(newest.recipientLabel)：\(newest.subject)")
                        if BoardPreferences.enabled(BoardPreferences.sound) { NSSound(named: .init("Glass"))?.play() }
                    }
                }
            }

            let oldBoard = board
            threads = loaded
            let changes = baseline ? [] : BoardNotice.changes(previous: oldBoard, next: board, known: knownPacketIDs)
            knownPacketIDs = newIDs
            hasBaseline = true
            onBoardUpdate?(changes)
            stageManager.refreshStatus()
            onUpdateBadge?(board.pending)

            if selectedThread == nil {
                selectedThreadID = filteredThreads.first?.id
            }
            if reportSuccess {
                report("黑板已刷新（共 \(loaded.count) 条线程）。")
            }
        } catch {
            report(error.localizedDescription, isError: true)
        }
    }

    func saveCompose(_ payload: ComposePayload, draft: Composer) throws {
        guard !isReadOnly else { throw BridgeError("示例只供查看，请返回自己的会话。") }
        let saved: Packet
        switch draft {
        case .workflow(_, let parent):
            let steps = payload.template.interactiveSteps
            saved = try store.send(
                from: payload.from, to: payload.to, subject: payload.subject, body: payload.body,
                workspacePath: payload.workspacePath,
                attachedFiles: payload.attachedFiles.isEmpty ? nil : payload.attachedFiles,
                gitDiffSummary: payload.gitDiffSummary,
                templateId: payload.template == .custom ? nil : payload.template.rawValue,
                workflowSteps: steps.isEmpty ? nil : steps,
                parentPacketID: parent?.id, author: .user
            )
        case .reply(let thread, let original):
            saved = try store.reply(
                to: (original ?? thread.latest).id, from: payload.from, body: payload.body,
                nextTo: payload.nextTo, markDone: payload.markDone,
                workspacePath: payload.workspacePath,
                attachedFiles: payload.attachedFiles.isEmpty ? nil : payload.attachedFiles
            )
        case .exchange(let thread):
            saved = try store.sendMessage(in: thread.id, from: payload.from, to: payload.to, body: payload.body)
        }

        sheet = nil
        refresh()
        selectThread(saved.effectiveThreadId)
        report(selectedThread?.isActive == false ? "回执已保存，会话已完成。" : "已写入本地黑板，等待 \(saved.to.label) 回复。")

        if payload.launchSplitAfterSave, let thread = threads.first(where: { $0.id == saved.effectiveThreadId }), thread.isActive {
            dispatchThread(thread, splitWithSender: true)
        }
    }

    func addQuestion(_ body: String, in thread: ConversationThread, to recipient: Client) throws {
        guard !isReadOnly else { throw BridgeError("示例只供查看。") }
        let sender = thread.root.from == recipient ? thread.root.to : thread.root.from
        let saved = try store.sendMessage(in: thread.id, from: sender, to: recipient, body: body, author: .user)
        refresh()
        selectThread(saved.effectiveThreadId)
        report("已写入黑板。用「接力」打开 \(recipient.label)，由你确认发送。")
    }

    func delivery(_ packet: Packet, state: DeliveryRecord.State?, detail: String? = nil) {
        guard !isReadOnly else { return }
        do {
            try store.recordDelivery(packet.id, state: state, detail: detail)
            refresh()
            report(state == nil ? "已清除投递标记。" : "已记录投递结果。")
        } catch { report(error.localizedDescription, isError: true) }
    }

    func openBranch(_ packet: Packet, in thread: ConversationThread) {
        guard !isReadOnly else { return }
        var source = packet
        source.workspacePath = packet.workspacePath ?? thread.workspacePath
        onShowMainWindow?()
        sheet = .compose(.workflow(.custom, parent: source))
    }

    func quickCaptureClipboardReply(for thread: ConversationThread) {
        guard let pasted = NSPasteboard.general.string(forType: .string),
              !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            report("剪贴板为空，请先在客户端复制回复后再点一键存回执。", isError: true)
            showBanner("剪贴板没有可导入的回复文本")
            return
        }
        let responder = thread.waitingFor ?? thread.latest.to
        do {
            let reply = try store.reply(to: thread.latest.id, from: responder, body: pasted)
            refresh()
            selectThread(reply.effectiveThreadId)
            let nextClient = threads.first(where: { $0.id == reply.effectiveThreadId })?.waitingFor
            if let nextClient, nextClient.supportsLocalMCP {
                _ = copy(makeShortMCPPrompt(packet: reply, target: nextClient))
                report("已从剪贴板存入 \(responder.label) 回执，并已复制 \(nextClient.label) 接力指令。")
                showBanner("已存 \(responder.label) 回执 → 接力指令已入剪贴板")
            } else {
                report("已从剪贴板存入 \(responder.label) 回执。")
                showBanner("已存 \(responder.label) 回执")
            }
        } catch {
            report(error.localizedDescription, isError: true)
        }
    }

    func runCodexAutonomously(for thread: ConversationThread, sandbox: CodexSandboxMode) {
        guard !isReadOnly, thread.waitingFor == .codex else {
            report("当前会话没有等待 Codex 的交接。", isError: true)
            return
        }
        selectedThreadID = thread.id
        showBanner("正在运行 Codex（\(sandbox.label)）…")
        report("正在运行本地 Codex（\(sandbox.label)），结果将自动写入当前线程…")
        codexRunner.run(thread: thread, sandbox: sandbox, store: store) { [weak self] result in
            guard let self else { return }
            self.refresh()
            switch result {
            case .success(let saved):
                if !self.isReadOnly && self.selectedThreadID == saved.effectiveThreadId {
                    self.report("Codex 已完成，回执已写入会话。")
                }
                self.showBanner("⚡ Codex 已完成并写入回执：\(thread.subject)")
                if BoardPreferences.enabled(BoardPreferences.sound) { NSSound(named: .init("Glass"))?.play() }
            case .failure(let error):
                if error is CancellationError {
                    self.report("已停止 Codex，未写入回执。")
                    return
                }
                self.report(error.localizedDescription, isError: true)
                self.showBanner("Codex 执行失败：\(error.localizedDescription)")
            }
        }
    }

    func launchAutoPilotInAntigravity(for thread: ConversationThread) {
        let prompt = """
        /wuyu-flow 请全自动接管并跑完无语工作站线程 `\(thread.id.uuidString)`（\(thread.subject)）。
        要求：全程不要让我当传声筒，由 Antigravity 与官方 codex MCP 自动完成独立审查、修改代码、复跑验证的多轮闭环，并把每一轮结果实时写入无语工作站直到标记完成。
        """
        guard copy(prompt) else { return }
        onHideMainWindow?()
        stageManager.focusSingle(.antigravity, edge: stageBarEdge, on: activeScreen, reserveBar: reservesDesktop, afterPlace: { [weak self] in
            self?.onRaiseStageBar?()
        }) { [weak self] msg, isErr in
            self?.report(isErr ? msg : "已复制全自动 /wuyu-flow 指令并切到 Antigravity，粘贴回车后即可全程零传声筒并在工作台看实时直播。", isError: isErr)
            self?.showBanner("已复制全自动协同指令 → 切至 Antigravity 粘贴发送即可看直播")
        }
    }

    func dispatchThread(_ thread: ConversationThread, splitWithSender: Bool) {
        let target = thread.waitingFor ?? thread.latest.to
        let sender = thread.latest.from == target ? (thread.root.from == target ? .codex : thread.root.from) : thread.latest.from

        guard target.resolvedAppURL() != nil || stageManager.runningApplication(for: target) != nil else {
            let reason = "未找到 \(target.label) 客户端，请在设置中绑定应用。"
            if thread.latest.delivery?.state != .delivered && thread.latest.to == target {
                delivery(thread.latest, state: .failed, detail: reason)
            }
            report(reason, isError: true)
            showBanner(reason)
            return
        }

        let copiedDescription: String
        if target.supportsLocalMCP {
            guard copy(makeShortMCPPrompt(packet: thread.latest, target: target)) else { return }
            copiedDescription = "极简 MCP 接力指令"
        } else {
            let packed = GitContextHelper.packGeminiContext(packet: thread.latest, thread: thread)
            guard copy(packed.text) else { return }
            copiedDescription = packed.skippedFiles.isEmpty
                ? "完整任务包"
                : "任务包（另有 \(packed.skippedFiles.count) 个文件需手动拖入附件）"
        }

        onHideMainWindow?()
        if splitWithSender && sender != target {
            stageManager.applySplitTwo(sender, target, ratio: 0.50, edge: stageBarEdge, on: activeScreen, reserveBar: reservesDesktop, afterPlace: { [weak self] in
                self?.onRaiseStageBar?()
            }) { [weak self] msg, isErr in
                self?.report(isErr ? msg : "已复制\(copiedDescription)，\(msg)", isError: isErr)
                self?.showBanner(isErr ? msg : "已复制\(copiedDescription) → \(sender.shortLabel) | \(target.shortLabel)")
            }
        } else {
            stageManager.focusSingle(target, edge: stageBarEdge, on: activeScreen, reserveBar: reservesDesktop, afterPlace: { [weak self] in
                self?.onRaiseStageBar?()
            }) { [weak self] msg, isErr in
                self?.report(isErr ? msg : "已复制\(copiedDescription)，\(msg)", isError: isErr)
                self?.showBanner(isErr ? msg : "已复制\(copiedDescription) → \(target.label)")
            }
        }
    }

    func focusTab(_ client: Client) {
        if client == .gemini, case .gemini = sheet {
            if let url = Client.gemini.resolvedAppURL() { NSWorkspace.shared.open(url) }
            return
        }
        onHideMainWindow?()
        if autoHideDock { onHideTransientDock?() }
        stageManager.focusSingle(client, edge: stageBarEdge, on: activeScreen, reserveBar: reservesDesktop, afterPlace: { [weak self] in
            self?.onRaiseStageBar?()
        }) { [weak self] msg, isErr in
            self?.report(msg, isError: isErr)
            if isErr { self?.showBanner(msg) }
        }
    }

    func applySplit(_ left: Client, _ right: Client, ratio: CGFloat = 0.50) {
        if !stageManager.isAccessibilityTrusted {
            stageManager.requestAccessibilityPermission()
        }
        onHideMainWindow?()
        stageManager.applySplitTwo(left, right, ratio: ratio, edge: stageBarEdge, on: activeScreen, reserveBar: reservesDesktop, afterPlace: { [weak self] in
            self?.onRaiseStageBar?()
        }) { [weak self] msg, isErr in
            self?.report(msg, isError: isErr)
            self?.showBanner(msg)
        }
    }

    func applyThreeSplit(_ primary: Client, _ topRight: Client, _ bottomRight: Client) {
        if !stageManager.isAccessibilityTrusted {
            stageManager.requestAccessibilityPermission()
        }
        onHideMainWindow?()
        stageManager.applySplitThree(primary, topRight, bottomRight, edge: stageBarEdge, on: activeScreen, reserveBar: reservesDesktop, afterPlace: { [weak self] in
            self?.onRaiseStageBar?()
        }) { [weak self] msg, isErr in
            self?.report(msg, isError: isErr)
            self?.showBanner(msg)
        }
    }

    func setStatus(_ status: PacketStatus, for thread: ConversationThread) {
        do {
            _ = try store.updateStatus(threadOrPacketId: thread.id, status: status)
            refresh()
            report("状态已更新为「\(status.label)」。")
        } catch {
            report(error.localizedDescription, isError: true)
        }
    }

    func deleteThread(_ thread: ConversationThread) {
        do {
            try store.deleteThread(thread.id)
            if selectedThreadID == thread.id { selectedThreadID = nil }
            refresh()
            report("已删除协作线程「\(thread.subject)」。")
        } catch {
            report(error.localizedDescription, isError: true)
        }
    }

    func openRelay(_ existing: ConversationThread? = nil) {
        if isReadOnly {
            guard existing == nil else { return }
            toggleExample()
        }
        onShowMainWindow?()
        sheet = .relay(existing)
    }

    func startRelay(_ draft: RelayDraft, existing: ConversationThread?) throws {
        guard !isReadOnly else { throw BridgeError("只读预览不能发起任务。") }
        let plan = draft.plan
        guard GoogleRoute.saved() != .desktop || !plan.requiresAntigravity else {
            throw BridgeError("当前使用独立 Gemini。原分工需要反重力，请从摘录交接发起新任务，或在设置中切换运行端。")
        }
        let path = draft.workspace ?? existing?.workspacePath
        try plan.validate(workspace: path)
        if plan.includeFiles { _ = try TeamRelay.materials(plan: plan) }
        let thread: ConversationThread
        if let existing {
            guard codexRunner.runningThreadID != existing.id, team.live[existing.id] == nil else {
                throw BridgeError("当前会话已有运行中的任务。")
            }
            let latest = try store.readThread(existing.id)
            guard latest.latest.id == existing.latest.id && latest.status != .archived else {
                throw BridgeError("会话已更新，请返回查看后再启动。")
            }
            if draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                thread = existing
            } else {
                let sender = plan.participants.first(where: { $0 != plan.lead }) ?? existing.root.from
                let saved = try store.sendMessage(in: existing.id, from: sender, to: plan.lead, body: draft.body, author: .user)
                thread = try store.readThread(saved.id)
                drafts[existing.id] = nil
            }
        } else {
            guard let origin = plan.participants.first(where: { $0 != plan.lead }) else {
                throw BridgeError("请至少选择两位成员。")
            }
            let saved = try store.send(from: origin, to: plan.lead, subject: draft.title,
                                       body: draft.body, workspacePath: path, attachedFiles: plan.sharedPaths, templateId: "team", author: .user)
            thread = try store.readThread(saved.id)
        }
        try team.start(thread: thread, plan: plan)
        if existing == nil { launchText = ""; launchLead = .codex }
        sheet = nil
        selectThread(thread.id)
        navigation.tab = .timeline
        navigation.showInspector = !navigation.panelVisible
        feedback = nil
    }

    func resumeRelay(_ thread: ConversationThread) {
        guard !isReadOnly, let saved = thread.root.relay else { return }
        guard GoogleRoute.saved() != .desktop || !saved.plan.requiresAntigravity else {
            report("此任务原来使用反重力。请点「重新分工」选用独立 Gemini，或在设置中切回反重力。", isError: true)
            return
        }
        do {
            try team.start(thread: thread, plan: saved.plan, resume: true)
            feedback = nil
        } catch { report(error.localizedDescription, isError: true) }
    }

    func openCompose(_ template: WorkflowTemplate = .implementReviewFix) {
        if isReadOnly { toggleExample() }
        onShowMainWindow?()
        sheet = .compose(.workflow(template))
    }

    func openReply(_ thread: ConversationThread, to original: Packet? = nil) {
        guard !isReadOnly else { return }
        onShowMainWindow?()
        sheet = .compose(.reply(thread, to: original))
    }

    func openExchange(_ thread: ConversationThread) {
        guard !isReadOnly else { return }
        onShowMainWindow?()
        sheet = .compose(.exchange(thread))
    }

    func openSettings() {
        onShowMainWindow?()
        sheet = .settings
    }

    func setDockVerticalWidth(_ width: CGFloat) {
        let clamped = min(StageBarMetrics.verticalWidthRange.upperBound, max(StageBarMetrics.verticalWidthRange.lowerBound, round(width)))
        UserDefaults.standard.set(Double(clamped), forKey: StageBarMetrics.verticalWidthKey)
        stageManager.updateMetrics(for: activeScreen)
        onDockGeometryChanged?()
    }

    func setDockVerticalLengthPercent(_ pct: CGFloat) {
        let clamped = min(StageBarMetrics.verticalLengthPercentRange.upperBound, max(StageBarMetrics.verticalLengthPercentRange.lowerBound, round(pct)))
        UserDefaults.standard.set(Double(clamped), forKey: StageBarMetrics.verticalLengthPercentKey)
        stageManager.updateMetrics(for: activeScreen)
        onDockGeometryChanged?()
    }

    func setDockHorizontalHeight(_ height: CGFloat) {
        let clamped = min(StageBarMetrics.horizontalHeightRange.upperBound, max(StageBarMetrics.horizontalHeightRange.lowerBound, round(height)))
        UserDefaults.standard.set(Double(clamped), forKey: StageBarMetrics.horizontalHeightKey)
        stageManager.updateMetrics(for: activeScreen)
        onDockGeometryChanged?()
    }

    func setDockHorizontalLengthPercent(_ pct: CGFloat) {
        let clamped = min(StageBarMetrics.horizontalLengthPercentRange.upperBound, max(StageBarMetrics.horizontalLengthPercentRange.lowerBound, round(pct)))
        UserDefaults.standard.set(Double(clamped), forKey: StageBarMetrics.horizontalLengthPercentKey)
        stageManager.updateMetrics(for: activeScreen)
        onDockGeometryChanged?()
    }

    func resetDockDimensions() {
        stageManager.resetBarDimensions(on: activeScreen)
        onDockGeometryChanged?()
    }

    func copy(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else {
            report("写入剪贴板失败。", isError: true)
            return false
        }
        return true
    }

    func report(_ message: String, isError: Bool = false) {
        feedback = (message, isError)
    }

    func showBanner(_ text: String) {
        stageBanner = text
        bannerClearTask?.cancel()
        bannerClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4.8))
            guard !Task.isCancelled else { return }
            self?.stageBanner = nil
        }
    }

    private func makeShortMCPPrompt(packet: Packet, target: Client) -> String {
        let id = packet.id.uuidString
        return "请调用 wuyu_read_thread(id=\"\(id)\") 读取指定交接。若可用，读取成功后用 wuyu_set_delivery(id=\"\(id)\", state=\"delivered\") 确认收到。按本次授权完成本阶段，再用 wuyu_submit_reply(id=\"\(id)\", from=\"\(target.rawValue)\", body=实际结果) 回执。"
    }
}

// MARK: - Floating Mac Liquid-Glass 4-Edge Dock Bar

struct StageBarView: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var stage: WindowStageManager
    @ObservedObject var themeStore: WorkstationThemeStore
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredClient: Client?

    private var palette: WorkstationPalette { themeStore.palette(for: scheme) }
    private var isVertical: Bool { model.stageBarEdge.isVertical }

    var body: some View {
        if model.compactDock {
            AgentDock(model: model, stage: stage, vertical: isVertical)
        } else {
            fullBar
        }
    }

    private var fullBar: some View {
        GeometryReader { geo in
            let liveW = max(56, geo.size.width)
            let liveH = max(40, geo.size.height)
            Group {
                if isVertical {
                    verticalRail(width: liveW, height: liveH)
                } else {
                    horizontalBar(width: liveW, height: liveH)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                VisualEffectGlass(material: .hudWindow, blendingMode: .behindWindow)
                palette.sidebar.opacity(0.68)
            }
            .clipShape(RoundedRectangle(cornerRadius: isVertical ? 16 : 13, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: isVertical ? 16 : 13, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.26),
                            palette.line.opacity(0.85),
                            palette.line.opacity(0.55),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.80), value: stage.activeLayout)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: model.isMainWindowVisible)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: model.stageBarEdge)
        .environment(\.workstationPalette, palette)
        .environment(\.workstationTextScale, 1)
    }

    // The long and short forms use the same action set. The frame decides whether
    // to show labels, secondary shortcuts, the task summary and status counts.
    private func horizontalBar(width: CGFloat, height: CGFloat) -> some View {
        let compact = width < 920
        let more = width >= 1130
        let tool = min(38, max(28, height - 12))
        let tabWidth: CGFloat = compact ? max(tool + 4, 42) : (more ? 111 : 93)
        let tile = min(height - 8, 49)
        return HStack(spacing: compact ? 5 : 8) {
            homeButton(width: compact ? 45 : 85, height: tile, title: compact ? nil : "无语")
            barDividerHorizontal
            ForEach(Client.groups) { client in
                clientTab(client, width: tabWidth, height: tile, labels: !compact, stacked: false)
            }
            barDividerHorizontal
            splitOverflowMenu(width: tool, height: tool, iconSize: 14, wideLabel: nil)
            if more {
                dockAction("rectangle.split.2x1", "双拼", width: 66, height: tool, expanded: true) {
                    model.applySplit(.codex, GoogleRoute.saved().client)
                }
            }
            Spacer(minLength: 0)
            if let banner = model.stageBanner, width >= 1024 {
                Text(banner).font(.system(size: 11.5)).lineLimit(1).foregroundStyle(palette.muted)
            } else if let waiting = model.activePendingThread, width >= 1024 {
                HStack(spacing: 6) {
                    Button {
                        model.selectThread(waiting.id)
                        model.onShowMainWindow?()
                    } label: {
                        Text(waiting.subject).font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.muted).lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.plain)
                    ControlGlyph("arrow.triangle.2.circlepath", "自动接力", size: 13) { model.openRelay(waiting) }
                    ControlGlyph("clipboard", "存入剪贴板回执", size: 13) { model.quickCaptureClipboardReply(for: waiting) }
                }.frame(maxWidth: 275)
            }
            Spacer(minLength: 0)
            dockAction("plus", "自动协作", width: compact ? tool : 90, height: tool, expanded: !compact, primary: true) { model.openRelay() }
            themeQuickMenu(width: tool, height: tool, iconSize: 14, wideTitle: nil)
            dockEdgeMenu(width: tool, height: tool, iconSize: 13, wideTitle: nil)
            settingsIconButton(width: tool, height: tool, iconSize: 14, wideTitle: nil)
            collapseBarIconButton(width: tool, height: tool, iconSize: 11)
        }.padding(.horizontal, 11).frame(width: width, height: height)
    }

    private func verticalRail(width: CGFloat, height: CGFloat) -> some View {
        let wide = width >= 118
        let inner = max(38, width - 16)
        let compact = height < 503
        let tall = height >= 630
        let roomy = height >= 790
        let gap: CGFloat = compact ? 4 : (tall ? 8 : 6)
        let extras = tall ? 4 : (compact ? 0 : 2)
        let utility: CGFloat = compact ? 29 : tall ? 35 : 32
        let home: CGFloat = compact ? 35 : 43
        let reserved = 22 + home + CGFloat(4 + extras) * utility + CGFloat(9 + extras) * gap + 6
        let perClient = min(wide ? 57 : (roomy ? 72 : 61), max(30, floor((height - reserved) / 4)))
        let showNames = wide || (inner >= 48 && perClient >= 52)
        return VStack(spacing: gap) {
            homeButton(width: inner, height: home, title: wide ? "无语" : nil)
            Rectangle().fill(palette.line).frame(width: inner - 6, height: 1)
            ForEach(Client.groups) { client in
                clientTab(client, width: inner, height: perClient, labels: showNames, stacked: !wide)
            }
            Rectangle().fill(palette.line).frame(width: inner - 6, height: 1)
            dockAction("plus", "自动协作", width: inner, height: utility, expanded: wide, primary: true) { model.openRelay() }
            splitOverflowMenu(width: inner, height: utility, iconSize: 14, wideLabel: wide ? "窗口分屏" : nil)
            if tall {
                dockAction("rectangle.split.2x1", "双拼", width: inner, height: utility, expanded: wide) { model.applySplit(.codex, GoogleRoute.saved().client) }
                dockAction("macwindow.on.rectangle", "时间线", width: inner, height: utility, expanded: wide) { model.onToggleTimelinePanel?() }
            }
            if roomy, let waiting = model.activePendingThread {
                dockAction("arrow.triangle.2.circlepath", "接力", width: inner, height: utility, expanded: wide) { model.openRelay(waiting) }
            }
            Spacer(minLength: 0)
            if !compact {
                themeQuickMenu(width: inner, height: utility, iconSize: 14, wideTitle: wide ? "主题" : nil)
                dockEdgeMenu(width: inner, height: utility, iconSize: 14, wideTitle: wide ? "停靠" : nil)
            }
            settingsIconButton(width: inner, height: utility, iconSize: 14, wideTitle: wide ? "设置" : nil)
            collapseBarIconButton(width: inner, height: utility, iconSize: 11)
        }
        .padding(.vertical, 9).frame(width: width, height: height)
    }

    private func homeButton(width: CGFloat, height: CGFloat, title: String?) -> some View {
        Button { model.onToggleMainWindow?() } label: {
            HStack(spacing: 6) {
                StationBadge(size: min(31, height - 4))
                if let title { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.ink) }
            }.frame(width: width, height: height)
                .background(model.isMainWindowVisible ? palette.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { model.onBoardHover?(nil, $0) }
        .accessibilityLabel("展开或收起工作台，悬停查看全员接力")
    }

    private func clientTab(_ client: Client, width: CGFloat, height: CGFloat, labels: Bool, stacked: Bool) -> some View {
        let active = stage.activeLayout?.involvedClients.contains { $0.group == client } == true
        let phase = model.board.badge(for: client)
        let running = stage.runningClients.contains { $0.group == client }
        let over = hoveredClient == client
        let size = min(stacked ? 38 : 32, width - 6, height - (labels && stacked ? 19 : 6))
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 6))
        return Button { model.focusTab(client.dockClient) } label: {
            layout {
                AgentAvatar(client: client, diameter: size, active: active || over)
                    .overlay(alignment: .topTrailing) {
                        AgentStatusMark(phase: phase, running: running).scaleEffect(min(1, size / 33)).offset(x: 3, y: -2)
                    }
                if labels {
                    Text(client.groupShortName).font(.system(size: stacked ? 10 : 11.5, weight: active ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.90)
                        .foregroundStyle(active || over ? palette.ink : palette.muted)
                    if !stacked && width >= 107 { Spacer(minLength: 0) }
                }
            }
            .padding(.horizontal, labels && !stacked && width >= 107 ? 9 : 0)
            .frame(width: width, height: height)
            .background(active || over ? palette.hover : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hoveredClient = client } else if hoveredClient == client { hoveredClient = nil }
            model.onBoardHover?(client, inside)
        }
        .accessibilityLabel("\(client.groupName) · \(phase?.label ?? "暂无待办")")
    }

    private func dockAction(_ icon: String, _ name: String, width: CGFloat, height: CGFloat, expanded: Bool,
                            primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13.5, weight: .medium))
                if expanded { Text(name).font(.system(size: 11.5, weight: .medium)).lineLimit(1) }
            }
            .foregroundStyle(primary ? palette.accentText : palette.muted)
            .frame(width: width, height: height)
            .background(primary ? palette.accent : palette.surface.opacity(0.64), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
    }

    private func splitOverflowMenu(width: CGFloat, height: CGFloat, iconSize: CGFloat, wideLabel: String?) -> some View {
        Button { model.onDockActions?(.split) } label: {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.split.2x2")
                    .font(.system(size: iconSize, weight: .medium))
                if let wideLabel {
                    Text(wideLabel).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(palette.muted)
            .padding(.horizontal, wideLabel == nil ? 0 : 9)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: width, height: height)
        .background(palette.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(palette.line.opacity(0.8)) }
        .help("更多双拼 / 三端联合分屏布局")
    }

    private func themeQuickMenu(width: CGFloat, height: CGFloat, iconSize: CGFloat, wideTitle: String?) -> some View {
        Button { model.onDockActions?(.themes) } label: {
            HStack(spacing: 6) {
                Image(systemName: "paintpalette").font(.system(size: iconSize, weight: .medium))
                if let wideTitle { Text(wideTitle).font(.system(size: 11.5, weight: .medium)) }
            }
            .foregroundStyle(palette.accent)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: width, height: height)
        .background(palette.accentWash.opacity(0.72), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help("快速切换配色主题（当前：\(themeStore.preset.label)）")
    }

    private func dockEdgeMenu(width: CGFloat, height: CGFloat, iconSize: CGFloat, wideTitle: String?) -> some View {
        Button { model.onDockActions?(.edges) } label: {
            HStack(spacing: 6) {
                Image(systemName: model.stageBarEdge.symbolName).font(.system(size: iconSize, weight: .medium))
                if let wideTitle { Text(wideTitle).font(.system(size: 11.5, weight: .medium)) }
            }
            .foregroundStyle(palette.muted)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: width, height: height)
        .background(palette.surface.opacity(0.68), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.line.opacity(0.7)) }
        .help("切换停靠方向或调节宽高 · 隐藏主窗口时也可直接拖边缘缩放")
    }

    private func settingsIconButton(width: CGFloat, height: CGFloat, iconSize: CGFloat, wideTitle: String?) -> some View {
        Button { model.openSettings() } label: {
            HStack(spacing: 6) {
                Image(systemName: "gearshape").font(.system(size: iconSize, weight: .medium))
                if let wideTitle { Text(wideTitle).font(.system(size: 11.5, weight: .medium)) }
            }
            .foregroundStyle(palette.muted)
            .frame(width: width, height: height)
            .background(palette.surface.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("工作站设置与尺寸调节（⌘,）")
    }

    private func collapseBarIconButton(width: CGFloat, height: CGFloat, iconSize: CGFloat) -> some View {
        Button { model.onToggleStageBar?() } label: {
            Image(systemName: collapseChevronName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(palette.quiet)
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("收起悬浮切换栏（可从顶部菜单栏图标随时唤回）")
    }

    private var collapseChevronName: String {
        switch model.stageBarEdge {
        case .top: "chevron.up"
        case .bottom: "chevron.down"
        case .left: "chevron.left"
        case .right: "chevron.right"
        }
    }

    private var barDividerHorizontal: some View {
        Rectangle().fill(palette.line).frame(width: 1, height: 20)
    }
}

// MARK: - Floating Panel Subclass, Always-Active Edge Resizer, Mini Size HUD & Coordinator

private final class StageBarPanel: NSPanel {
    var onContextClick: ((NSPoint) -> Void)?
    override func sendEvent(_ event: NSEvent) {
        if let onContextClick, event.type == .rightMouseDown ||
            (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            onContextClick(event.locationInWindow)
            return
        }
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class StageBarEdgeResizeOverlay: NSView {
    var usesCapsule: (() -> Bool)?
    var resetCapsule: (() -> Void)?
    private var draggingCapsule = false
    var edgeProvider: (() -> StageBarEdge)?
    var accentColorProvider: (() -> NSColor)?
    var onResizeBegan: (() -> Void)?
    var onResizeChanged: ((CGRect) -> Void)?
    var onResizeEnded: ((CGRect) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var hoveredMask: ResizeEdgeMask = []
    private var dragMask: ResizeEdgeMask = []
    private var isDragging = false
    private var dragStartMouse: NSPoint = .zero
    private var dragStartFrame: CGRect = .zero
    private var dragVisibleFrame: CGRect = .zero
    private var dragDockEdge: StageBarEdge = .top

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return resizeMask(at: local).isEmpty ? nil : self
    }

    override func cursorUpdate(with event: NSEvent) {
        if isDragging { applyCursor(for: dragMask); return }
        let mask = resizeMask(at: convert(event.locationInWindow, from: nil))
        updateHover(mask: mask)
        if mask.isEmpty { super.cursorUpdate(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        guard !isDragging else { return }
        let local = convert(event.locationInWindow, from: nil)
        updateHover(mask: resizeMask(at: local))
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isDragging else { return }
        let local = convert(event.locationInWindow, from: nil)
        updateHover(mask: resizeMask(at: local))
    }

    override func mouseExited(with event: NSEvent) {
        guard !isDragging else { return }
        updateHover(mask: [])
    }

    override func mouseDown(with event: NSEvent) {
        guard let win = window else { return }
        let local = convert(event.locationInWindow, from: nil)
        let mask = resizeMask(at: local)
        guard !mask.isEmpty else { return }

        draggingCapsule = usesCapsule?() == true
        if draggingCapsule && event.clickCount == 2 {
            resetCapsule?()
            return
        }
        isDragging = true
        dragMask = mask
        dragStartMouse = NSEvent.mouseLocation
        dragStartFrame = win.frame
        dragDockEdge = edgeProvider?() ?? .top
        dragVisibleFrame = (win.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1920, height: 1050)
        applyCursor(for: mask)
        needsDisplay = true
        onResizeBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let win = window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - dragStartMouse.x
        let dy = now.y - dragStartMouse.y
        let visible = dragVisibleFrame
        if draggingCapsule {
            let target = CapsuleGeometry.resized(start: dragStartFrame, mask: dragMask, dx: dx, dy: dy,
                                                 edge: dragDockEdge, visible: visible)
            win.setFrame(target, display: true)
            applyCursor(for: dragMask)
            onResizeChanged?(target)
            return
        }
        let m = WindowStageManager.barMargin
        let maxW = max(720, visible.width - m * 2)
        let maxH = max(420, visible.height - m * 2)

        var newW = dragStartFrame.width
        var newH = dragStartFrame.height
        var newX = dragStartFrame.origin.x
        var newY = dragStartFrame.origin.y

        if dragDockEdge.isVertical {
            if dragMask.contains(.left) && dragDockEdge == .right {
                newW = clamp(dragStartFrame.width - dx, StageBarMetrics.verticalWidthRange)
            } else if dragMask.contains(.right) && dragDockEdge == .left {
                newW = clamp(dragStartFrame.width + dx, StageBarMetrics.verticalWidthRange)
            }
            newX = dragDockEdge == .right ? (visible.maxX - newW - m) : (visible.minX + m)

            let minH = max(400, floor(maxH * (StageBarMetrics.verticalLengthPercentRange.lowerBound / 100.0)))
            if dragMask.contains(.top) {
                newH = clamp(dragStartFrame.height + dy * 2, minH...maxH)
            } else if dragMask.contains(.bottom) {
                newH = clamp(dragStartFrame.height - dy * 2, minH...maxH)
            }
            newY = floor(visible.midY - newH / 2)
        } else {
            if dragMask.contains(.bottom) && dragDockEdge == .top {
                newH = clamp(dragStartFrame.height - dy, StageBarMetrics.horizontalHeightRange)
            } else if dragMask.contains(.top) && dragDockEdge == .bottom {
                newH = clamp(dragStartFrame.height + dy, StageBarMetrics.horizontalHeightRange)
            }
            newY = dragDockEdge == .top ? (visible.maxY - newH - m) : (visible.minY + m)

            let minW = max(720, floor(maxW * (StageBarMetrics.horizontalLengthPercentRange.lowerBound / 100.0)))
            if dragMask.contains(.right) {
                newW = clamp(dragStartFrame.width + dx * 2, minW...maxW)
            } else if dragMask.contains(.left) {
                newW = clamp(dragStartFrame.width - dx * 2, minW...maxW)
            }
            newX = floor(visible.midX - newW / 2)
        }

        let targetFrame = CGRect(x: round(newX), y: round(newY), width: round(newW), height: round(newH))
        win.setFrame(targetFrame, display: true)
        applyCursor(for: dragMask)
        onResizeChanged?(targetFrame)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging, let win = window else { return }
        isDragging = false
        let finalFrame = win.frame
        dragMask = []
        let local = convert(event.locationInWindow, from: nil)
        let stillOver = bounds.contains(local) ? resizeMask(at: local) : []
        hoveredMask = stillOver
        if stillOver.isEmpty {
            NSCursor.arrow.set()
        } else {
            applyCursor(for: stillOver)
        }
        needsDisplay = true
        onResizeEnded?(finalFrame)
    }

    override func draw(_ dirtyRect: NSRect) {
        let mask = isDragging ? dragMask : hoveredMask
        guard !mask.isEmpty else { return }
        let base = accentColorProvider?() ?? NSColor.controlAccentColor
        base.withAlphaComponent(isDragging ? 0.92 : 0.68).setFill()

        if mask.contains(.left) {
            let h = min(44, max(20, bounds.height * 0.22))
            let rect = NSRect(x: 2.0, y: bounds.midY - h / 2, width: 3.0, height: h)
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
        if mask.contains(.right) {
            let h = min(44, max(20, bounds.height * 0.22))
            let rect = NSRect(x: bounds.width - 5.0, y: bounds.midY - h / 2, width: 3.0, height: h)
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
        if mask.contains(.top) {
            let w = min(44, max(20, bounds.width * 0.36))
            let rect = NSRect(x: bounds.midX - w / 2, y: bounds.height - 5.0, width: w, height: 3.0)
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
        if mask.contains(.bottom) {
            let w = min(44, max(20, bounds.width * 0.36))
            let rect = NSRect(x: bounds.midX - w / 2, y: 2.0, width: w, height: 3.0)
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private func resizeMask(at p: NSPoint) -> ResizeEdgeMask {
        let dockEdge = edgeProvider?() ?? .top
        if usesCapsule?() == true {
            return CapsuleGeometry.hit(p, bounds: bounds, vertical: dockEdge.isVertical)
        }
        let xBand: CGFloat = dockEdge.isVertical ? 7.5 : 9.0
        let yBand: CGFloat = dockEdge.isVertical ? 9.0 : 6.0
        let cornerBand: CGFloat = 15.0

        var mask: ResizeEdgeMask = []
        switch dockEdge {
        case .right:
            let onLeft = p.x <= xBand
            let onTop = p.y >= bounds.height - yBand
            let onBottom = p.y <= yBand
            if onLeft { mask.insert(.left) }
            if onTop { mask.insert(.top) }
            if onBottom { mask.insert(.bottom) }
            if !mask.isEmpty {
                if p.x <= cornerBand && (onTop || onBottom) { mask.insert(.left) }
                if onLeft && p.y >= bounds.height - cornerBand { mask.insert(.top) }
                if onLeft && p.y <= cornerBand { mask.insert(.bottom) }
            }
        case .left:
            let onRight = p.x >= bounds.width - xBand
            let onTop = p.y >= bounds.height - yBand
            let onBottom = p.y <= yBand
            if onRight { mask.insert(.right) }
            if onTop { mask.insert(.top) }
            if onBottom { mask.insert(.bottom) }
            if !mask.isEmpty {
                if p.x >= bounds.width - cornerBand && (onTop || onBottom) { mask.insert(.right) }
                if onRight && p.y >= bounds.height - cornerBand { mask.insert(.top) }
                if onRight && p.y <= cornerBand { mask.insert(.bottom) }
            }
        case .top:
            let onBottom = p.y <= yBand
            let onLeft = p.x <= xBand
            let onRight = p.x >= bounds.width - xBand
            if onBottom { mask.insert(.bottom) }
            if onLeft { mask.insert(.left) }
            if onRight { mask.insert(.right) }
            if !mask.isEmpty {
                if p.y <= cornerBand && (onLeft || onRight) { mask.insert(.bottom) }
                if onBottom && p.x <= cornerBand { mask.insert(.left) }
                if onBottom && p.x >= bounds.width - cornerBand { mask.insert(.right) }
            }
        case .bottom:
            let onTop = p.y >= bounds.height - yBand
            let onLeft = p.x <= xBand
            let onRight = p.x >= bounds.width - xBand
            if onTop { mask.insert(.top) }
            if onLeft { mask.insert(.left) }
            if onRight { mask.insert(.right) }
            if !mask.isEmpty {
                if p.y >= bounds.height - cornerBand && (onLeft || onRight) { mask.insert(.top) }
                if onTop && p.x <= cornerBand { mask.insert(.left) }
                if onTop && p.x >= bounds.width - cornerBand { mask.insert(.right) }
            }
        }
        return mask
    }

    private func updateHover(mask: ResizeEdgeMask) {
        guard mask != hoveredMask else {
            if !mask.isEmpty { applyCursor(for: mask) }
            return
        }
        let wasActive = !hoveredMask.isEmpty
        hoveredMask = mask
        if mask.isEmpty {
            if wasActive { NSCursor.arrow.set() }
        } else {
            applyCursor(for: mask)
        }
        needsDisplay = true
    }

    private func applyCursor(for mask: ResizeEdgeMask) {
        if #available(macOS 15.0, *) {
            if mask == [.top, .left] {
                NSCursor.frameResize(position: .topLeft, directions: .all).set()
                return
            }
            if mask == [.top, .right] {
                NSCursor.frameResize(position: .topRight, directions: .all).set()
                return
            }
            if mask == [.bottom, .left] {
                NSCursor.frameResize(position: .bottomLeft, directions: .all).set()
                return
            }
            if mask == [.bottom, .right] {
                NSCursor.frameResize(position: .bottomRight, directions: .all).set()
                return
            }
        }
        let hasH = mask.contains(.left) || mask.contains(.right)
        let hasV = mask.contains(.top) || mask.contains(.bottom)
        if hasH && !hasV {
            NSCursor.resizeLeftRight.set()
        } else if hasV && !hasH {
            NSCursor.resizeUpDown.set()
        } else if hasH {
            NSCursor.resizeLeftRight.set()
        }
    }

    private func clamp(_ value: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat {
        min(range.upperBound, max(range.lowerBound, value))
    }
}

private struct DockSizeHudView: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var stage: WindowStageManager
    @ObservedObject var themeStore: WorkstationThemeStore
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var palette: WorkstationPalette { themeStore.palette(for: scheme) }
    private var isVertical: Bool { model.stageBarEdge.isVertical }

    private var verticalWidthBinding: Binding<Double> {
        Binding(
            get: { Double(stage.barMetrics.verticalWidth) },
            set: { model.setDockVerticalWidth(CGFloat($0)) }
        )
    }

    private var verticalLengthBinding: Binding<Double> {
        Binding(
            get: { Double(StageBarMetrics.savedVerticalLengthPercent()) },
            set: { model.setDockVerticalLengthPercent(CGFloat($0)) }
        )
    }

    private var horizontalHeightBinding: Binding<Double> {
        Binding(
            get: { Double(stage.barMetrics.horizontalHeight) },
            set: { model.setDockHorizontalHeight(CGFloat($0)) }
        )
    }

    private var horizontalLengthBinding: Binding<Double> {
        Binding(
            get: { Double(StageBarMetrics.savedHorizontalLengthPercent()) },
            set: { model.setDockHorizontalLengthPercent(CGFloat($0)) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("调节悬浮栏尺寸", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Button("重置") { model.resetDockDimensions() }
                    .buttonStyle(WorkstationButtonStyle(.quiet, compact: true))
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.muted)
                        .frame(width: 22, height: 22)
                        .background(palette.surface, in: Circle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 5) {
                ForEach(StageBarEdge.allCases) { edge in
                    let active = model.stageBarEdge == edge
                    Button { model.stageBarEdge = edge } label: {
                        HStack(spacing: 4) {
                            Image(systemName: edge.symbolName).font(.system(size: 10.5))
                            Text(edge.label).font(.system(size: 11, weight: active ? .semibold : .medium))
                        }
                        .foregroundStyle(active ? palette.accentText : palette.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5.5)
                        .background(active ? palette.accent : palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            if isVertical {
                hudSliderRow(
                    title: "左右栏宽度",
                    valueText: "\(Int(round(stage.barMetrics.verticalWidth))) px",
                    value: verticalWidthBinding,
                    range: Double(StageBarMetrics.verticalWidthRange.lowerBound)...Double(StageBarMetrics.verticalWidthRange.upperBound)
                )
                hudSliderRow(
                    title: "左右栏长度",
                    valueText: "\(Int(round(StageBarMetrics.savedVerticalLengthPercent())))%",
                    value: verticalLengthBinding,
                    range: Double(StageBarMetrics.verticalLengthPercentRange.lowerBound)...Double(StageBarMetrics.verticalLengthPercentRange.upperBound)
                )
            } else {
                hudSliderRow(
                    title: "上下栏高度",
                    valueText: "\(Int(round(stage.barMetrics.horizontalHeight))) px",
                    value: horizontalHeightBinding,
                    range: Double(StageBarMetrics.horizontalHeightRange.lowerBound)...Double(StageBarMetrics.horizontalHeightRange.upperBound)
                )
                hudSliderRow(
                    title: "上下栏长度",
                    valueText: "\(Int(round(StageBarMetrics.savedHorizontalLengthPercent())))%",
                    value: horizontalLengthBinding,
                    range: Double(StageBarMetrics.horizontalLengthPercentRange.lowerBound)...Double(StageBarMetrics.horizontalLengthPercentRange.upperBound)
                )
            }

            Text("提示：隐藏主窗口时，也可直接把鼠标移到悬浮栏内侧或两端边缘拖拽缩放。")
                .font(.system(size: 10.5))
                .foregroundStyle(palette.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 280)
        .background {
            ZStack {
                VisualEffectGlass(material: .hudWindow, blendingMode: .behindWindow)
                palette.sidebar.opacity(0.84)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.line, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .environment(\.workstationPalette, palette)
    }

    private func hudSliderRow(title: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.ink)
                Spacer()
                Text(valueText).font(.system(size: 11, design: .monospaced)).foregroundStyle(palette.accent)
            }
            Slider(value: value, in: range, step: 1)
                .tint(palette.accent)
        }
    }
}

@MainActor
private final class WorkstationCoordinator: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model: WorkstationModel
    var mainWindow: NSWindow!
    var stageBarPanel: StageBarPanel!
    private lazy var relayBoard = BoardController(model: model, anchor: { [weak self] in
        guard let self else { return nil }
        let dock = self.expanded && self.stageBarPanel.isVisible ? self.stageBarPanel.frame : nil
        let pointed = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        guard let screen = (dock == nil ? pointed : self.stageBarPanel.screen) ?? self.currentTargetScreen else { return nil }
        return BoardAnchor(edge: self.model.stageBarEdge, screen: screen.visibleFrame, dock: dock)
    }, blocked: { [weak self] in
        guard let self else { return true }
        return self.menuTrackingDepth > 0 || self.draggingEdge || self.actionPanel?.isVisible == true ||
            self.dockSizeHudPanel?.isVisible == true
    })
    private var timelinePanel: StageBarPanel?
    private var actionPanel: StageBarPanel?
    private var actionPage: DockPage?
    private var clickAwayMonitor: Any?
    private var otherAppMonitor: Any?
    private var mainBeforeDetach: (frame: CGRect, inspector: Bool)?
    private var arrivalPanel: NSPanel?
    private var arrivalDismissTask: Task<Void, Never>?
    var dockSizeHudPanel: StageBarPanel?
    var statusItem: NSStatusItem!
    private var isProgrammaticBarMove = false
    private var edgeSnapTask: Task<Void, Never>?
    private var edgeTimer: Timer?
    private var reveal = DockReveal()
    private var menuTrackingDepth = 0
    private var transition = 0
    private var draggingEdge = false
    private var expanded = false
    private var avoidImmediateReturn = false
    private var revealScreen: NSScreen?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(store: BridgeStore) {
        self.model = WorkstationModel(store: store)
        super.init()
    }

    func start() {
        NSApplication.shared.appearance = model.themeStore.appearance.nativeAppearance
        setupMainWindow()
        setupStageBarPanel()
        setupStatusItem()

        model.onToggleMainWindow = { [weak self] in self?.toggleMainWindow() }
        model.onShowMainWindow = { [weak self] in self?.showMainWindow() }
        model.onHideMainWindow = { [weak self] in self?.hideMainWindow() }
        model.onToggleStageBar = { [weak self] in self?.toggleStageBar() }
        model.onRaiseStageBar = { [weak self] in self?.raiseStageBar() }
        model.onStageBarEdgeChanged = { [weak self] edge in self?.animateStageBar(to: edge) }
        model.onDockGeometryChanged = { [weak self] in self?.applyLiveDockGeometry() }
        model.onToggleDockSizeHud = { [weak self] in self?.toggleDockSizeHud() }
        model.onHideTransientDock = { [weak self] in
            guard let self else { return }
            self.avoidImmediateReturn = true
            self.setExpanded(false)
        }
        model.onDockActions = { [weak self] page in
            guard let self else { return }
            if self.actionPage == page && self.actionPanel?.isVisible == true { self.dismissActions() }
            else { self.presentActions(page) }
        }
        model.onAutoHideChanged = { [weak self] in self?.configureReveal() }
        model.onDockStyleChanged = { [weak self] in
            guard let self else { return }
            self.dockSizeHudPanel?.orderOut(nil)
            self.applyLiveDockGeometry()
        }
        model.onToggleTimelinePanel = { [weak self] in self?.toggleTimelinePanel() }
        model.onNewPacket = { [weak self] message in self?.animateLetter(message) }
        model.onBoardHover = { [weak self] client, inside in self?.relayBoard.hover(client, inside: inside) }
        model.onShowBoard = { [weak self] client in
            guard let self else { return }
            self.dismissActions()
            self.dockSizeHudPanel?.orderOut(nil)
            self.relayBoard.show(client, manual: true)
        }
        model.onShowTour = { [weak self] in self?.relayBoard.showTour() }
        model.onDismissBoard = { [weak self] in self?.relayBoard.dismiss() }
        model.onBoardUpdate = { [weak self] changes in
            guard let self else { return }
            self.relayBoard.update(changes, reading: self.mainWindow.isKeyWindow ? self.model.selectedThreadID : nil)
        }
        model.onUpdateBadge = { [weak self] count in self?.updateStatusItemTitle(count: count) }
        model.activeScreenProvider = { [weak self] in self?.currentTargetScreen }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(self, selector: #selector(menuBegan), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuEnded), name: NSMenu.didEndTrackingNotification, object: nil)
        model.start()
        configureReveal()
        showMainWindow()
    }

    private var currentTargetScreen: NSScreen? {
        revealScreen ?? stageBarPanel?.screen ?? mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    @objc private func handleScreenParametersChanged() {
        relayBoard.dismiss()
        dismissActions()
        revealScreen = nil
        let screen = currentTargetScreen
        model.stageManager.updateMetrics(for: screen)
        if model.isStageBarVisible {
            animateStageBar(to: model.stageBarEdge, announce: false)
        } else {
            clampMainWindowInsideCanvas(animated: true)
        }
    }

    private func setupMainWindow() {
        let canvas = model.stageManager.stageCanvasFrame(edge: model.stageBarEdge, reserveBar: true)
        let width = model.autoHideDock ? canvas.width : min(1512, max(820, canvas.width * 0.945))
        let height = model.autoHideDock ? canvas.height : min(940, max(500, canvas.height * 0.935))
        let origin = CGPoint(x: canvas.midX - width / 2, y: canvas.midY - height / 2)

        let window = NSWindow(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "无语工作站"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.contentMinSize = NSSize(width: 820, height: 500)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let hosted = NSHostingView(rootView: BridgeView(model: model))
        hosted.safeAreaRegions = []
        hosted.sizingOptions = []
        window.contentView = hosted
        self.mainWindow = window
    }

    private func setupStageBarPanel() {
        let frame = dockFrame(edge: model.stageBarEdge, screen: NSScreen.main)
        let panel = StageBarPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.worksWhenModal = true
        panel.acceptsMouseMovedEvents = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.delegate = self

        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.autoresizingMask = [.width, .height]

        let hostingView = NSHostingView(rootView: StageBarView(model: model, stage: model.stageManager, themeStore: model.themeStore))
        hostingView.sizingOptions = []
        hostingView.frame = container.bounds
        hostingView.autoresizingMask = [.width, .height]
        container.addSubview(hostingView)

        let resizeOverlay = StageBarEdgeResizeOverlay(frame: container.bounds)
        resizeOverlay.usesCapsule = { [weak self] in self?.model.compactDock == true }
        resizeOverlay.resetCapsule = { [weak self] in
            guard let self else { return }
            CapsuleGeometry.reset(vertical: self.model.stageBarEdge.isVertical)
            self.applyLiveDockGeometry()
        }
        resizeOverlay.autoresizingMask = [.width, .height]
        resizeOverlay.edgeProvider = { [weak self] in self?.model.stageBarEdge ?? .top }
        resizeOverlay.accentColorProvider = { [weak self] in
            guard let self else { return NSColor.controlAccentColor }
            let isDark = (self.stageBarPanel?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) ?? .darkAqua) == .darkAqua
            let rgb = self.model.themeStore.effectiveRGB(for: isDark ? .dark : .light).accent
            return NSColor(calibratedRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        }
        resizeOverlay.onResizeBegan = { [weak self] in
            guard let self else { return }
            self.edgeSnapTask?.cancel()
            self.transition += 1
            self.dismissActions()
            self.relayBoard.dismiss()
            self.draggingEdge = true
            self.isProgrammaticBarMove = true
        }
        resizeOverlay.onResizeChanged = { [weak self] liveFrame in
            guard let self else { return }
            self.repositionDockSizeHud(near: liveFrame)
        }
        resizeOverlay.onResizeEnded = { [weak self] finalFrame in
            guard let self else { return }
            let screen = self.stageBarPanel.screen ?? self.currentTargetScreen
            let edge = self.model.stageBarEdge
            if self.model.compactDock, let screen {
                CapsuleGeometry.persist(finalFrame, edge: edge, visible: screen.visibleFrame)
                self.stageBarPanel.setFrame(self.dockFrame(edge: edge, screen: screen), display: true)
            } else {
                self.model.stageManager.saveResizedBarFrame(finalFrame, edge: edge, on: screen)
            }
            self.clampMainWindowInsideCanvas(animated: false)
            self.repositionDockSizeHud(near: self.stageBarPanel.frame)
            self.draggingEdge = false
            self.reveal.hold(until: self.now + 0.42)
            self.isProgrammaticBarMove = false
        }
        container.addSubview(resizeOverlay, positioned: .above, relativeTo: hostingView)

        panel.contentView = container
        panel.onContextClick = { [weak self] location in
            guard let self else { return }
            let size = self.stageBarPanel.frame.size
            let geo = CapsuleGeometry(size: size, vertical: self.model.stageBarEdge.isVertical)
            let pointer = CGPoint(x: location.x, y: size.height - location.y)
            if self.model.compactDock {
                for (index, client) in AgentDock.agents.enumerated() {
                    let center = geo.point(index + 1)
                    if hypot(center.x - pointer.x, center.y - pointer.y) <= geo.icon * 0.62 {
                        self.presentActions(.agent(client))
                        return
                    }
                }
            }
            self.presentActions(.home)
        }
        self.stageBarPanel = panel
        applyStageBarSizeLimits(for: model.stageBarEdge)
    }

    private func presentActions(_ page: DockPage) {
        relayBoard.dismiss()
        guard let screen = stageBarPanel.screen ?? currentTargetScreen else { return }
        if !model.isStageBarVisible { toggleStageBar() }
        if !expanded { setExpanded(true, animated: false) }
        let rows = DockCommand.commands(for: page, model: model)
        let height = DockPaletteLayout.height(rows, visible: screen.visibleFrame)
        let rect = DockPaletteLayout.frame(edge: model.stageBarEdge, bar: stageBarPanel.frame,
                                           height: height, visible: screen.visibleFrame)
        let panel = actionPanel ?? StageBarPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                                 backing: .buffered, defer: false)
        panel.title = "无语工作站悬浮菜单"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.worksWhenModal = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.acceptsMouseMovedEvents = true
        let isDark = stageBarPanel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let colors = model.themeStore.palette(for: isDark ? .dark : .light)
        let actions = DockActionsView(page: page, rows: rows, go: { [weak self] next in self?.presentActions(next) },
                                      close: { [weak self] in self?.dismissActions() })
            .environment(\.workstationPalette, colors)
        let host = NSHostingView(rootView: actions)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: rect.size)
        panel.contentView = host
        panel.setFrame(rect, display: true)
        actionPanel = panel
        actionPage = page
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        relayBoard.syncProgress()
        if clickAwayMonitor == nil {
            clickAwayMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self else { return event }
                if event.type == .keyDown {
                    if event.keyCode == 53 { self.dismissActions(); return nil }
                } else if event.window != self.actionPanel && event.window != self.stageBarPanel {
                    self.dismissActions()
                }
                return event
            }
            // Observe only the outside click needed to dismiss the non-activating
            // palette. No event contents or coordinates are retained.
            otherAppMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in self?.dismissActions() }
            }
        }
    }

    private func dismissActions() {
        guard actionPanel != nil else { return }
        actionPanel?.orderOut(nil)
        actionPanel = nil
        actionPage = nil
        if let clickAwayMonitor { NSEvent.removeMonitor(clickAwayMonitor); self.clickAwayMonitor = nil }
        if let otherAppMonitor { NSEvent.removeMonitor(otherAppMonitor); self.otherAppMonitor = nil }
        reveal.hold(until: now + 0.20)
        relayBoard.syncProgress()
    }

    private func dockFrame(edge: StageBarEdge, screen: NSScreen?) -> CGRect {
        guard model.compactDock, let screen = screen ?? NSScreen.main ?? NSScreen.screens.first else {
            return model.stageManager.stageBarFrame(edge: edge, on: screen)
        }
        return CapsuleGeometry.saved(edge: edge, visible: screen.visibleFrame, fallback: .forScreen(screen))
    }

    private func animateLetter(_ packet: Packet) {
        guard model.compactDock, model.isStageBarVisible, expanded, stageBarPanel.isVisible,
              !relayBoard.isVisible, !relayBoard.hasNotice,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              UserDefaults.standard.object(forKey: "workstation.hud.letters") as? Bool != false else { return }
        arrivalDismissTask?.cancel()
        arrivalPanel?.orderOut(nil)
        let dock = stageBarPanel.frame
        let edge = model.stageBarEdge
        let frame = DockFlight.panelFrame(dock: dock, edge: edge)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let host = NSHostingView(rootView: DockFlight(edge: edge, sender: packet.author == .user ? nil : packet.from,
                                                    receiver: packet.to, dockSize: dock.size))
        host.sizingOptions = []
        panel.contentView = host
        arrivalPanel = panel
        panel.orderFrontRegardless()
        arrivalDismissTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(1450)) } catch { return }
            self?.arrivalPanel?.orderOut(nil)
            self?.arrivalPanel = nil
        }
    }

    private func returnTimeline() {
        timelinePanel?.orderOut(nil)
        if let prior = mainBeforeDetach {
            if !mainWindow.styleMask.contains(.fullScreen) {
                mainWindow.setFrame(prior.frame, display: true)
            }
            model.navigation.showInspector = prior.inspector
            mainBeforeDetach = nil
        }
        model.navigation.panelVisible = false
        mainWindow.contentMinSize = NSSize(width: 820, height: 500)
        clampMainWindowInsideCanvas(animated: false)
    }

    private func toggleTimelinePanel() {
        if let panel = timelinePanel, panel.isVisible {
            returnTimeline()
            return
        }
        if timelinePanel == nil {
            let visible = currentTargetScreen?.visibleFrame ?? mainWindow.frame
            let width = min(650, max(430, visible.width * 0.39))
            let height = min(820, visible.height * 0.81)
            let inset = model.stageBarEdge == .right && model.isStageBarVisible ? stageBarPanel.frame.width + 20 : 16
            let panel = StageBarPanel(
                contentRect: CGRect(x: visible.maxX - width - inset, y: visible.midY - height / 2, width: width, height: height),
                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "无语工作站 · 时间线"
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isReleasedWhenClosed = false
            panel.level = .floating
            panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
            panel.minSize = NSSize(width: 350, height: 360)
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: DetachedTimeline(model: model, navigation: model.navigation, theme: model.themeStore))
            timelinePanel = panel
        }
        mainBeforeDetach = (mainWindow.frame, model.navigation.showInspector)
        let usable = model.stageManager.stageCanvasFrame(edge: model.stageBarEdge, on: currentTargetScreen, reserveBar: model.isStageBarVisible)
        if let panel = timelinePanel, usable.width >= 962, !mainWindow.styleMask.contains(.fullScreen) {
            let w = min(usable.width - 592, max(355, min(650, usable.width * 0.404)))
            let h = min(usable.height, max(530, mainWindow.frame.height))
            let y = floor(usable.midY - h / 2)
            model.navigation.showInspector = false
            mainWindow.contentMinSize = NSSize(width: 575, height: 500)
            mainWindow.setFrame(CGRect(x: usable.minX, y: y, width: usable.width - w - 12, height: h), display: true)
            panel.setFrame(CGRect(x: usable.maxX - w, y: y, width: w, height: h), display: true)
        }
        model.navigation.tab = .timeline
        model.navigation.panelVisible = true
        timelinePanel?.orderFrontRegardless()
    }

    private func toggleDockSizeHud() {
        relayBoard.dismiss()
        if model.compactDock { model.openSettings(); return }
        if let hud = dockSizeHudPanel, hud.isVisible {
            hud.orderOut(nil)
            return
        }
        if !model.isStageBarVisible { toggleStageBar() }
        if !expanded { setExpanded(true, animated: false) }
        let hud = dockSizeHudPanel ?? makeDockSizeHudPanel()
        repositionDockSizeHud(near: stageBarPanel.frame)
        hud.orderFrontRegardless()
    }

    private func makeDockSizeHudPanel() -> StageBarPanel {
        let panel = StageBarPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 222),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.worksWhenModal = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        let hosting = NSHostingView(rootView: DockSizeHudView(
            model: model,
            stage: model.stageManager,
            themeStore: model.themeStore,
            onClose: { [weak self] in self?.dockSizeHudPanel?.orderOut(nil) }
        ))
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        self.dockSizeHudPanel = panel
        return panel
    }

    private func repositionDockSizeHud(near barFrame: CGRect) {
        guard let hud = dockSizeHudPanel else { return }
        let screen = stageBarPanel.screen ?? currentTargetScreen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1920, height: 1050)
        if let hosting = hud.contentView {
            let fit = hosting.fittingSize
            if fit.width > 100 && fit.height > 100 {
                hud.setContentSize(fit)
            }
        }
        let hudSize = hud.frame.size
        let gap: CGFloat = 10
        var origin: CGPoint
        switch model.stageBarEdge {
        case .right:
            origin = CGPoint(x: barFrame.minX - hudSize.width - gap, y: barFrame.midY - hudSize.height / 2)
        case .left:
            origin = CGPoint(x: barFrame.maxX + gap, y: barFrame.midY - hudSize.height / 2)
        case .top:
            origin = CGPoint(x: barFrame.midX - hudSize.width / 2, y: barFrame.minY - hudSize.height - gap)
        case .bottom:
            origin = CGPoint(x: barFrame.midX - hudSize.width / 2, y: barFrame.maxY + gap)
        }
        origin.x = min(visible.maxX - hudSize.width - 8, max(visible.minX + 8, origin.x))
        origin.y = min(visible.maxY - hudSize.height - 8, max(visible.minY + 8, origin.y))
        hud.setFrameOrigin(origin)
    }

    private func applyStageBarSizeLimits(for edge: StageBarEdge) {
        stageBarPanel.minSize = NSSize(width: 1, height: 1)
        stageBarPanel.maxSize = NSSize(width: 10000, height: 10000)
        if model.compactDock {
            let horizontal = !edge.isVertical
            let breadth = CapsuleGeometry.breadthRange(edge.isVertical)
            let extent = CapsuleGeometry.extentRange(edge.isVertical, visible: currentTargetScreen?.visibleFrame ?? mainWindow.frame)
            stageBarPanel.minSize = NSSize(width: horizontal ? extent.lowerBound : breadth.lowerBound, height: horizontal ? breadth.lowerBound : extent.lowerBound)
            stageBarPanel.maxSize = NSSize(width: horizontal ? extent.upperBound : breadth.upperBound, height: horizontal ? breadth.upperBound : extent.upperBound)
            return
        }
        let visible = (currentTargetScreen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1920, height: 1050)
        if edge.isVertical {
            stageBarPanel.minSize = NSSize(width: StageBarMetrics.verticalWidthRange.lowerBound, height: 400)
            stageBarPanel.maxSize = NSSize(width: StageBarMetrics.verticalWidthRange.upperBound, height: visible.height - 12)
        } else {
            stageBarPanel.minSize = NSSize(width: 720, height: StageBarMetrics.horizontalHeightRange.lowerBound)
            stageBarPanel.maxSize = NSSize(width: visible.width - 12, height: StageBarMetrics.horizontalHeightRange.upperBound)
        }
    }

    func applyLiveDockGeometry() {
        relayBoard.dismiss()
        guard model.isStageBarVisible else { return }
        if model.autoHideDock && !expanded {
            setExpanded(true, animated: false)
        }
        reveal.hold(until: now + 1.1)
        isProgrammaticBarMove = true
        let screen = currentTargetScreen
        applyStageBarSizeLimits(for: model.stageBarEdge)
        let targetFrame = dockFrame(edge: model.stageBarEdge, screen: screen)
        stageBarPanel.setFrame(targetFrame, display: true)
        clampMainWindowInsideCanvas(animated: false)
        if dockSizeHudPanel?.isVisible == true {
            repositionDockSizeHud(near: targetFrame)
        }
        isProgrammaticBarMove = false
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "square.grid.2x2.fill", accessibilityDescription: "无语工作站") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "无语"
            }
            button.imagePosition = .imageLeading
        }
        item.menu = buildStatusMenu()
        self.statusItem = item
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        addItem(menu, "展开 / 隐藏工作台面板", #selector(toggleMainWindowAction), key: "\\")
        addItem(menu, "显示 / 收起悬浮切换栏", #selector(toggleStageBarAction), key: "")
        addItem(menu, "切换边缘自动隐藏 / 常驻", #selector(toggleAutoHide), key: "")
        addItem(menu, "打开 / 收回接力看板", #selector(showRelayBoard), key: "")
        addItem(menu, "打开悬浮栏菜单", #selector(showDockActions), key: "")
        addItem(menu, "打开 / 收回独立时间线", #selector(toggleTimelineAction), key: "")
        addItem(menu, "切换头像胶囊 / 完整工具栏", #selector(toggleDockStyleAction), key: "")

        let dockItem = NSMenuItem(title: "悬浮栏停靠方向", action: nil, keyEquivalent: "")
        let dockMenu = NSMenu(title: "悬浮栏停靠方向")
        addItem(dockMenu, "顶部", #selector(dockTop), key: "")
        addItem(dockMenu, "底部", #selector(dockBottom), key: "")
        addItem(dockMenu, "左侧", #selector(dockLeft), key: "")
        addItem(dockMenu, "右侧", #selector(dockRight), key: "")
        dockMenu.addItem(.separator())
        addItem(dockMenu, "悬浮滑块调节宽/长…", #selector(toggleDockSizeHudAction), key: "")
        dockItem.submenu = dockMenu
        menu.addItem(dockItem)

        menu.addItem(.separator())
        addItem(menu, "切到 Codex", #selector(focusCodex), key: "1")
        addItem(menu, "切到 Antigravity", #selector(focusAntigravity), key: "2")
        addItem(menu, "切到 Gemini", #selector(focusGemini), key: "3")
        addItem(menu, "切到 Claude", #selector(focusClaude), key: "4")
        addItem(menu, "切到 DeepSeek Harness", #selector(focusDSH), key: "5")
        menu.addItem(.separator())
        addItem(menu, "双拼：Codex | Antigravity", #selector(splitCodexAGY), key: "")
        addItem(menu, "双拼：Codex | Gemini", #selector(splitCodexGemini), key: "")
        addItem(menu, "三端 1+2：Codex + AGY + Gemini", #selector(splitThreeAGYGem), key: "")
        menu.addItem(.separator())
        addItem(menu, "新建协作 / Workflow…", #selector(newWorkflowAction), key: "n")
        addItem(menu, "新建协作…", #selector(newRelayAction), key: "")
        addItem(menu, "设置与配色…", #selector(showSettingsAction), key: ",")
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出无语工作站", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    private func addItem(_ menu: NSMenu, _ title: String, _ action: Selector, key: String) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }

    private func updateStatusItemTitle(count: Int) {
        statusItem.button?.title = count > 0 ? " \(count)" : ""
    }

    @objc private func menuBegan() { menuTrackingDepth += 1 }
    @objc private func menuEnded() {
        menuTrackingDepth = max(0, menuTrackingDepth - 1)
        reveal.hold(until: now + 0.25)
    }
    @objc private func toggleAutoHide() { model.autoHideDock.toggle() }

    private func configureReveal() {
        relayBoard.dismiss()
        edgeTimer?.invalidate()
        edgeTimer = nil
        reveal = DockReveal()
        avoidImmediateReturn = false
        guard model.isStageBarVisible else { setExpanded(false, animated: false); return }
        if model.autoHideDock {
            setExpanded(false, animated: false)
            let timer = Timer(timeInterval: 0.055, target: self, selector: #selector(checkEdge), userInfo: nil, repeats: true)
            timer.tolerance = 0.012
            RunLoop.main.add(timer, forMode: .common)
            edgeTimer = timer
            if mainWindow.isVisible, mainBeforeDetach == nil, !mainWindow.styleMask.contains(.fullScreen),
               let screen = mainWindow.screen {
                mainWindow.setFrame(screen.visibleFrame, display: true)
            }
        } else {
            setExpanded(true)
            clampMainWindowInsideCanvas(animated: true)
        }
    }

    @objc private func checkEdge() {
        guard model.autoHideDock, model.isStageBarVisible, !draggingEdge, !isProgrammaticBarMove,
              actionPanel?.isVisible != true, !(expanded && relayBoard.isVisible && !relayBoard.compact) else { return }
        let point = NSEvent.mouseLocation
        let screen = expanded ? currentTargetScreen : (NSScreen.screens.first { $0.frame.contains(point) } ?? currentTargetScreen)
        guard let screen else { return }
        let edge = model.stageBarEdge
        if avoidImmediateReturn {
            if DockReveal.nearEdge(point, edge: edge, visible: screen.visibleFrame) { return }
            avoidImmediateReturn = false
        }
        let action = reveal.update(time: now, visible: screen.visibleFrame, edge: edge,
                                   frame: stageBarPanel.frame, mouse: point, shown: expanded,
                                   busy: menuTrackingDepth > 0 || dockSizeHudPanel?.isVisible == true || NSEvent.pressedMouseButtons != 0)
        switch action {
        case .show: revealScreen = screen; setExpanded(true)
        case .hide: setExpanded(false)
        case .none: break
        }
    }

    private func setExpanded(_ show: Bool, animated: Bool = true) {
        if show && !model.isStageBarVisible { return }
        if show || relayBoard.pinned { relayBoard.clearNotice() } else { relayBoard.dismiss() }
        transition += 1
        let serial = transition
        isProgrammaticBarMove = true
        edgeSnapTask?.cancel()
        let edge = model.stageBarEdge
        let screen = currentTargetScreen
        applyStageBarSizeLimits(for: edge)
        let target = dockFrame(edge: edge, screen: screen)
        let tucked = DockReveal.tucked(target, edge: edge)
        let visibleBefore = stageBarPanel.isVisible
        let animate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && (show || visibleBefore)
        expanded = show
        if !show {
            dismissActions()
            arrivalDismissTask?.cancel()
            arrivalPanel?.orderOut(nil)
            arrivalPanel = nil
        }
        if show && !visibleBefore {
            stageBarPanel.setFrame(animate ? tucked : target, display: true)
            stageBarPanel.alphaValue = animate ? 0 : 1
        }
        stageBarPanel.ignoresMouseEvents = !show
        if show { stageBarPanel.orderFrontRegardless() }
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, self.transition == serial else { return }
            if !show {
                self.stageBarPanel.orderOut(nil)
                self.revealScreen = nil
            }
            self.stageBarPanel.setFrame(target, display: show)
            self.stageBarPanel.alphaValue = 1
            self.isProgrammaticBarMove = false
            self.relayBoard.reposition()
        }
        guard animate else { finish(); return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = show ? 0.19 : 0.155
            ctx.timingFunction = CAMediaTimingFunction(name: show ? .easeOut : .easeIn)
            stageBarPanel.animator().setFrame(show ? target : tucked, display: true)
            stageBarPanel.animator().alphaValue = show ? 1 : 0
        } completionHandler: {
            Task { @MainActor in finish() }
        }
    }

    func animateStageBar(to edge: StageBarEdge, announce: Bool = true) {
        relayBoard.dismiss()
        guard model.isStageBarVisible, !draggingEdge else { return }
        dismissActions()
        if !model.autoHideDock || expanded || announce {
            if model.autoHideDock { reveal.hold(until: now + 1.0) }
            setExpanded(true)
            if dockSizeHudPanel?.isVisible == true { repositionDockSizeHud(near: dockFrame(edge: edge, screen: currentTargetScreen)) }
        }
        clampMainWindowInsideCanvas(animated: true)
        if announce { model.showBanner("悬浮栏已停靠到屏幕\(edge.label)") }
    }

    func raiseStageBar() {
        guard model.isStageBarVisible && expanded else { return }
        stageBarPanel.orderFrontRegardless()
    }

    func toggleStageBar() {
        dockSizeHudPanel?.orderOut(nil)
        model.isStageBarVisible.toggle()
        configureReveal()
        if model.autoHideDock && model.isStageBarVisible {
            reveal.hold(until: now + 1)
            setExpanded(true)
        }
    }

    func showMainWindow() {
        if model.autoHideDock, !mainWindow.isVisible, mainBeforeDetach == nil, !mainWindow.styleMask.contains(.fullScreen),
           let screen = currentTargetScreen { mainWindow.setFrame(screen.visibleFrame, display: false) }
        clampMainWindowInsideCanvas(animated: false, onlyIfVisible: false)
        if !mainWindow.isVisible {
            mainWindow.alphaValue = 0
            mainWindow.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                mainWindow.animator().alphaValue = 1
            }
        } else {
            mainWindow.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate()
        }
        model.isMainWindowVisible = true
        raiseStageBar()
    }

    private func clampMainWindowInsideCanvas(animated: Bool, onlyIfVisible: Bool = true) {
        guard model.isStageBarVisible, (!onlyIfVisible || mainWindow.isVisible) else { return }
        let canvas = model.stageManager.stageCanvasFrame(edge: model.stageBarEdge, on: currentTargetScreen, reserveBar: true)
        var frame = mainWindow.frame
        var changed = false

        if frame.width > canvas.width { frame.size.width = canvas.width; changed = true }
        if frame.height > canvas.height { frame.size.height = canvas.height; changed = true }
        if frame.maxY > canvas.maxY { frame.origin.y = canvas.maxY - frame.size.height; changed = true }
        if frame.minY < canvas.minY { frame.origin.y = canvas.minY; changed = true }
        if frame.minX < canvas.minX { frame.origin.x = canvas.minX; changed = true }
        if frame.maxX > canvas.maxX { frame.origin.x = canvas.maxX - frame.size.width; changed = true }

        guard changed else { return }
        if animated && mainWindow.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.24
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                mainWindow.animator().setFrame(frame, display: true)
            }
        } else {
            mainWindow.setFrame(frame, display: true)
        }
    }

    func hideMainWindow() {
        guard mainWindow.isVisible else {
            model.isMainWindowVisible = false
            return
        }
        model.isMainWindowVisible = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            mainWindow.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.model.isMainWindowVisible else { return }
                self.mainWindow.orderOut(nil)
                self.mainWindow.alphaValue = 1
            }
        }
    }

    func toggleMainWindow() {
        relayBoard.dismiss()
        if mainWindow.isVisible && model.isMainWindowVisible { hideMainWindow() } else { showMainWindow() }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win == stageBarPanel || win == mainWindow else { return }
        let targetScreen = win.screen ?? currentTargetScreen
        model.stageManager.updateMetrics(for: targetScreen)
        if model.isStageBarVisible, win == mainWindow, !isProgrammaticBarMove {
            animateStageBar(to: model.stageBarEdge, announce: false)
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win == stageBarPanel, !isProgrammaticBarMove, !model.compactDock else { return }
        model.stageManager.saveResizedBarFrame(win.frame, edge: model.stageBarEdge, on: win.screen ?? currentTargetScreen)
        animateStageBar(to: model.stageBarEdge, announce: false)
    }

    func windowDidMove(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win == stageBarPanel, !isProgrammaticBarMove else { return }
        relayBoard.dismiss()
        edgeSnapTask?.cancel()
        edgeSnapTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard let self, !Task.isCancelled, !self.isProgrammaticBarMove else { return }
            if let snapped = self.model.stageManager.detectSnapEdge(
                for: self.stageBarPanel.frame,
                on: self.stageBarPanel.screen,
                currentEdge: self.model.stageBarEdge
            ) {
                self.model.stageBarEdge = snapped
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender == mainWindow { hideMainWindow(); return false }
        if sender == timelinePanel { returnTimeline(); return false }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = Array(model.team.live.keys)
        guard !running.isEmpty || model.codexRunner.isRunning else { return .terminateNow }
        model.team.stopAll()
        model.codexRunner.cancel()
        Task { @MainActor in
            for id in running { await self.model.team.waitUntilIdle(id) }
            for _ in 0..<40 where self.model.codexRunner.isRunning {
                try? await Task.sleep(for: .milliseconds(100))
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "wuyu" }) else { return }
        showMainWindow()
        model.readTranscript(url)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !model.isStageBarVisible { toggleStageBar() }
        showMainWindow()
        return true
    }

    @objc func toggleMainWindowAction() { toggleMainWindow() }
    @objc func showDockActions() { presentActions(.home) }
    @objc func showRelayBoard() { model.onShowBoard?(nil) }
    @objc func toggleStageBarAction() { toggleStageBar() }
    @objc func toggleDockSizeHudAction() { toggleDockSizeHud() }
    @objc func toggleTimelineAction() { toggleTimelinePanel() }
    @objc func toggleDockStyleAction() { model.compactDock.toggle() }
    @objc func openTranscriptAction() { model.openTranscript() }
    @objc func showExampleAction() { model.toggleExample(); showMainWindow() }
    @objc func dockTop() { model.stageBarEdge = .top }
    @objc func dockBottom() { model.stageBarEdge = .bottom }
    @objc func dockLeft() { model.stageBarEdge = .left }
    @objc func dockRight() { model.stageBarEdge = .right }
    @objc func focusCodex() { model.focusTab(.codex) }
    @objc func focusAntigravity() { model.focusTab(.antigravity) }
    @objc func focusGemini() { model.focusTab(.gemini) }
    @objc func focusClaude() { model.focusTab(.claude) }
    @objc func focusDSH() { model.focusTab(.dsh) }
    @objc func splitCodexAGY() { model.applySplit(.codex, .antigravity) }
    @objc func splitCodexGemini() { model.applySplit(.codex, .gemini) }
    @objc func splitThreeAGYGem() { model.applyThreeSplit(.codex, .antigravity, .gemini) }
    @objc func newWorkflowAction() { model.openCompose(.implementReviewFix) }
    @objc func newRelayAction() { model.openRelay() }
    @objc func showSettingsAction() { model.openSettings() }
}

@MainActor
private func makeBridgeMenu(coordinator: WorkstationCoordinator) -> NSMenu {
    let menu = NSMenu()
    let appItem = NSMenuItem(title: "无语工作站", action: nil, keyEquivalent: "")
    let appMenu = NSMenu(title: "无语工作站")
    let settings = NSMenuItem(title: "设置与配色…", action: #selector(WorkstationCoordinator.showSettingsAction), keyEquivalent: ",")
    settings.target = coordinator
    appMenu.addItem(settings)
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "退出无语工作站", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    menu.addItem(appItem)

    let editItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
    let editMenu = NSMenu(title: "编辑")
    editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = editMenu
    menu.addItem(editItem)

    let stageItem = NSMenuItem(title: "调度", action: nil, keyEquivalent: "")
    let stageMenu = NSMenu(title: "调度")
    let togglePanel = NSMenuItem(title: "展开 / 隐藏工作台", action: #selector(WorkstationCoordinator.toggleMainWindowAction), keyEquivalent: "\\")
    togglePanel.target = coordinator
    stageMenu.addItem(togglePanel)
    let actionPalette = NSMenuItem(title: "打开悬浮栏菜单", action: #selector(WorkstationCoordinator.showDockActions), keyEquivalent: "m")
    actionPalette.keyEquivalentModifierMask = [.command, .option, .shift]
    actionPalette.target = coordinator
    stageMenu.addItem(actionPalette)
    let board = NSMenuItem(title: "打开 / 收回接力看板", action: #selector(WorkstationCoordinator.showRelayBoard), keyEquivalent: "b")
    board.keyEquivalentModifierMask = [.command, .option]
    board.target = coordinator
    stageMenu.addItem(board)
    let relay = NSMenuItem(title: "新建协作…", action: #selector(WorkstationCoordinator.newRelayAction), keyEquivalent: "n")
    relay.keyEquivalentModifierMask = [.command, .shift]
    relay.target = coordinator
    stageMenu.addItem(relay)
    let transcript = NSMenuItem(title: "打开本地会话记录…", action: #selector(WorkstationCoordinator.openTranscriptAction), keyEquivalent: "o")
    transcript.target = coordinator
    stageMenu.addItem(transcript)
    let timeline = NSMenuItem(title: "独立时间线", action: #selector(WorkstationCoordinator.toggleTimelineAction), keyEquivalent: "t")
    timeline.keyEquivalentModifierMask = [.command, .option]
    timeline.target = coordinator
    stageMenu.addItem(timeline)
    let demo = NSMenuItem(title: "进入或退出时间线示例", action: #selector(WorkstationCoordinator.showExampleAction), keyEquivalent: "")
    demo.target = coordinator
    stageMenu.addItem(demo)
    let c1 = NSMenuItem(title: "切到 Codex", action: #selector(WorkstationCoordinator.focusCodex), keyEquivalent: "1"); c1.target = coordinator; stageMenu.addItem(c1)
    let c2 = NSMenuItem(title: "切到 Antigravity", action: #selector(WorkstationCoordinator.focusAntigravity), keyEquivalent: "2"); c2.target = coordinator; stageMenu.addItem(c2)
    let c3 = NSMenuItem(title: "切到 Gemini", action: #selector(WorkstationCoordinator.focusGemini), keyEquivalent: "3"); c3.target = coordinator; stageMenu.addItem(c3)
    let c4 = NSMenuItem(title: "切到 Claude", action: #selector(WorkstationCoordinator.focusClaude), keyEquivalent: "4"); c4.target = coordinator; stageMenu.addItem(c4)
    let c5 = NSMenuItem(title: "切到 DeepSeek Harness", action: #selector(WorkstationCoordinator.focusDSH), keyEquivalent: "5")
    c5.target = coordinator
    stageMenu.addItem(c5)
    stageItem.submenu = stageMenu
    menu.addItem(stageItem)

    let windowItem = NSMenuItem(title: "窗口", action: nil, keyEquivalent: "")
    let windowMenu = NSMenu(title: "窗口")
    windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    windowItem.submenu = windowMenu
    menu.addItem(windowItem)

    return menu
}

@MainActor
func runBridgeUI(store: BridgeStore) {
    let app = NSApplication.shared
    let coordinator = WorkstationCoordinator(store: store)
    app.delegate = coordinator
    app.setActivationPolicy(.regular)
    app.mainMenu = makeBridgeMenu(coordinator: coordinator)
    coordinator.start()
    withExtendedLifetime(coordinator) {
        app.run()
    }
}
