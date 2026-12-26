import AppKit
import SwiftUI

/// Drives the actual coordinator through a private store. This simulator never
/// launches an agent or writes into the user's workstation.
private actor BoardWorkers: AgentTransport {
    var calls: [AgentWork] = []
    func history() -> [AgentWork] { calls }
    func perform(_ work: AgentWork, progress: @escaping @Sendable (AgentProgress) -> Void) async throws -> AgentAnswer {
        calls.append(work)
        progress(.accepted)
        let client = work.client
        let initial = calls.count == 1
        try await Task.sleep(for: .milliseconds(client == .gemini ? 2_200 : 110))
        let result: String
        if initial {
            result = "按 PDF 页序定位。\nWUYU {\"action\":\"parallel\",\"jobs\":[{\"to\":\"antigravity\",\"task\":\"核对封面\"},{\"to\":\"gemini\",\"task\":\"检验跨页跳转\"}]}"
        } else if client == .gemini {
            result = "跨页批注应使用两个链接。\nWUYU {\"action\":\"finish\"}"
        } else if client == .antigravity {
            result = "封面不印页码。\nWUYU {\"action\":\"finish\"}"
        } else { result = "合并两份复核，保留印刷页码，按 PDF 页序定位。\nWUYU {\"action\":\"finish\"}" }
        var summary = RunSummary()
        summary.reportedTokens = initial ? 1220 : 463
        return AgentAnswer(text: result, runtime: work.plan.runtime(for: client), summary: summary)
    }
}

extension WindowProbe {
    static func waitFor(_ condition: () -> Bool, _ message: String, seconds: Double = 8) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { settle(0.03) }
        precondition(condition(), message)
    }

    static func exerciseBoard() throws {
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: BoardPreferences.sound)
        precondition(!BoardPreferences.enabled(BoardPreferences.titles))
        defaults.set(BoardPreferences.Trigger.option.rawValue, forKey: BoardPreferences.hover)
        precondition(!BoardPreferences.allowsHover(option: false) && BoardPreferences.allowsHover(option: true))
        defaults.set(BoardPreferences.Trigger.manual.rawValue, forKey: BoardPreferences.hover)
        precondition(!BoardPreferences.allowsHover(option: true))
        defaults.removeObject(forKey: BoardPreferences.hover)
        let store = BridgeStore(directory: scratch.appendingPathComponent("board"))
        let workers = BoardWorkers()
        let model = WorkstationModel(store: store, transport: workers)
        model.themeStore.selectPreset(.default)
        model.themeStore.appearance = .dark
        var changes: [BoardNotice] = []
        var shown = 0
        model.onShowMainWindow = { shown += 1 }
        model.onBoardUpdate = { changes += $0 }
        model.refresh(initial: true)
        let area = CGRect(x: -12000, y: -12000, width: 1200, height: 800)
        let bar = CGRect(x: area.maxX-86, y: area.midY-194, width: 80, height: 388)
        let spot = BoardAnchor(edge: .right, screen: area, dock: bar)
        var cursor = CGPoint(x: bar.midX, y: bar.midY)
        let hud = BoardController(model: model, anchor: { spot }, blocked: { false }, pointer: { cursor })
        defer { hud.dismiss() }
        model.onDismissBoard = { [weak hud] in hud?.dismiss() }
        hud.hover(.codex, inside: true)
        settle(0.10)
        hud.hover(.codex, inside: false)
        settle(0.42)
        precondition(!hud.isVisible, "moving across a portrait should not flash the board")
        hud.hover(nil, inside: true)
        waitFor({ hud.isVisible }, "dwell opens panel")
        let panel = NSApplication.shared.windows.first { $0.title == "无语工作站接力看板" && $0.isVisible }!
        precondition(area.contains(panel.frame) && !bar.intersects(panel.frame))
        cursor = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        hud.hover(nil, inside: false)
        settle(0.6)
        precondition(hud.isVisible, "travel from capsule to panel")
        cursor = .zero
        waitFor({ !hud.isVisible }, "leave closes transient panel")
        print("PASS · offscreen AppKit hover, departure, privacy defaults and manual control")

        // Real UI callbacks, native panel and store, simulated responses only.
        var plan = RelayPlan(mode: .parallel, maxTurns: 4)
        plan.models[Client.antigravity.rawValue] = "gemini-4-neon-xhigh"
        try model.startRelay(RelayDraft(title: "论文批注 · 核对跨页跳转", body: "只核对页码。", workspace: nil, plan: plan), existing: nil)
        waitFor({ model.board.items.first?.returned == 1 }, "one reviewer arrived")
        let ticket = model.board.items[0]
        precondition(model.board.pending == 1 && model.team.live.count == 2 && changes.isEmpty)
        let branch = ticket.branches[0].target!
        let initial = BoardTarget(ticket.fork!, in: ticket.id)
        let pending = ReviewPair(initial, tree: model.tree)!
        precondition(pending.lanes.map(\.phase) == [.done, .working])
        let scene = makeWindow(HStack(spacing: 10) {
            RelayBoardView(model: model, state: BoardPresentation(pinned: true), close: {}).frame(width: 392, height: 487)
            AgentDock(model: model, stage: model.stageManager, vertical: true).frame(width: 76, height: 406)
        }.padding(20).background(Color(red: 0.085, green: 0.094, blue: 0.137)), 518, 527)
        try render(scene, "board-running")
        precondition(model.board.items[0].returned == 1)
        scene.orderOut(nil)
        waitFor({ model.team.live.isEmpty }, "reviewers handed back to lead")
        precondition(changes.count == 1 && changes[0].kind == .finished)
        precondition(model.board.activity(for: nil).tokens == 2_609)
        let pair = ReviewPair(initial, tree: model.tree)!
        precondition(pair.lanes.map(\.phase) == [.done, .done] && pair.fork.id == pending.fork.id)
        hud.update(changes, reading: nil)
        precondition(hud.hasNotice)
        let alert = NSApplication.shared.windows.first { $0.title == "无语工作站接力提醒" && $0.isVisible }!
        try render(alert, "board-complete")
        precondition(!alert.isKeyWindow)
        model.refresh()
        model.refresh(initial: true)
        precondition(changes.count == 1, "no historical or duplicate alerts")
        hud.update([], reading: ticket.id)
        precondition(!hud.hasNotice)
        model.statusScope = .active
        model.searchQuery = "不匹配"
        model.locateOnBoard(branch)
        precondition(model.selectedThreadID == branch.threadID && model.navigation.highlighted == branch.packetID)
        precondition(shown == 1 && model.searchQuery.isEmpty)
        model.compareReviews(initial)
        guard case .comparison(let viewed) = model.sheet, viewed == initial else { fatalError("wrong review") }
        model.toggleExcerpt(branch.packetID)
        let compare = makeWindow(ReviewComparisonView(model: model, target: initial)
            .environment(\.workstationPalette, model.themeStore.palette(for: .dark)), 844, 424)
        try render(compare, "board-compare")
        compare.orderOut(nil)
        model.reviewExcerpts()
        guard case .excerpts(let quotes) = model.sheet else { fatalError("cannot review from comparison") }
        precondition(quotes.count == 1 && quotes.first?.author == "Gemini ①")
        model.sheet = nil
        let other = try store.send(from: .codex, to: .antigravity, subject: "PRIVATE", body: "第二个项目",
                                   workspacePath: "/PRIVATE", attachedFiles: ["/private_attachment"], author: .user)
        model.refresh()
        model.toggleExcerpt(other.id)
        let before = try store.list().count
        model.reviewExcerpts()
        guard case .excerpts(var picked) = model.sheet else { fatalError("missing selection sheet") }
        precondition(picked.count == 2 && picked.first?.id == branch.packetID)
        picked[1].text = "只交接编辑后的段落"
        let edited = try RelayExcerpt.assemble(goal: "汇总", excerpts: picked)
        let draft = RelayDraft(title: "独立交接", body: edited, workspace: nil, plan: RelayPlan(participants: [.codex,.antigravity]))
        model.sheet = nil
        let after = try store.list().count
        precondition(after == before, "opening and cancelling review never writes")
        model.launchText = "已有草稿"
        model.reviewExcerpts()
        try model.startExcerpts(draft)
        precondition(model.excerptIDs.isEmpty && model.launchText == "已有草稿")
        precondition(model.selectedThread?.root.body == edited && model.selectedThread?.workspacePath == nil)
        waitFor({ model.team.live.isEmpty }, "new team finished")
        var checked = false
        Task { @MainActor in
            let all = await workers.history()
            precondition(all.count == 6)
            for work in all.suffix(2) {
                precondition(work.prompt.contains("只交接编辑后的段落") && work.prompt.contains("封面不印页码"))
                precondition(!work.prompt.contains("PRIVATE") && !work.prompt.contains("第二个项目"))
                precondition(!work.prompt.contains("只核对页码") && !work.prompt.contains("跨页批注应使用两个链接"))
                precondition(work.workspace == nil && !work.plan.includeFiles && work.plan.access == .conversation)
            }
            checked = true
        }
        waitFor({ checked }, "isolated prompts")
        model.toggleExcerpt(other.id)
        model.reviewExcerpts()
        try store.deleteThread(other.id)
        do { try model.startExcerpts(draft); fatalError("stale selection launched") } catch is BridgeError {}
        model.sheet = nil
        model.refresh()
        precondition(model.excerptIDs.isEmpty)
        let count = try store.list().count
        let tour = RelayTour().stages[1]
        model.present(tour)
        model.toggleExcerpt(tour.initialID)
        precondition(model.excerptIDs.isEmpty && model.displayedBoard.items.count == 1)
        let dest = model.displayedBoard.items[0].branches[0].target!
        model.locateOnBoard(dest, tour: true)
        precondition(model.isReadOnly && model.navigation.jump?.id == dest.packetID)
        model.toggleExample()
        let endCount = try store.list().count
        precondition(count == endCount, "tour never enters storage")
        print("PASS · six simulated turns, one join notice, exact navigation, excerpt isolation, stale selection rejection and read-only tour")
        try exerciseDesktop()
    }

    static func exerciseDesktop() throws {
        let defaults = UserDefaults.standard
        defaults.set(GoogleRoute.desktop.rawValue, forKey: GoogleRoute.key)
        defer { defaults.removeObject(forKey: GoogleRoute.key) }
        precondition(Client.antigravity.dockClient == .gemini)
        precondition(WorkflowTemplate.allCases.flatMap(\.interactiveSteps).allSatisfy { $0.client != .antigravity })
        let store = BridgeStore(directory: scratch.appendingPathComponent("desktop"))
        let workers = BoardWorkers()
        let model = WorkstationModel(store: store, transport: workers)
        model.themeStore.selectPreset(.default)
        model.themeStore.appearance = .light
        let light = model.themeStore.palette(for: .light)
        let dark = model.themeStore.palette(for: .dark)
        let setup = makeWindow(RelaySetup(existing: nil, draft: "让批注链接始终回到对应的 PDF 页面。",
                                          fetchCatalog: false, onStart: { _ in })
            .environment(\.workstationPalette, light), 650, min(760, max(455, (NSScreen.main?.visibleFrame.height ?? 850) - 92)))
        try render(setup, "gemini-setup")
        let prefs = makeWindow(BoardSettings().padding(12).foregroundStyle(light.ink)
            .background(light.canvas).environment(\.workstationPalette, light).tint(light.accent), 600, 415)
        try render(prefs, "gemini-preferences")
        model.refresh(initial: true)
        let start = makeWindow(BridgeView(model: model), 820, 500)
        try render(start, "gemini-launch")
        start.orderOut(nil)
        var notices = [BoardNotice]()
        model.onBoardUpdate = { notices.append(contentsOf: $0) }
        do {
            try model.startRelay(RelayDraft(title: "阻止旧路由", body: "不应启动", workspace: nil, plan: RelayPlan()), existing: nil)
            fatalError("did not block an ACP route")
        } catch is BridgeError {}
        try model.startRelay(RelayDraft(title: "核对论文批注导出", body: "让批注链接始终回到对应的 PDF 页面。", workspace: nil,
                                        plan: .desktop()), existing: nil)
        waitFor({ !model.team.desktopTurns.isEmpty }, "desktop request")
        let turn = model.team.desktopTurns.values.first!
        precondition(notices.count == 1 && notices[0].kind == .desktop)
        let panel = makeWindow(RelayBoardView(model: model, state: BoardPresentation(pinned: true), close: {}), 392, 461)
        try render(panel, "gemini-wait")
        let app = makeWindow(BridgeView(model: model), 1120, 710)
        try render(app, "gemini-workspace")
        app.setContentSize(NSSize(width: 820, height: 500))
        try render(app, "gemini-small")
        app.orderOut(nil)
        model.openGemini(turn)
        guard case .gemini(let request) = model.sheet else { fatalError("missing handoff sheet") }
        precondition(request.id == turn.id && model.team.live.count == 1)
        let view = makeWindow(GeminiTransferView(model: model, team: model.team, turn: turn)
            .environment(\.workstationPalette, light), 650, min(646, max(400, (NSScreen.main?.visibleFrame.height ?? 850) - 96)))
        try render(view, "gemini-request")
        turn.response = "建议将 PDF 页序单独保存，目录只显示印刷页码。请用封面和跨页批注各验一次。"
        try render(view, "gemini-reply")
        let receipt = turn.response
        view.orderOut(nil)
        model.sheet = nil
        try model.team.submit(turn)
        waitFor({ model.team.live.isEmpty }, "finish after manual exchange")
        let result = try store.readThread(turn.threadID)
        precondition(result.messages.count == 4 && result.messages[2].body == receipt)
        precondition(result.root.relay?.phase == .completed && notices.last?.kind == .finished)
        let monitor = QuotaMonitor(transport: NativeAgentTransport(codexPath: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/AgentStub.py").path))
        monitor.refresh(.antigravity)
        precondition(monitor.readings[.antigravity] == nil)
        monitor.refresh(.codex)
        waitFor({ if case .ready = monitor.readings[.codex] { true } else { false } }, "local quota fixture")
        let q = makeWindow(QuotaView(monitor: monitor, back: {}, close: {}, resize: { _ in })
            .background(dark.canvas).foregroundStyle(dark.ink).environment(\.workstationPalette, dark), 392, 382)
        try render(q, "quota-fixture")
        monitor.clear()
        precondition(monitor.readings.isEmpty)
        for w in [q, panel, prefs, setup] { w.orderOut(nil) }
        print("PASS · Gemini desktop mode, three confirmed stages, disabled ACP, quota fixture without account access")
    }
}
