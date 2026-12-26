import AppKit
import Foundation

/// Opt-in real round trip. It uses two Codex turns and a fresh Gemini
/// desktop chat. No project, files, tools or user's workstation store.
@main @MainActor
struct LiveDesktop {
    private static func number(_ key: String, in text: String) -> Int? {
        guard let found = text.range(of: key + #"\s*[=＝:：]\s*[0-9]{1,5}"#, options: .regularExpression) else { return nil }
        return Int(text[found].filter(\.isNumber))
    }

    static func main() async {
        guard ProcessInfo.processInfo.environment["WUYU_LIVE_DESKTOP"] == "1", CommandLine.arguments.count == 2 else {
            print("Real Gemini desktop and Codex calls disabled. Opt in and provide a fresh test directory.")
            exit(2)
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard !FileManager.default.fileExists(atPath: directory.path) else { print("Expected a new directory"); exit(2) }
        do {
            let store = BridgeStore(directory: directory)
            let task = """
            只做三轮数字接力，不访问文件或工具。各轮的格式标记按工作站要求另写。
            第一轮 Codex 自选一个三位正整数，正文只写 A=数字。让 Gemini 按第二轮要求复核。
            第二轮 Gemini 从第一轮回复读取 A，自己选一个两位正整数 B，算出 S=A+B。正文只写一行 A=数字 B=数字 S=数字。
            最后一轮 Codex 检查 Gemini 的 S 是否正确，再根据 Gemini 的真实回复计算 C=S+B。正文只写 C=数字。
            """
            let root = try store.send(from: .gemini, to: .codex, subject: "桌面自动交接 · 数字复核",
                                      body: task, templateId: "team", author: .user)
            let engine = TeamRelay(store: store)
            var plan = RelayPlan.desktop(automatic: true)
            plan.maxTurns = 3
            plan.minutesPerTurn = 2
            let start = Date()
            try engine.start(thread: store.readThread(root.id), plan: plan)
            var previous = ""
            var fallback = false
            while let live = engine.live[root.id] {
                if live.text != previous {
                    print("[\(Int(Date().timeIntervalSince(start)))s] \(live.turn) \(live.client.label) · \(live.text)")
                    previous = live.text
                }
                if let turn = engine.desktopTurns[root.id] {
                    print("Needs help",turn.help ?? "manual")
                    fallback = true
                    engine.stop(root.id)
                }
                try await Task.sleep(for: .milliseconds(150))
            }
            let session = try store.readThread(root.id)
            let answers = Array(session.messages.dropFirst())
            print("recorded",answers.count,"agent replies",session.root.relay?.phase.rawValue ?? "none")
            for packet in answers { print(packet.relayRecord?.runtime ?? "none", "length",packet.body.count) }
            guard !fallback, session.status == .done, session.root.relay?.turnCount == 3,
                  answers.map(\.from) == [.codex, .gemini, .codex],
                  answers[1].relayRecord?.runtime == plan.runtime(for: .gemini),
                  zip(session.messages,answers).allSatisfy({ $0.id == $1.replyTo }),
                  !answers.contains(where: { $0.body.contains("WYBEGIN") || $0.body.contains("WYEND") }),
                  let a = number("A", in: answers[0].body), (100...999).contains(a),
                  number("A", in: answers[1].body) == a,
                  let b = number("B", in: answers[1].body), (10...99).contains(b),
                  let sum = number("S", in: answers[1].body), sum == a+b,
                  let c = number("C", in: answers[2].body), c == sum+b else {
                print("FAIL",session.root.relay?.note ?? "incomplete round trip")
                exit(1)
            }
            print("PASS · Codex A=\(a) → Gemini A=\(a) B=\(b) S=\(sum) → Codex C=\(c) · \(Int(Date().timeIntervalSince(start)))s")
        } catch { print("FAIL",error.localizedDescription); exit(1) }
    }
}
