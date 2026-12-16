import Foundation

@main
@MainActor
enum LiveParallel {
    static func main() async throws {
        guard CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--use-logged-in-agents" else {
            print("Live parallel check requires explicit opt-in.")
            return
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw BridgeError("Use a fresh directory.") }
        let store = BridgeStore(directory: folder)
        var plan = RelayPlan(mode: .parallel, participants: [.codex, .antigravity, .gemini], maxTurns: 4, minutesPerTurn: 3)
        plan.models = ["antigravity":"gemini-4-neon-low", "gemini":"gemini-4-carbon-low"]
        let body = """
        我需要两份独立的实验种子，做一项纯文字的并行分工验证。负责人 Codex 第一轮请分派给 antigravity 和 gemini，不必自己选数。
        antigravity 在 1200 到 1899 中自选一个整数。gemini 在 3100 到 3799 中自选一个整数。两位复核者各自正文只写「种子 xxxx」。
        收齐后负责人只写「合并 xxxx + yyyy = zzzz」，数字必须来自两条真实回复。各轮均保留最后一行 WUYU 指令，不用工具。
        """
        let first = try store.send(from: .antigravity, to: .codex, subject: "并行选取两组实验种子", body: body, author: .user)
        let engine = TeamRelay(store: store)
        engine.onRefresh = {
            guard let rows = try? store.threads(includeArchived: true) else { return }
            print(rows.map { "\($0.subject.prefix(15)) · \($0.status.rawValue) · \($0.latest.body.prefix(60))" })
            fflush(stdout)
        }
        try engine.start(thread: store.readThread(first.id), plan: plan)
        await engine.waitUntilIdle(first.id)
        let tree = SessionTree(try store.threads(includeArchived: true))
        let root = tree.byID[first.id]!
        let graph = SessionTimeline(root: root, tree: tree)
        let results = graph.family.dropFirst().map(\.latest)
        let values = results.compactMap { Int($0.body.filter(\.isNumber)) }
        print(root.root.relay?.note ?? "no error")
        let sum = values.reduce(0, +)
        guard tree.threads.count == 3, root.status == .done, root.root.relay?.turnCount == 4,
              Set(results.map(\.from)) == [.antigravity, .gemini], values.count == 2,
              values.contains(where: { (1200...1899).contains($0) }),
              values.contains(where: { (3100...3799).contains($0) }),
              (values + [sum]).allSatisfy({ root.latest.body.contains(String($0)) }),
              graph.family.dropFirst().allSatisfy({ $0.parentPacketID == root.messages[1].id && $0.status == .done }) else {
            print("FAIL · branch or answer mismatch", values, root.latest.body.prefix(250))
            exit(1)
        }
        guard let latestStart = graph.family.dropFirst().map(\.root.createdAt).max(),
              let earliestFinish = results.map(\.createdAt).min(), latestStart < earliestFinish else {
            print("FAIL · no overlapping windows")
            exit(1)
        }
        print("PASS · two official ACP branches, joined by Codex", values, sum, "overlap", earliestFinish.timeIntervalSince(latestStart))
    }
}
