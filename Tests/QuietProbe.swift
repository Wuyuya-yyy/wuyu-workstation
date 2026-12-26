import AppKit
import SwiftUI

private actor QuietDemo: AgentTransport, GeminiDesktopChannel {
    var turns = 0
    var notReady = false
    func delayNext() { notReady = true }
    func perform(_ work: AgentWork, progress: @escaping @Sendable (AgentProgress) -> Void) async throws -> AgentAnswer {
        precondition(work.client == .codex)
        turns += 1
        progress(.accepted)
        try await Task.sleep(for: .milliseconds(1250))
        return AgentAnswer(text: turns == 1 ? "A=347" : "C=463", runtime: "Codex CLI")
    }
    func exchange(_ request: DesktopRequest, beforeSubmit: @MainActor @Sendable () throws -> Void,
                  progress: @MainActor @Sendable (DesktopStep) -> Void) async throws -> String {
        if notReady { notReady = false; throw DesktopIssue.notPrepared }
        try await beforeSubmit()
        await progress(.generating)
        try await Task.sleep(for: .milliseconds(1860))
        return request.begin + "\nA=347 B=58 S=405\n" + request.end
    }
}

extension WindowProbe {
    static func quietProbe() throws {
        let defaults = UserDefaults.standard
        defaults.set(GoogleRoute.desktop.rawValue, forKey: GoogleRoute.key)
        defaults.set(true, forKey: GoogleRoute.autoKey)
        let scratchStore = BridgeStore(directory: scratch.appendingPathComponent("background"))
        let scripted = QuietDemo()
        let model = WorkstationModel(store: scratchStore, transport: scripted, gemini: scripted)
        let space = CGRect(x: -16000, y: -13000, width: 900, height: 600)
        let hud = BoardController(model: model, anchor: {
            BoardAnchor(edge: .right, screen: space, dock: nil)
        }, blocked: { false }, pointer: { CGPoint(x: space.maxX-95, y: space.midY) })
        var presented = false
        model.onShowMainWindow = { presented = true }
        model.onBoardUpdate = { updates in hud.update(updates, reading: nil) }
        model.refresh(initial: true)
        let startKey = NSApplication.shared.keyWindow
        let startMain = NSApplication.shared.mainWindow
        let plan = RelayPlan.desktop(automatic: true)
        try model.startRelay(RelayDraft(title: "核对导出页码", body: "PRIVATE", workspace: nil, plan: plan), existing: nil)
        let id = model.selectedThreadID!
        for n in 1...3 {
            waitFor({ model.team.live[id]?.turn == n && (n != 2 || model.team.live[id]?.text == DesktopStep.generating.rawValue) }, "turn \(n)")
            let item = model.board.items.first!
            let status = QuietProgress(item: item, live: model.team.live, others: 0)
            precondition(status.round == n && status.total == 3 && !status.status.contains("PRIVATE") && !status.status.contains("导出页码"))
            precondition(hud.hasProgress && !hud.hasNotice && !hud.isVisible)
            let box = NSApplication.shared.windows.first { $0.isVisible && $0 is QuietProgressPanel }!
            precondition(!box.canBecomeKey && !box.canBecomeMain && box.ignoresMouseEvents)
            precondition(box.styleMask.contains(.nonactivatingPanel) && space.contains(box.frame))
            precondition(NSApplication.shared.keyWindow === startKey && NSApplication.shared.mainWindow === startMain)
            try render(box, "quiet-step-\(n)")
        }
        waitFor({ model.team.live.isEmpty }, "completed")
        precondition(model.board.items.first?.phase == .done && !presented && !hud.hasNotice && hud.hasProgress)
        let box = NSApplication.shared.windows.first { $0.isVisible && $0 is QuietProgressPanel }!
        try render(box, "quiet-finished")
        waitFor({ !hud.hasProgress }, "strip settles")
        precondition(!hud.hasNotice && !presented && NSApplication.shared.keyWindow === startKey)
        print("PASS · non-activating, click-through strip, exact progress, no title, no banners, no stolen key or main window")

        // The unavailable surface is a passive state. No alert panel, sheet,
        // clipboard action or new Gemini window may result from it.
        Task { await scripted.delayNext() }
        settle(0.1)
        try model.startRelay(RelayDraft(title: "检查跨页批注", body: "确认导出后的跳转。", workspace: nil, plan: plan), existing: nil)
        let paused = model.selectedThreadID!
        waitFor({ model.team.desktopTurn(for: paused) != nil }, "wait for ready")
        let wait = model.team.desktopTurn(for: paused)!
        precondition(wait.sendAttempt == nil && wait.canRetry && !presented && model.sheet == nil && !hud.hasNotice && hud.hasProgress)
        let status = NSApplication.shared.windows.first { $0.isVisible && $0 is QuietProgressPanel }!
        try render(status, "quiet-waiting")
        hud.show(nil, manual: false)
        settle(0.3)
        precondition(!hud.hasProgress && hud.isVisible && NSApplication.shared.keyWindow === startKey)
        if let view = NSApplication.shared.windows.first(where: { $0.isVisible && $0.title == "无语工作站接力看板" }) {
            try render(view, "quiet-board")
        }
        hud.dismiss()
        try model.team.retryDesktop(wait)
        waitFor({ model.team.live.isEmpty }, "resume behind HUD")
        precondition(!presented && model.sheet == nil && !hud.hasNotice)
        waitFor({ !hud.hasProgress }, "finished after retry")
        print("PASS · missing background chat stays in strip; explicit retry does not open the main window")
    }
}
