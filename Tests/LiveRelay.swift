import Foundation

/// Explicit opt-in integration check. Synthetic text only. No real mailbox or project.
@main
@MainActor
enum LiveRelay {
    static func main() async throws {
        guard CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--use-logged-in-agents" else {
            print("Personal quota integration check requires explicit opt-in.")
            return
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw BridgeError("Use a fresh test directory.") }
        let store = BridgeStore(directory: folder)
        var team: [Client] = [.codex, .antigravity, .gemini]
        if CommandLine.arguments.count > 3 {
            team = CommandLine.arguments[3].split(separator: ",").compactMap { Client(rawValue: String($0)) }
        }
        var plan = RelayPlan(mode: .roundtable, participants: team, maxTurns: team.count + 1, minutesPerTurn: 3)
        for client in team where client != .codex {
            plan.models[client.rawValue] = plan.model(for: client).replacingOccurrences(of: "-medium", with: "-low")
        }
        guard team.count >= 2 else { throw BridgeError("Select at least two members.") }
        let xhigh = CommandLine.arguments.contains("--neon-xhigh")
        if xhigh {
            plan.models[Client.antigravity.rawValue] = "gemini-4-neon-xhigh"
            plan.models[Client.gemini.rawValue] = "gemini-4-carbon-medium"
        }
        let adaptive = CommandLine.arguments.contains("--adaptive")
        if adaptive { plan.mode = .adaptive }
        let seed = Int.random(in: 10...99)
        let body = """
        这是工作站接力连通性测试，无需工具或文件。第一位成员为票号 \(seed) 自选一个四位数作接力码，后续每一位只将上一位给出的接力码加 3。每轮正文只写「票号 \(seed) 接力码 XXXX」，保留最后一行 WUYU 指令。最终轮也加 3 并结束。
        """
        let route = adaptive ? "\n第 1 轮用 ask 指令询问 \(team[1].rawValue)，第 2 轮回复原提问者，第 3 轮原提问者给最终答案并用 finish 指令结束。" : ""
        let root = try store.send(from: team[1], to: team[0], subject: xhigh ? "Neon XHigh 交接验收" : "接力验收", body: body + route, author: .user)
        let engine = TeamRelay(store: store)
        engine.onRefresh = {
            if let thread = try? store.readThread(root.id) {
                print(thread.root.relay?.phase.rawValue ?? "-", thread.latest.from.label, thread.latest.relayRecord?.runtime ?? "", thread.latest.body.prefix(120))
                fflush(stdout)
            }
        }
        engine.onFinish = { _, message, error in print("finished", message, error) }
        try engine.start(thread: store.readThread(root.id), plan: plan)
        await engine.waitUntilIdle(root.id)
        let thread = try store.readThread(root.id)
        let answers = Array(thread.messages.dropFirst())
        let values = answers.compactMap { packet -> Int? in
            guard let range = packet.body.range(of: "接力码") else { return nil }
            return Int(packet.body[range.upperBound...].filter(\.isNumber).prefix(4))
        }
        guard thread.status == .done, answers.map(\.from) == team + [team[0]],
              !xhigh || answers.contains(where: { $0.relayRecord?.runtime.contains("Neon XHigh") == true }),
              !adaptive || answers.map({ $0.relayRecord?.action }) == ["ask","return","finish"],
              values.count == answers.count, zip(values, values.dropFirst()).allSatisfy({ $0 + 3 == $1 }),
              zip(thread.messages, answers).allSatisfy({ $0.id == $1.replyTo }) else {
            print("FAIL", thread.root.relay?.note ?? "", "values", values)
            exit(1)
        }
        print("PASS · \(answers.count) logged-in agent turns", values)
    }
}
