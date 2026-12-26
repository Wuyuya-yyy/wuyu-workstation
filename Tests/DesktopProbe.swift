import AppKit
import SwiftUI

private actor PreviewDesktop: GeminiDesktopChannel, AgentTransport {
    var calls = 0
    func perform(_ work: AgentWork, progress: @escaping @Sendable (AgentProgress) -> Void) async throws -> AgentAnswer {
        precondition(work.client == .codex)
        progress(.accepted)
        calls += 1
        return AgentAnswer(text: (calls == 1 ? "A=347" : "C=463") + "\nWUYU {\"action\":\"finish\"}", runtime: "Codex CLI")
    }
    func exchange(_ request: DesktopRequest, beforeSubmit: @MainActor @Sendable () throws -> Void,
                  progress: @MainActor @Sendable (DesktopStep) -> Void) async throws -> String {
        if !request.resuming {
            await progress(.background)
            try await beforeSubmit()
            await progress(.generating)
            try await Task.sleep(for: .seconds(2.7))
            throw DesktopIssue.incomplete
        }
        return "\(request.begin)\nA=347 B=58 S=405\n\(request.end)"
    }
}

extension WindowProbe {
    static func desktopProbe() throws {
        let defaults = UserDefaults.standard
        defaults.set(GoogleRoute.desktop.rawValue, forKey: GoogleRoute.key)
        defaults.set(true, forKey: GoogleRoute.autoKey)
        defaults.set(false, forKey: BoardPreferences.sound)
        let store = BridgeStore(directory: scratch)
        try store.prepareDirectory()
        let scripted = PreviewDesktop()
        let model = WorkstationModel(store: store, transport: scripted, gemini: scripted)
        model.themeStore.selectPreset(.default)
        model.themeStore.appearance = .light
        model.themeStore.fontPercent = 100
        model.refresh(initial: true)
        let theme = model.themeStore.palette(for: .light)
        let main = makeWindow(BridgeView(model: model), 1080, 718)
        try render(main, "desktop-launch")
        let preferences = makeWindow(BoardSettings().padding(12).foregroundStyle(theme.ink)
            .background(theme.canvas).environment(\.workstationPalette, theme).tint(theme.accent), 600, 445)
        try render(preferences, "desktop-preferences")
        let initial = makeWindow(RelaySetup(existing: nil, draft: "请分两轮核对页码压缩函数的边界条件，最后由 Codex 汇总。",
                                            fetchCatalog: false, onStart: { _ in })
            .environment(\.workstationPalette, theme), 650, min(760, max(455, (NSScreen.main?.visibleFrame.height ?? 850) - 92)))
        try render(initial, "desktop-setup")
        var alerts = [BoardNotice]()
        model.onBoardUpdate = { alerts.append(contentsOf: $0) }
        let plan = RelayPlan.desktop(automatic: true)
        try model.startRelay(RelayDraft(title: "桌面自动交接 · 数字复核", body: "复核两组数字并交回结果。", workspace: nil, plan: plan),
                             existing: nil)
        waitFor({ model.team.live.values.first?.text == DesktopStep.generating.rawValue }, "active desktop stage")
        precondition(model.board.items.first?.phase == .working && alerts.isEmpty)
        try render(main, "desktop-running")
        let board = makeWindow(RelayBoardView(model: model, state: BoardPresentation(pinned: true), close: {}), 392, 473)
        try render(board, "desktop-board")
        waitFor({ !model.team.desktopTurns.isEmpty }, "manual takeover")
        let turn = model.team.desktopTurns.values.first!
        precondition(turn.sendAttempt != nil && turn.canRetry && alerts.last?.kind == .desktop)
        let recovery = makeWindow(GeminiTransferView(model: model, team: model.team, turn: turn)
            .environment(\.workstationPalette, theme), 650, min(576, max(400, (NSScreen.main?.visibleFrame.height ?? 850) - 96)))
        try render(recovery, "desktop-recovery")
        try model.team.retryDesktop(turn)
        waitFor({ model.team.live.isEmpty }, "receive without resending")
        precondition(model.board.items.first?.phase == .done && alerts.last?.kind == .finished)
        let records = try store.list().count
        precondition(records == 4)
        let file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("docs/media/3.3/desktop-roundtrip.wuyu")
        let archive = try LocalTranscript.open(file)
        let dialogue = archive.threads.first!
        precondition(dialogue.messages.map(\.body).dropFirst() == ["A=347", "A=347 B=58 S=405", "C=463"])
        precondition(dialogue.root.relay?.plan.autoDesktop == true && dialogue.status == .done)
        precondition(zip(dialogue.messages,dialogue.messages.dropFirst()).allSatisfy { $1.replyTo == $0.id })
        model.present(archive)
        main.setContentSize(NSSize(width: 1192, height: 790))
        for step in 1...3 {
            model.navigation.locate(dialogue.messages[step].id, from: .original)
            try render(main, "desktop-replay-\(step)")
        }
        model.themeStore.appearance = .dark
        model.navigation.clearJump()
        try render(main, "desktop-replay-dark")
        let reverse = try LocalTranscript.open(file.deletingLastPathComponent().appendingPathComponent("gemini-leads.wuyu"))
        model.present(reverse)
        guard let second = model.selectedThread else { fatalError("Missing reverse relay") }
        precondition(second.messages.map(\.body).dropFirst() == ["X=57","Y=172"] &&
            second.root.relay?.plan.lead == .gemini && second.root.relay?.plan.autoDesktop == true)
        precondition(zip(second.messages, second.messages.dropFirst()).allSatisfy { $1.replyTo == $0.id })
        model.navigation.locate(second.latest.id, from: .original)
        try render(main, "desktop-replay-reverse")
        let after = try store.list().count
        precondition(after == records && model.isReadOnly && model.team.live.isEmpty)
        for window in [main,board,recovery,initial,preferences] { window.orderOut(nil) }
        print("PASS · desktop modes, no false manual notifications, recovery, stable recorded reply links, read-only replay")
    }
}
