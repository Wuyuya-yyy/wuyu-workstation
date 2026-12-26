import AppKit
import Foundation

private actor TestWorkers: AgentTransport {
    enum Variant: Sendable { case normal, parallel, hold, refuse, runOut, extort, short, malformed }
    var variant: Variant
    private var calls = [AgentWork]()
    private var active = 0
    private var concurrency = 0
    private var failGeminiOnce = false

    init(_ variant: Variant, failGeminiOnce: Bool = false) { self.variant = variant; self.failGeminiOnce = failGeminiOnce }
    func setVariant(_ next: Variant) { variant = next }
    func history() -> [AgentWork] { calls }
    func peak() -> Int { concurrency }

    func perform(_ work: AgentWork, progress: @escaping @Sendable (AgentProgress) -> Void) async throws -> AgentAnswer {
        calls.append(work)
        let index = calls.count
        let runtime = work.plan.runtime(for: work.client)
        active += 1; concurrency = max(concurrency, active)
        defer { active -= 1 }
        progress(.accepted)
        try await Task.sleep(for: .milliseconds(45))
        switch variant {
        case .hold: try await Task.sleep(for: .seconds(10)); throw CancellationError()
        case .refuse: return AgentAnswer(text: "尚缺信息\nWUYU {\"action\":\"blocked\",\"task\":\"请提供页码\"}", runtime: runtime)
        case .runOut: return AgentAnswer(text: "⚠ Third-party quota reached. Resets in 1h50m4s.", runtime: runtime)
        case .extort: return AgentAnswer(text: "继续\nWUYU {\"action\":\"handoff\",\"to\":\"claude\",\"task\":\"无权限\"}", runtime: runtime)
        case .short: return AgentAnswer(text: "收到\nWUYU {\"action\":\"finish\"}", runtime: runtime)
        case .malformed: return AgentAnswer(text: "只给正文，没有路由", runtime: runtime)
        case .parallel:
            if work.client == .codex && index == 1 {
                return AgentAnswer(text: "独立初稿\nWUYU {\"action\":\"parallel\",\"jobs\":[{\"to\":\"antigravity\",\"task\":\"红队检查\"},{\"to\":\"gemini\",\"task\":\"设计用例\"}]}", runtime: runtime)
            }
            if work.client == .gemini && failGeminiOnce {
                failGeminiOnce = false
                throw BridgeError("网络故障")
            }
            return AgentAnswer(text: "答案来自 \(work.client.rawValue)\nWUYU {\"action\":\"finish\"}", runtime: runtime)
        case .normal:
            if index == 1 {
                return AgentAnswer(text: "草稿编号 808\nWUYU {\"action\":\"ask\",\"to\":\"antigravity\",\"task\":\"复核 808\"}", runtime: runtime)
            }
            if work.client == .antigravity {
                return AgentAnswer(text: "808 正确\nWUYU {\"action\":\"handoff\",\"to\":\"claude\",\"task\":\"改去别处\"}", runtime: runtime)
            }
            return AgentAnswer(text: "最终答复\nWUYU {\"action\":\"finish\"}", runtime: runtime)
        }
    }
}

@main @MainActor
struct RelayChecks {
    static var count = 0
    static func check(_ test: Bool, _ what: String) {
        if !test { fatalError("FAIL: " + what) }
        count += 1
    }
    static func reject(_ name: String, _ block: () throws -> Void) {
        do { try block(); fatalError("Invalid input allowed \(name)") } catch { count += 1 }
    }

    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Wuyu-Relay-Tests-\(UUID())").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BridgeStore(directory: dir.appendingPathComponent("store"))
        func make(_ subject: String) throws -> ConversationThread {
            try store.readThread(store.send(from: .antigravity, to: .codex, subject: subject, body: "用户目标", author: .user).id)
        }
        let basic = RelayPlan(participants: [.codex, .antigravity])
        let scripted = TestWorkers(.normal)
        let engine = TeamRelay(store: store, transport: scripted)
        let intro = try make("自由交接")
        try engine.start(thread: intro, plan: basic)
        check(try store.currentPending(for: .codex) == nil, "automatic work is not a manual MCP pending task")
        reject("duplicate") { try engine.start(thread: intro, plan: basic) }
        let second = TeamRelay(store: store, transport: TestWorkers(.short))
        reject("cross-process lease") { try second.start(thread: intro, plan: basic) }
        second.recoverInterrupted(try store.threads())
        check(try store.read(intro.id).relay?.phase == .running, "recovery does not disturb live process")
        reject("delete while running") { try store.deleteThread(intro.id) }
        reject("concurrent reply") { _ = try store.reply(to: intro.id, from: .codex, body: "插队") }
        reject("concurrent status") { _ = try store.updateStatus(threadOrPacketId: intro.id, status: .done) }
        await engine.waitUntilIdle(intro.id)
        let result = try store.readThread(intro.id)
        let history = await scripted.history()
        check(history.map(\.client) == [.codex, .antigravity, .codex], "ask returns to its owner")
        check(history[1].prompt.contains("草稿编号 808") && history[1].prompt.contains("复核 808"), "first handoff")
        check(history[2].prompt.contains("808 正确"), "return carries actual answer")
        check(result.status == .done && result.root.relay?.turnCount == 3, "finished")
        check(result.messages.compactMap(\.relayRecord).map(\.action) == ["ask", "return", "finish"], "route recorded")
        check(result.messages.allSatisfy { !$0.body.contains("WUYU ") }, "no control lines in message body")
        check(zip(result.messages, result.messages.dropFirst()).allSatisfy { $0.id == $1.replyTo }, "exact message correspondence")
        check(result.root.delivery?.state == .delivered && result.latest.delivery == nil, "response acknowledgements")
        let row = try make("暂停续跑")
        await scripted.setVariant(.hold)
        try engine.start(thread: row, plan: basic)
        try await Task.sleep(for: .milliseconds(110))
        engine.stop(row.id)
        await engine.waitUntilIdle(row.id)
        let pause = try store.readThread(row.id)
        check(pause.root.relay?.phase == .paused && pause.messages.count == 1, "stop without fabricated output")
        await scripted.setVariant(.short)
        try engine.start(thread: pause, plan: basic, resume: true)
        await engine.waitUntilIdle(row.id)
        let resumed = try store.readThread(row.id)
        check(resumed.root.relay?.phase == .completed && resumed.root.relay?.id == pause.root.relay?.id, "resume same run")
        check(resumed.messages.count == 3, "first finish triggers second opinion")
        let dead = try make("崩溃恢复")
        _ = try store.beginRelay(threadID: dead.id, expectedLatest: dead.latest.id, plan: basic, resuming: false)
        let untouched = await scripted.history().count
        engine.recoverInterrupted(try store.threads())
        check(try store.read(dead.id).relay?.phase == .paused, "abandoned run paused after relaunch")
        check(await scripted.history().count == untouched, "relaunch never triggers inference")

        let blocked = try make("缺少条件")
        await scripted.setVariant(.refuse)
        try engine.start(thread: blocked, plan: basic)
        await engine.waitUntilIdle(blocked.id)
        check(try store.read(blocked.id).relay?.phase == .needsUser, "explicitly blocked")
        let exhausted = try make("额度")
        await scripted.setVariant(.runOut)
        try engine.start(thread: exhausted, plan: basic)
        await engine.waitUntilIdle(exhausted.id)
        let notice = try store.readThread(exhausted.id)
        check(notice.root.relay?.phase == .failed && notice.messages.count == 1, "quota never added as result")
        check(notice.root.relay?.note?.contains("1h50m4s") == true, "provider reset rendered")
        let unsafe = try make("范围外成员")
        let restricted = TestWorkers(.extort)
        let sandboxed = TeamRelay(store: store, transport: restricted)
        try sandboxed.start(thread: unsafe, plan: basic)
        await sandboxed.waitUntilIdle(unsafe.id)
        check(try store.read(unsafe.id).relay?.phase == .needsUser, "unsupported route stops")
        check(await restricted.history().allSatisfy { $0.client != .claude }, "no unauthorized engine")
        let broken = try make("缺少路由")
        await scripted.setVariant(.malformed)
        try engine.start(thread: broken, plan: basic)
        await engine.waitUntilIdle(broken.id)
        check(try store.read(broken.id).relay?.phase == .needsUser, "no false completion on missing directive")
        let bounded = try make("达到上限")
        let two = TeamRelay(store: store, transport: TestWorkers(.normal))
        var small = basic; small.maxTurns = 2
        try two.start(thread: bounded, plan: small)
        await two.waitUntilIdle(bounded.id)
        let limit = try store.readThread(bounded.id)
        check(limit.root.relay?.phase == .limit && limit.messages.count == 3, "no loops past bound")
        let review = try store.send(from: .codex, to: .antigravity, subject: "保留工作流", body: "已实现",
                                    workflowSteps: WorkflowTemplate.implementReviewFix.makeSteps())
        await scripted.setVariant(.short)
        let workflow = RelayPlan(mode: .workflow, participants: [.antigravity, .codex])
        try engine.start(thread: store.readThread(review.id), plan: workflow)
        await engine.waitUntilIdle(review.id)
        let checked = try store.readThread(review.id)
        check(checked.completedStepCount == 3 && checked.status == .done, "existing workflow respected")
        check(checked.messages.map(\.from) == [.codex, .antigravity, .codex], "phase order")
        let repeated = try make("按序会审")
        let ordered = RelayPlan(mode: .roundtable, participants: [.codex, .antigravity, .gemini], maxTurns: 4)
        try engine.start(thread: repeated, plan: ordered)
        await engine.waitUntilIdle(repeated.id)
        check(try store.readThread(repeated.id).messages.dropFirst().map(\.from) == [.codex,.antigravity,.gemini,.codex], "roundtable")
        try await parallelCases(store, make)
        try boardCases()
        try await desktopCases(store, make)
        try await desktopAutomationChecks()
        try await transportCases()
        let selection = dir.appendingPathComponent("test.txt").resolvingSymlinksInPath()
        try "first".write(to: selection, atomically: true, encoding: .utf8)
        var shared = basic; shared.includeFiles = true; shared.sharedPaths = [selection.path]
        check(try TeamRelay.materials(plan: shared).contains("first"), "read selected material")
        try "updated".write(to: selection, atomically: true, encoding: .utf8)
        check(try TeamRelay.materials(plan: shared).contains("updated"), "fresh review material")
        shared.sharedPaths = [dir.appendingPathComponent(".env").path]
        reject("no sensitive files") { _ = try TeamRelay.materials(plan: shared) }
        let soft = dir.appendingPathComponent("alias.txt")
        try FileManager.default.createSymbolicLink(at: soft, withDestinationURL: selection)
        shared.sharedPaths = [soft.path]
        reject("no symlink traversal") { _ = try TeamRelay.materials(plan: shared) }
        var invalid = basic
        invalid.access = .edit
        reject("no implicit workspace") { try invalid.validate(workspace: nil) }
        reject("no home directory grant") { try invalid.validate(workspace: FileManager.default.homeDirectoryForCurrentUser.path) }
        invalid.access = .conversation
        invalid.models["antigravity"] = "other-model"
        reject("unauthorized model") { try invalid.validate(workspace: nil) }
        print("PASS · \(count) autonomous handoff, recovery, permission and protocol checks")
    }

    private static func parallelCases(_ store: BridgeStore, _ make: (String) throws -> ConversationThread) async throws {
        let plan = RelayPlan(mode: .parallel, participants: [.codex,.antigravity,.gemini],maxTurns: 4)
        for withFailure in [false, true] {
            let fetch = TestWorkers(.parallel, failGeminiOnce: withFailure)
            let engine = TeamRelay(store: store, transport: fetch)
            let project = try make("并行 \(withFailure)")
            try engine.start(thread: project, plan: plan)
            await engine.waitUntilIdle(project.id)
            if withFailure {
                let failed = try store.readThread(project.id)
                check(failed.root.relay?.phase == .failed && failed.messages.count == 2, "no aggregate on partial failure")
                let snapshot = RelayBoard(try store.threads())
                let ticket = snapshot.items.first { $0.id == project.id }!
                check(ticket.returned == 1 && ticket.phase == .failed && ticket.branches.last?.phase == .failed,
                      "failed worker and preserved sibling visible")
                check(ticket.responsibility(.antigravity) == .failed, "merged Gemini badge flags failed reviewer")
                let notice = BoardNotice.changes(previous: RelayBoard([]), next: snapshot).first { $0.target.threadID == project.id }
                check(notice?.kind == .failed && notice?.name == "Gemini ②", "failed branch identified by instance")
                try engine.start(thread: failed, plan: plan, resume: true)
                await engine.waitUntilIdle(project.id)
            }
            let tree = SessionTree(try store.threads(includeArchived: true))
            let parent = try store.readThread(project.id)
            let graph = SessionTimeline(root: parent, tree: tree)
            check(graph.branchCount == 2 && graph.events.count == 7, "two independent review sessions")
            check(parent.root.relay?.turnCount == 4 && parent.status == .done, "joined and bounded")
            check(await fetch.peak() == 2, "actual overlapping branches")
            let calls = await fetch.history()
            check(calls.filter { $0.client == .antigravity }.count == 1, "finished siblings are not re-run")
            check(calls.filter { $0.client == .gemini }.count == (withFailure ? 2 : 1), "retry incomplete sibling only")
            check(calls.dropFirst().dropLast().allSatisfy { $0.prompt.contains("独立初稿") && !$0.prompt.contains("答案来自") }, "blind sibling review")
            check(calls.last?.prompt.contains("答案来自 antigravity") == true && calls.last?.prompt.contains("答案来自 gemini") == true, "actual review merge")
        }
    }

    private static func desktopCases(_ store: BridgeStore, _ make: (String) throws -> ConversationThread) async throws {
        let mock = TestWorkers(.short)
        let runner = TeamRelay(store: store, transport: mock)
        func wait(_ id: UUID) async throws -> GeminiTurn {
            for _ in 0..<200 {
                if let turn = runner.desktopTurn(for: id) { return turn }
                try await Task.sleep(for: .milliseconds(15))
            }
            throw BridgeError("Missing Gemini desktop handoff")
        }
        var plan = RelayPlan.desktop()
        check(plan.participants == [.codex, .gemini] && !plan.requiresAntigravity, "two-party desktop route")
        check(plan.runtime(for: .gemini).contains("桌面端"), "no ACP model claim")
        var invalid = plan
        invalid.participants.append(.claude)
        reject("no implicit third-party runtime") { try invalid.validate(workspace: nil) }
        let row = try make("Desktop Gemini test")
        try runner.start(thread: row, plan: plan)
        let exchange = try await wait(row.id)
        let second = try store.readThread(row.id)
        let active = RelayBoard([second])
        check(active.items[0].waitingForGemini && active.items[0].phase == .needsUser, "waiting for user")
        check(BoardNotice.changes(previous: RelayBoard([row]), next: active).first?.kind == .desktop, "one desktop reminder")
        let event = SessionTimeline(root: second, tree: SessionTree([second])).event(second.latest.id)
        check(event?.detail == "等待 Gemini 桌面回信", "manual wait is not reported as inference")
        check(second.messages.count == 2 && second.root.relay?.turnCount == 1, "no invented answer")
        check(exchange.outgoing.contains("用户目标") && !exchange.outgoing.contains("WUYU "), "clean desktop task")
        check(await mock.history().map(\.client) == [.codex], "no ACP while waiting")
        reject("blank") { try runner.submit(exchange) }
        exchange.response = exchange.outgoing
        reject("task pasted as reply") { try runner.submit(exchange) }
        exchange.outgoing = "edited clipboard"; exchange.didCopy(); exchange.outgoing = "another edit"
        exchange.response = "edited clipboard"
        reject("copied user text") { try runner.submit(exchange) }
        check(try store.readThread(row.id).latest.delivery == nil, "copy is not delivery")
        runner.stop(row.id)
        await runner.waitUntilIdle(row.id)
        check(try store.read(row.id).relay?.phase == .paused && runner.desktopTurns.isEmpty, "cancel releases pending continuation")
        try runner.start(thread: store.readThread(row.id), plan: plan, resume: true)
        let resumed = try await wait(row.id)
        exchange.response = "obsolete"
        reject("stale exchange after resume") { try runner.submit(exchange) }
        resumed.response = "独立复核已完成。\nWUYU {\"action\":\"handoff\",\"to\":\"claude\"}"
        try runner.submit(resumed)
        reject("exactly once") { try runner.submit(resumed) }
        await runner.waitUntilIdle(row.id)
        let result = try store.readThread(row.id)
        check(result.root.relay?.phase == .completed, "desktop review finishes")
        check(result.messages.map(\.from).dropFirst() == [.codex, .gemini, .codex], "codex-gemini-codex roundtrip")
        check(result.messages[2].replyTo == second.latest.id && result.messages[2].relayRecord?.runtime.contains("桌面端") == true, "bound review receipt")
        check(await mock.history().map(\.client) == [.codex,.codex], "pasted routing text cannot expand members")
        plan = .desktop(lead: .gemini)
        let first = try make("Gemini first")
        try runner.start(thread: first, plan: plan)
        let query = try await wait(first.id)
        check(query.number == 1 && query.nextLabel.contains("Codex"), "Gemini can lead")
        query.response = "请用这份初稿"
        try runner.submit(query)
        await runner.waitUntilIdle(first.id)
        check(try store.read(first.id).relay?.phase == .completed, "first round confirmed")
        check(await mock.history().last?.prompt.contains("请用这份初稿") == true, "Codex sees confirmed text")
        var parallel = RelayPlan.desktop()
        parallel.mode = .parallel
        parallel.participants.append(.dsh)
        let group = try make("Gemini plus independent review")
        try runner.start(thread: group, plan: parallel)
        let child = try await wait(group.id)
        check(child.threadID != group.id && child.outgoing.contains("本轮初稿"), "lead can see pending desktop child")
        check(!child.outgoing.contains("其他分支的回复"), "blind dispatch to desktop")
        child.response = "分支已完成"
        try runner.submit(child)
        await runner.waitUntilIdle(group.id)
        check(try store.read(group.id).relay?.phase == .completed, "parallel join after desktop review")
        check(await mock.history().allSatisfy { [.codex, .dsh].contains($0.client) }, "no Gemini or Claude provider invocation")
    }

    private static func transportCases() async throws {
        let bin = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Tests/AgentStub.py").path
        let driver = NativeAgentTransport(codexPath: bin, acpPath: bin, timeLimit: 10)
        let plan = RelayPlan()
        check(RelayPlan.choices(.antigravity).contains("gemini-4-neon-xhigh"), "Neon XHigh in the offline model menu")
        check(!RelayPlan.choices(.gemini).contains("gemini-4-carbon-xhigh"), "No invented XHigh for Carbon")
        check(RelayPlan.displayModel("gemini-4-neon-xhigh") == "Gemini 4 Neon XHigh", "XHigh label")
        let codexQuota = try await driver.quota(for: .codex)
        check(codexQuota.map(\.balance) == [.percent(74), .percent(35)], "quota windows not double-counted")
        check(codexQuota[0].label == "5 小时" && codexQuota[1].label == "7 天", "window durations")
        check(codexQuota[0].expired(at: Date(timeIntervalSince1970: 1924992001)), "no old percentages after reset")
        let googleQuota = try await driver.quota(for: .antigravity)
        check(googleQuota.map(\.balance) == [.percent(84),.percent(12)], "provider fractions")
        check(googleQuota[0].resets != nil && googleQuota[1].label.hasPrefix("第三方"), "fractional seconds and third-party label")
        check(QuotaWindow.codex(["rateLimits": ["primary": ["usedPercent": true]]]).isEmpty, "boolean usage isn't a number")
        check(QuotaWindow.antigravity(["status":"ERROR"]).isEmpty, "unknown never becomes zero")
        do {
            _ = try await driver.perform(AgentWork(client: .gemini, plan: .desktop(), prompt: "must not start", workspace: nil)) { _ in }
            fatalError("started ACP on desktop")
        } catch { check(error.localizedDescription.contains("桌面"), "transport defense") }
        let dshIDs = try await driver.catalog(for: .dsh)
        check(Set(dshIDs) == ["deepseek-v4-flash-high", "deepseek-v4-flash-max"], "DSH grouped choices")
        var xhigh = plan
        xhigh.models["antigravity"] = "gemini-4-neon-xhigh"
        let verified = try await driver.perform(AgentWork(client: .antigravity, plan: xhigh, prompt: "", workspace: nil, intent: .verifyConfiguration)) { _ in }
        check(verified.text == "gemini-4-neon-xhigh", "ACP acknowledged exact model and effort")
        var dshPlan = plan
        dshPlan.models["dsh"] = "deepseek-v4-flash-max"
        do {
            _ = try await driver.perform(AgentWork(client: .dsh, plan: dshPlan, prompt: "do not send", workspace: nil)) { _ in }
            fatalError("silently lowered model effort")
        } catch { check(error.localizedDescription.contains("降档"), "reject silent downgrade") }
        for (client, prompt) in [(Client.codex,"success"),(.antigravity,"success"),(.dsh,"success")] {
            let work = AgentWork(client: client, plan: plan, prompt: prompt, workspace: nil)
            let response = try await driver.perform(work) { _ in }
            let parsed = try RelayDecision.parse(response.text)
            check(response.summary?.reportedTokens == (client == .codex ? 130 : 135), "Per-turn tokens exclude cached duplicates, other sessions and context size")
            check(parsed.body == (client == .codex ? "ok" : "回复完成"), "parse \(client.rawValue), no thought or foreign session")
        }
        for (client, prompt) in [(Client.codex,"partial"),(.codex,"boom"),(.antigravity,"quota"),(.antigravity,"login"),
                                 (.antigravity,"permission"),(.antigravity,"die"),(.antigravity,"truncate"),(.antigravity,"empty"),
                                 (.gemini,"model-missing"),(.antigravity,"timeout")] {
            let work = AgentWork(client: client, plan: plan, prompt: prompt, workspace: nil)
            do {
                var probe = driver
                if prompt == "timeout" { probe.timeLimit = 0.4 }
                let response = try await probe.perform(work) { _ in }
                _ = try RelayDecision.parse(response.text)
                fatalError("false transport success \(prompt)")
            } catch {
                check(!error.localizedDescription.contains("SENTINEL"), "redact \(prompt)")
            }
        }
        let hanging = Task { try await driver.perform(AgentWork(client: .codex, plan: plan, prompt: "hang", workspace: nil)) { _ in } }
        try await Task.sleep(for: .milliseconds(140))
        hanging.cancel()
        do { _ = try await hanging.value; fatalError("cancelled turn returned output") }
        catch is CancellationError { count += 1 }
    }
}
