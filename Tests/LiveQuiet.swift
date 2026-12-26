import AppKit
import Foundation

/// Optional focus regression, explicitly requested by the operator. Sends one
/// numerical question to the hidden Gemini chat and one to Codex. Never
/// launches or hides an app; never reads the text of the user's focused field.
@main @MainActor
struct LiveQuiet {
    static func run() async throws {
        guard ProcessInfo.processInfo.environment["WUYU_LIVE_QUIET"] == "1", CommandLine.arguments.count == 2 else {
            throw BridgeError("Off by default. Use WUYU_LIVE_QUIET=1 and a new directory to opt in.")
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard !FileManager.default.fileExists(atPath: directory.path) else { throw BridgeError("Expected new output directory.") }
        let channel = NativeGeminiDesktop.shared
        try await channel.checkComposer()
        let pid = try QuietGemini.runningPID()
        guard let app = GeminiAccess.app(pid) else { throw DesktopIssue.identity }
        let initial = app.nodes(kAXWindowsAttribute)
        guard initial.filter({ $0.backgroundComposer("") != nil }).count == 1 else { throw DesktopIssue.notPrepared }
        var audit: QuietFocusAudit?
        for _ in 0..<62 {
            let candidate = QuietFocusAudit()
            try await Task.sleep(for: .milliseconds(400))
            if candidate.ready { audit = candidate; break }
        }
        guard let audit else { throw BridgeError("No stable input focus; nothing sent.") }
        let store = BridgeStore(directory: directory)
        let task = "两轮数字题。第一轮 Gemini 自选 21 至 69 的一个整数，正文只写 X=数字。第二轮 Codex 读出 X 算 Y=X+13，正文只写 Y=数字。都不要解释。"
        let root = try store.send(from: .codex, to: .gemini, subject: "隐藏窗口数字接力",
                                  body: task, templateId: "team", author: .user)
        var plan = RelayPlan.desktop(lead: .gemini, automatic: true)
        plan.maxTurns = 2
        plan.minutesPerTurn = 1
        let relay = TeamRelay(store: store)
        var log: [String] = []
        audit.start()
        try relay.start(thread: store.readThread(root.id), plan: plan)
        while let state = relay.live[root.id] {
            if log.last != state.text { log.append(state.text); print(state.text) }
            if relay.desktopTurns[root.id] != nil { relay.stop(root.id) }
            try await Task.sleep(for: .milliseconds(75))
        }
        let ok = audit.finish()
        let history = try store.readThread(root.id)
        let messages = Array(history.messages.dropFirst())
        let after = app.nodes(kAXWindowsAttribute)
        let blank = after.filter { $0.backgroundComposer("") != nil }.count == 1
        print("same windows",initial == after,"ready to reuse",blank, "still hidden",app.flag(kAXHiddenAttribute))
        guard history.status == .done, messages.count == 2, messages[0].from == .gemini, messages[1].from == .codex,
              messages[0].replyTo == root.id, messages[1].replyTo == messages[0].id,
              messages[0].body.count < 16, messages[1].body.count < 16,
              let x = Int(messages[0].body.filter(\.isNumber)), let y = Int(messages[1].body.filter(\.isNumber)),
              (21...69).contains(x), y == x + 13 else { throw BridgeError("Incomplete response") }
        print("PASS · real receipt and handoff · X=\(x), Y=\(y)")
        guard ok, initial == after, blank, app.flag(kAXHiddenAttribute) else {
            throw BridgeError("Foreground, focus or reusability not verified.")
        }
        print("PASS · hidden exchange, no activation, stable focus and no visible Gemini windows")
    }
    static func main() async {
        do { try await run() }
        catch { print(error.localizedDescription); exit(1) }
    }
}
