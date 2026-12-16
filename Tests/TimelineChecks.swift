import AppKit
import Foundation

@main
@MainActor
enum TimelineChecks {
    static var assertions = 0
    static func check(_ condition: @autoclosure () throws -> Bool, _ label: String) rethrows {
        guard try condition() else { fatalError(label) }
        assertions += 1
    }

    static func mustReject(_ label: String, _ action: () throws -> Void) {
        do { try action(); fatalError("Accepted invalid input: \(label)") }
        catch { assertions += 1 }
    }

    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Wuyu-Checks-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BridgeStore(directory: directory)
        try store.prepareDirectory()
        let sample = SessionExample.packets
        let demoTree = SessionTree(SessionExample.threads)
        let demo = SessionTimeline(root: demoTree.byID[SessionExample.rootID]!, tree: demoTree)
        check(demo.events.count == 13 && demo.branchCount == 3, "Demo topology")
        check(demo.events[0].isUser, "User origin")
        check(demo.events[1].kind == .turn, "Assistant response")
        check(demo.events[2].name == "发给 Codex" && demo.events[2].elapsed == "4 分钟", "Directed request duration")
        check(demo.events[3].original?.id == sample[2].id, "Original jump")
        check(demo.events[4].failedDelivery, "Actual delivery error")
        check(demo.events[5].kind == .incoming && demo.events[6].isReply, "Inbound request and reply")
        check(demo.events[6].detail == "已送达", "Delivery acknowledgement")
        check(demo.links.contains { $0.style == .roundTrip && $0.end == sample[3].id }, "Return curve")
        check(demo.links.contains { $0.style == .failed && $0.end == nil && $0.start == sample[4].id }, "Broken curve")
        check(demo.links.filter { $0.style == .branch }.count == 3, "Three child lanes")
        check(demoTree.orderedRows(matching: SessionExample.threads).first?.depth == 0, "Parent before children")
        check(demoTree.orderedRows(matching: SessionExample.threads.filter { $0.id != SessionExample.rootID }).count == 3, "Filtered children still visible")
        for (interval, result) in [(-1,"不到 1 秒"),(0,"不到 1 秒"),(59,"59 秒"),(60,"1 分钟"),(3599,"59 分钟"),(3600,"1 小时"),(3660,"1 小时 1 分"),(86400,"1 天")] {
            check(SessionTimeline.duration(TimeInterval(interval)) == result, "Duration \(interval)")
        }
        let old = UUID(uuidString: "FFFFFFFF-FFFF-4FFF-BFFF-FFFFFFFFFFFF")!
        let next = UUID(uuidString: "00000000-0000-4000-8000-000000000000")!
        let first = Packet(id: old, createdAt: Date(timeIntervalSince1970: 5), from: .codex, to: .antigravity, subject: "旧格式", body: "old", replyTo: nil)
        let second = Packet(id: next, createdAt: first.createdAt, from: .antigravity, to: .codex, subject: first.subject, body: "reply", replyTo: old)
        let legacy = BridgeStore.assemble([second, first])
        check(legacy.count == 1 && legacy[0].latest.id == next, "Same-time old parent before child")
        check(SessionTimeline(root: legacy[0], tree: SessionTree(legacy)).events.first?.firstResponse?.id == next, "Legacy correspondence")
        var a = first, b = second
        a.parentPacketID = b.id
        b.threadId = b.id
        b.parentPacketID = a.id
        let cycle = SessionTree(BridgeStore.assemble([a, b]))
        check(cycle.orderedRows(matching: cycle.threads).count == 2, "Malformed parent cycle")
        var orphan = a
        orphan.parentPacketID = UUID()
        let orphanTree = SessionTree(BridgeStore.assemble([orphan]))
        check(orphanTree.parent.isEmpty, "Deleted parent fallback")
        let origin = try store.send(from: .codex, to: .antigravity, subject: "协同测试", body: "请求", workspacePath: "/tmp",
                                    templateId: "implement_review_fix", workflowSteps: WorkflowTemplate.implementReviewFix.makeSteps(), author: .agent)
        func graph() throws -> SessionTimeline {
            let tree = SessionTree(try store.threads(includeArchived: true))
            return SessionTimeline(root: tree.byID[origin.id]!, tree: tree)
        }
        try check(try graph().events[0].failedDelivery == false, "Timeout is not an error")
        let preset = WorkflowTemplate.implementReviewFix
        let fresh = try store.send(from: preset.defaultFrom, to: preset.defaultTo, subject: "从用户输入开始", body: "实现新功能",
                                   workflowSteps: preset.makeSteps(), author: .user)
        let unstarted = try store.readThread(fresh.id)
        check(unstarted.completedStepCount == 0 && unstarted.waitingFor == .codex, "No implementation credit for a user request")
        mustReject("Wrong first actor") {
            _ = try store.send(from: .codex, to: .antigravity, subject: "新请求", body: "并未实现", workflowSteps: preset.makeSteps(), author: .user)
        }
        mustReject("Empty reason") { try store.recordDelivery(origin.id, state: .failed) }
        try store.recordDelivery(origin.id, state: .failed, detail: "未启动")
        try check(try graph().events[0].failedDelivery, "Failed delivery persisted")
        try store.recordDelivery(origin.id, state: nil)
        try check(try store.read(origin.id).delivery == nil, "Reset")
        try store.recordDelivery(origin.id, state: .delivered)
        mustReject("No unrelated progress") { _ = try store.sendMessage(in: origin.id, from: .antigravity, to: .gemini, body: "wrong phase") }
        let branch = try store.send(from: .claude, to: .codex, subject: "并行", body: "独立评估", parentPacketID: origin.id)
        let extra = try store.send(from: .gemini, to: .claude, subject: "第三层", body: "独立", parentPacketID: branch.id)
        let reply = try store.reply(to: branch.id, from: .codex, body: "完成", markDone: true)
        try check(try graph().branchCount == 2, "Nested branches included")
        try check(try graph().event(reply.id)?.threadID == branch.id, "Child click resolves child")
        try check(try graph().root.completedStepCount == 1, "Child does not advance parent")
        try check(try store.readThread(extra.id).parentPacketID == branch.id, "Grandchild provenance")
        let review = try store.reply(to: origin.id, from: .antigravity, body: "这里有一个问题")
        try check(try graph().root.currentStepIndex == 2, "Next workflow step")
        try check(try store.read(origin.id).delivery?.state == .delivered, "Status updates preserve receipt")
        try check(try store.read(origin.id).author == .agent, "Status updates preserve origin")
        mustReject("Already replied") { try store.recordDelivery(origin.id, state: .failed, detail: "错误回报") }
        _ = try store.reply(to: review.id, from: .codex, body: "修复完成")
        try check(try graph().root.status == .done, "Workflow completion")
        _ = try store.updateStatus(threadOrPacketId: origin.id, status: .archived)
        mustReject("Archived") { _ = try store.sendMessage(in: origin.id, from: .codex, to: .claude, body: "bad") }
        mustReject("Dangling child") { _ = try store.send(from: .codex, to: .claude, subject: "test", body: "bad", parentPacketID: UUID()) }
        try store.deleteThread(origin.id)
        try check(try store.readThread(branch.id).messages.count == 2, "Child kept on delete")
        let fileMode = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(branch.id.uuidString + ".json").path)[.posixPermissions] as? NSNumber
        check(fileMode?.intValue == 0o600, "Private message permissions")
        let independent = try store.send(from: .codex, to: .gemini, subject: "多次回信", body: "开头")
        _ = try store.reply(to: independent.id, from: .codex, body: "补充", nextTo: .gemini)
        let confirmation = try store.reply(to: independent.id, from: .gemini, body: "回执")
        _ = try store.reply(to: independent.id, from: .gemini, body: "第二条回执")
        let many = SessionTimeline(root: try store.readThread(independent.id), tree: SessionTree(try store.threads()))
        check(many.events[0].firstResponse?.id == confirmation.id && many.events[0].responseCount == 2, "Ignore sender supplements, keep multiple replies")
        check(many.events[1].kind == .supplement, "Supplement classification")
        check(many.links.filter { $0.style == .roundTrip }.count == 1, "One definitive return curve")
        let handoff = try store.sendMessage(in: independent.id, from: .codex, to: .antigravity, body: "再问一次")
        let handoff2 = try store.sendMessage(in: independent.id, from: .codex, to: .claude, body: "并发")
        let r1 = try store.reply(to: handoff.id, from: .antigravity, body: "回答 1")
        let r2 = try store.reply(to: handoff2.id, from: .claude, body: "回答 2")
        let parallel = SessionTimeline(root: try store.readThread(independent.id), tree: SessionTree(try store.threads()))
        let trip1 = parallel.links.first { $0.start == handoff.id }
        let trip2 = parallel.links.first { $0.start == handoff2.id }
        check(trip1?.end == r1.id && trip2?.end == r2.id && trip1?.lane != trip2?.lane, "Concurrent question routing")
        try transcriptChecks(store)
        let parsed = try RelayDecision.parse("完成初审\nWUYU {\"action\":\"ask\",\"to\":\"claude\",\"task\":\"请复查\"}")
        check(parsed.body == "完成初审" && parsed.direction?.action == .ask && parsed.direction?.to == .claude, "Agent-authored routing")
        mustReject("ACP quota notice as text") { _ = try RelayDecision.parse("⚠ Third-party quota reached. Please switch to Gemini models or upgrade your subscription to increase your limits. Resets in 74h37m56s.") }
        try await runnerChecks(store)
        print("PASS · \(assertions) timeline, storage and runner assertions")
    }

    static func transcriptChecks(_ store: BridgeStore) throws {
        let ids = try store.list().map(\.id)
        let url = store.directory.appendingPathComponent("fixture.jsonl")
        let content = """
        {"timestamp":"2026-12-01T12:00:00Z","type":"response_item","payload":{"role":"developer","content":"excluded"}}
        {"timestamp":"2026-12-01T12:00:01.111Z","type":"event_msg","payload":{"type":"user_message","message":"第一个问题"}}
        {"timestamp":"2026-12-01T12:00:15Z","type":"event_msg","payload":{"type":"agent_message","phase":"commentary","message":"excluded"}}
        {"timestamp":"2026-12-01T12:01:00Z","type":"event_msg","payload":{"type":"agent_reasoning","message":"excluded"}}
        {"timestamp":"2026-12-01T12:01:02Z","type":"event_msg","payload":{"type":"agent_message","phase":"final_answer","message":"第一个答复"}}
        {"timestamp":"2026-12-01T12:01:02Z","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"第一个答复"}}
        {"timestamp":"2026-12-01T12:01:03Z","type":"event_msg","payload":{"type":"user_message","message":"第二个问题"}}
        {"timestamp":"2026-12-01T12:02:00Z","type":"event_msg","payload":{"type":"turn_complete","last_agent_message":"第二个答复"}}
        """
        try (String(repeating: "x", count: 4 * 1024 * 1024 + 300) + "\n" + content).write(to: url, atomically: true, encoding: .utf8)
        let preview = try LocalTranscript.open(url)
        let messages = preview.threads[0].messages
        check(messages.map(\.body) == ["第一个问题", "第一个答复", "第二个问题", "第二个答复"], "Only user and final answers")
        check(messages[3].replyTo == messages[2].id && messages[1].replyTo == messages[0].id, "Turn pairing")
        check(preview.omittedLargeLines == 1 && preview.threads.count == 1, "Long-line skip and resume")
        let projected = SessionTimeline(root: preview.threads[0], tree: SessionTree(preview.threads))
        check(projected.events[0].elapsed == "1 分钟" && projected.links.isEmpty, "No false inter-client exchange")
        let claude = """
        {"type":"user","timestamp":"2026-12-01T12:00:00Z","message":{"role":"user","content":"问题"}}
        {"type":"user","timestamp":"2026-12-01T12:00:01Z","isSidechain":true,"message":{"role":"user","content":"excluded"}}
        {"type":"user","timestamp":"2026-12-01T12:00:01Z","message":{"role":"user","content":[{"type":"tool_result","text":"excluded"}]}}
        {"type":"assistant","timestamp":"2026-12-01T12:00:02Z","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"text","text":"excluded"}]}}
        {"type":"assistant","timestamp":"2026-12-01T12:00:03Z","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"thinking","text":"excluded"},{"type":"text","text":"答复"}]}}
        """
        try claude.write(to: url, atomically: true, encoding: .utf8)
        let other = try LocalTranscript.open(url)
        check(other.threads[0].participants == [.claude] && other.threads[0].messages.map(\.body) == ["问题", "答复"], "Claude text blocks")
        try check(try String(contentsOf: url, encoding: .utf8) == claude, "Source unchanged")
        try check(try store.list().map(\.id) == ids, "No messages sent by read-only viewer")
        try "{}".write(to: url, atomically: true, encoding: .utf8)
        mustReject("No recognized turns") { _ = try LocalTranscript.open(url) }
        mustReject("Not a JSONL file") { _ = try LocalTranscript.open(store.directory) }
    }

    static func runnerChecks(_ store: BridgeStore) async throws {
        let scripts: [(name: String, text: String)] = [
            ("success", """
            echo '{"type":"turn.started"}'
            echo '{"type":"item.completed","item":{"type":"command_execution","command":"test","exit_code":0}}'
            echo '{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"docs/a.md"},{"path":"docs/a.md"}]}}'
            printf '%s' '{"type":"item.completed","item":{"type":"agent_message","text":"模拟完成"}}'
            """),
            ("partial", """
            echo '{"type":"item.completed","item":{"type":"agent_message","text":"残缺输出"}}'
            exit 3
            """),
            ("failed", """
            echo '{"type":"item.completed","item":{"type":"agent_message","text":"不能算完成"}}'
            echo '{"type":"turn.failed"}'
            """),
            ("empty", "exit 0"),
            ("diagnostic", "/usr/bin/yes 'early error' | /usr/bin/head -c 100000 >&2\nexit 7"),
            ("cancel", "exec /bin/sleep 4"),
            ("missing", ""),
        ]
        for test in scripts {
            let url = store.directory.appendingPathComponent(test.name)
            if test.name != "missing" {
                let readInput = test.name == "diagnostic" ? "" : "/bin/cat >/dev/null\n"
                try ("#!/bin/sh\n" + readInput + test.text + "\n").write(to: url, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            }
            let body = test.name == "diagnostic" ? String(repeating: "x", count: 150000) : "runner fixture"
            let packet = try store.send(from: .antigravity, to: .codex, subject: test.name, body: body)
            let input = try store.readThread(packet.id)
            let runner = CodexRunner(binaryOverride: url.path)
            let result: Result<Packet, Error> = await withCheckedContinuation { continuation in
                runner.run(thread: input, sandbox: .readOnly, store: store) { result in continuation.resume(returning: result) }
                if test.name == "cancel" {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        runner.cancel()
                    }
                }
            }
            let output = try store.readThread(packet.id)
            check(!runner.isRunning, "Runner cleared \(test.name)")
            if test.name == "success" {
                let message = try result.get()
                check(message.body == "模拟完成" && output.messages.count == 2, "Completed packet without trailing newline")
                check(message.runSummary?.commands == 1 && message.runSummary?.changedFiles == ["docs/a.md"], "Run summary excludes raw commands")
                check(output.root.delivery?.state == .delivered && output.root.executionFailure == nil, "Real start and successful result")
            } else {
                guard case .failure = result else { fatalError("False success \(test.name)") }
                check(output.messages.count == 1 && output.status == .open, "No fake reply \(test.name)")
                check((output.root.executionFailure == nil) == (test.name == "cancel"), "Record execution error separately \(test.name)")
                check(output.root.delivery?.state != .failed, "Execution failure isn't a transport error")
            }
        }
    }
}
