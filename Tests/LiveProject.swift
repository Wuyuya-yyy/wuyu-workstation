import Foundation

/// A deliberately tiny, isolated edit/review/revise integration check. No API keys,
/// hooks, MCP routing or real user projects. Only the selected file is shared.
@main
@MainActor
enum LiveProject {
    static func main() async throws {
        guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--use-logged-in-agents" else {
            print("Live integration test requires explicit opt-in.")
            return
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath()
        guard !FileManager.default.fileExists(atPath: root.path) else { throw BridgeError("Use a fresh directory.") }
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let source = project.appendingPathComponent("pages.py")
        let original = """
        def compress_pages(values):
            raise NotImplementedError("TODO")
        """
        try original.write(to: source, atomically: true, encoding: .utf8)
        let body = """
        这是独立的小型开发交接。请只处理 pages.py 的 compress_pages(values)，不访问网络或其他项目。
        输入为无序正整数页码，可重复。输出有序去重后的连续页码区间字符串，例如 [5,2,3,1,3,9] 返回 "1-3,5,9"，空列表返回空字符串。不得改变输入。
        首轮 Codex 完成实现，并请下一位成员从实际代码中选一个边界案例复核。
        审查者阅读工作站随本轮附上的最新版 pages.py，回复必须包含你看到的一处具体代码细节和一个有输入、预期的独立测试用例，不要调用工具。
        最后一轮 Codex 复核前一位提出的问题，在 pages.py 中追加该用例的 assert 自检（仅 __main__ 下运行），然后运行验证。如有缺陷一并修复。
        每轮正文限制在 150 字内。不要启动其他智能体，由工作站按顺序交接。
        """
        let store = BridgeStore(directory: root.appendingPathComponent("mailbox"))
        let first = try store.send(from: .antigravity, to: .codex, subject: "论文页码区间压缩", body: body,
                                   workspacePath: project.path, attachedFiles: [source.path], author: .user)
        var plan = RelayPlan(mode: .roundtable, participants: [.codex, .antigravity], access: .edit, maxTurns: 3, minutesPerTurn: 5)
        plan.models["antigravity"] = "gemini-4-neon-medium"
        plan.includeFiles = true
        plan.sharedPaths = [source.path]
        plan.projectPath = project.path
        let team = TeamRelay(store: store)
        team.onRefresh = {
            guard let thread = try? store.readThread(first.id) else { return }
            let name = thread.latest.author == .user ? "用户" : thread.latest.from.label
            print(thread.root.relay?.phase.rawValue ?? "?", name, thread.latest.body.prefix(200))
            if thread.messages.count == 2 {
                try? FileManager.default.copyItem(at: source, to: root.appendingPathComponent("after-first.py"))
            }
            fflush(stdout)
        }
        team.onFinish = { _, text, failed in print("end", text, failed) }
        try team.start(thread: store.readThread(first.id), plan: plan)
        await team.waitUntilIdle(first.id)
        let thread = try store.readThread(first.id)
        let final = try String(contentsOf: source, encoding: .utf8)
        guard thread.status == .done && thread.messages.count == 4,
              final != original, final.contains("assert "), final.contains("__main__") else {
            print("FAIL ·", thread.root.relay?.note ?? "Project deliverable missing")
            exit(1)
        }
        print("PASS · three actual project handoffs. Independent tests still required.")
    }
}
