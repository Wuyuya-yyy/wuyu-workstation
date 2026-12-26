import Foundation

/// Protocol double. This file must never create a real Gemini window.
private actor DesktopDouble: GeminiDesktopChannel {
    enum ResultStyle { case success, permission, absent, lost, delayed, mismatched, quota, blank, noSubmit }
    let style: ResultStyle
    var submitted = [UUID]()
    var requests = [DesktopRequest]()
    var retired = [UUID]()
    init(_ style: ResultStyle) { self.style = style }
    func exchange(_ request: DesktopRequest, beforeSubmit: @MainActor @Sendable () throws -> Void,
                  progress: @MainActor @Sendable (DesktopStep) -> Void) async throws -> String {
        requests.append(request)
        if style == .permission && requests.count == 1 { throw DesktopIssue.permission }
        if !request.resuming && style != .noSubmit {
            try await beforeSubmit()
            submitted.append(request.id)
            await progress(.submitted)
        }
        if style == .absent { throw DesktopIssue.notFound }
        if !request.resuming {
            if style == .lost { throw DesktopIssue.unknownDelivery }
            if style == .delayed { try await Task.sleep(for: .seconds(16)) }
        }
        if style == .mismatched { return "WYBEGINWRONG\nOther window\nWYENDWRONG" }
        if style == .blank { return request.prompt }
        if style == .quota { return "\(request.begin)\nQuota exceeded\n\(request.end)" }
        let fence = String(repeating: "\u{60}", count: 3)
        return "\(request.begin)\n### 格式复核\n**45**\n\(fence)python\nprint(45)\n\n\(fence)\n\(request.end)"
    }
    func release(_ id: UUID) async { retired.append(id) }
}

private actor DesktopCodex: AgentTransport {
    var history = [AgentWork]()
    func perform(_ work: AgentWork, progress: @escaping @Sendable (AgentProgress) -> Void) async throws -> AgentAnswer {
        precondition(work.client == .codex || work.client == .dsh, "desktop routed to ACP")
        history.append(work)
        return AgentAnswer(text: "第 \(history.count) 份草稿\nWUYU {\"action\":\"finish\"}", runtime: work.client.label)
    }
}

extension RelayChecks {
    private static func awaitCard(_ engine: TeamRelay, _ id: UUID) async throws -> GeminiTurn {
        for _ in 0..<250 {
            if let turn = engine.desktopTurn(for: id) { return turn }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw BridgeError("Expected fallback card")
    }

    static func desktopAutomationChecks() async throws {
        let flags: [Bool?] = [nil,false,true]
        for front in flags {
            for hidden in flags {
                for visible in [true,false] {
                    for role in ["AXWindow","AXSheet","AXDialog",""] {
                        let permitted = QuietGemini.allowed(front: front, hidden: hidden, visible: visible, windowRole: role)
                        check(permitted == (front == false && hidden == true && !visible && role == "AXWindow"),
                              "unknown, visible, foreground, and non-chat surfaces fail closed")
                    }
                }
            }
        }
        let identity = UUID()
        let test = DesktopRequest(id: identity, text: "只读校核", timeout: 20, resuming: false)
        let block = "\(test.begin)\n正文 45\n\(test.end)"
        let fence = String(repeating: "\u{60}", count: 3)
        let code = "### 格式复核\n**45**\n\(fence)python\nprint(45)\n\n\(fence)"
        let rich = "\(test.begin)\n\(code)\n\(test.end)\n"
        let plain = "\(test.begin)\n格式复核\n45\n\u{FFFC}\n\(test.end)"
        let wrong = DesktopRequest(id: UUID(), text: "只读校核", timeout: 20, resuming: false)
        check(test.receipt(from: block) == "正文 45", "decode answer only")
        check(test.receipt(from: rich) == code, "AXDescription preserves code fences")
        check(test.receipt(from: block.replacingOccurrences(of: "\n", with: "\r\n")) == "正文 45", "CRLF")
        check(test.receipt(from: plain) == nil, "attachment replacement character is not source")
        check(wrong.receipt(from: block) == nil, "nonce isolation")
        let big = String(repeating: "行：保持缩进\n  return 42\n", count: 2300)
        check(test.receipt(from: "\(test.begin)\n\(big)\(test.end)") == String(big.dropLast()), "large answer")
        for bad in [test.prompt,"",test.text,test.begin,test.end,block+block,
                    "\(test.begin)\n\n\(test.end)",block+"\nextra","prelude\n"+block,
                    "\(test.begin)\n\(test.text)\n\(test.end)","\(test.begin)\n\(String(repeating:"X",count:BridgeStore.maxBodyBytes+1))\n\(test.end)"] {
            check(test.receipt(from: bad) == nil, "reject partial, wrong, duplicate, empty or oversized")
        }
        check(DesktopSnapshot(fragments:[test.prompt,block]).matched(test) == block, "ignore question echoes")
        check(DesktopSnapshot(fragments:[test.begin,"正文 45",test.end]).matched(test) == block, "fragmented content")
        check(DesktopSnapshot(fragments:[rich,block]).matched(test) == nil, "ambiguous replies")
        check(DesktopSnapshot(fragments:[block], changed:true).matched(test) == nil, "changed conversation")
        var stable = DesktopReceiptGate()
        check(stable.observe(block, finished: false, at: 0) == nil, "partial streaming")
        check(stable.observe(block, finished: true, at: 0.1) == nil, "first observation")
        check(stable.observe(rich, finished: true, at: 1) == nil, "another update resets dwell")
        check(stable.observe(rich, finished: false, at: 2) == nil, "still loading")
        check(stable.observe(rich, finished: true, at: 3) == nil, "restart observation")
        check(stable.observe(rich, finished: true, at: 3.5) == nil, "do not accept too early")
        check(stable.observe(rich, finished: true, at: 3.7) == rich, "settled")
        let manual = RelayPlan.desktop()
        let previous = try JSONDecoder().decode(RelayPlan.self, from: JSONEncoder().encode(manual))
        check(!previous.autoDesktop, "old plans keep manual consent")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wuyu-Desktop-\(UUID())")
        let store = BridgeStore(directory: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try store.prepareDirectory()
        do {
            let lease = try QuietGeminiLease(directory: root)
            withExtendedLifetime(lease) {
                reject("another process cannot bind the same composer") { _ = try QuietGeminiLease(directory: root) }
            }
        }
        _ = try QuietGeminiLease(directory: root)
        check(true, "composer can be reused when released")
        func row(_ title: String, _ lead: Client = .codex) throws -> ConversationThread {
            let packet = try store.send(from: lead == .codex ? .gemini : .codex, to: lead, subject: title,
                                        body: "校验 45", workspacePath: "/PRIVATE_CONTEXT", author: .user)
            return try store.readThread(packet.id)
        }
        let plan = RelayPlan.desktop(automatic: true)
        check(plan.autoDesktop && !plan.requiresAntigravity && plan.quietHandoff, "automatic desktop is always quiet")
        var badPlan = plan
        badPlan.desktopGemini = nil
        reject("ACP cannot be implicitly enabled") { try badPlan.validate(workspace: nil) }
        let ready = try row("桌面接力")
        let codex = DesktopCodex()
        let app = DesktopDouble(.success)
        let relay = TeamRelay(store: store, transport: codex, gemini: app)
        try relay.start(thread: ready, plan: plan)
        await relay.waitUntilIdle(ready.id)
        let result = try store.readThread(ready.id)
        check(result.messages.count == 4 && result.root.relay?.phase == .completed, "full relay completed")
        check(result.messages[2].body == code && result.messages[2].relayRecord?.runtime == plan.runtime(for: .gemini), "desktop receipt")
        check(result.messages[2].replyTo == result.messages[1].id && result.latest.replyTo == result.messages[2].id, "packet lineage")
        check(result.root.relay?.desktopAttempt == nil && result.root.relay?.desktopHelp == nil, "leave no attempt on next turn")
        let calls = await codex.history
        check(calls.count == 2 && calls.last!.prompt.contains(code) && !calls.last!.prompt.contains("WYBEGIN"), "clean return to Codex")
        let gem = await app.requests
        check(gem.count == 1 && gem[0].text.contains("第 1 份草稿") && !gem[0].text.contains("PRIVATE_CONTEXT"), "only authorized context")
        check(await app.retired == [gem[0].id], "release window after durable receipt")
        let first = try row("桌面发起", .gemini)
        try relay.start(thread: first, plan: .desktop(lead: .gemini, automatic: true))
        await relay.waitUntilIdle(first.id)
        check(try store.read(first.id).relay?.phase == .completed, "desktop leads")
        for style: DesktopDouble.ResultStyle in [.permission,.lost,.absent,.mismatched,.quota,.blank,.noSubmit] {
            let thread = try row("接管 \(style)")
            let channel = DesktopDouble(style)
            let engine = TeamRelay(store: store, transport: DesktopCodex(), gemini: channel)
            try engine.start(thread: thread, plan: plan)
            let turn = try await awaitCard(engine, thread.id)
            let saved = try store.readThread(thread.id)
            check(saved.messages.count == 2 && saved.root.relay?.waitingForDesktop == true, "fallback is not success")
            check(turn.help != nil && turn.canRetry && saved.root.relay?.desktopHelp != nil, "visible recovery state")
            if let state = saved.root.relay, state.desktopAttempt != nil {
                reject("repeat hard stop") { try store.recordGeminiStep(threadID: thread.id, state: state, attempt: UUID()) }
            }
            if style == .lost || style == .permission {
                try engine.retryDesktop(turn)
                reject("already retried") { try engine.retryDesktop(turn) }
                await engine.waitUntilIdle(thread.id)
                let retried = await channel.requests
                check(retried.count == 2 && retried[1].resuming == (style == .lost), "only observe after a possible send")
                check(await channel.submitted.count == 1, "no double press")
                check(try store.read(thread.id).relay?.phase == .completed, "recovered")
            } else {
                turn.response = "人工检查"
                reject("no auto after manual edit") { try engine.retryDesktop(turn) }
                try engine.submit(turn)
                await engine.waitUntilIdle(thread.id)
                let accepted = try store.readThread(thread.id).messages[2]
                check(accepted.relayRecord?.runtime.contains("人工确认") == true, "manual attribution")
            }
        }

        let interrupted = try row("发送后暂停")
        let pending = DesktopDouble(.delayed)
        let task = TeamRelay(store: store, transport: DesktopCodex(), gemini: pending)
        try task.start(thread: interrupted, plan: plan)
        for _ in 0..<200 {
            if await !pending.submitted.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        task.stop(interrupted.id)
        await task.waitUntilIdle(interrupted.id)
        let paused = try store.readThread(interrupted.id)
        check(paused.root.relay?.desktopAttempt != nil && paused.root.relay?.phase == .paused, "preserve send across pause")
        try task.start(thread: paused, plan: plan, resume: true)
        await task.waitUntilIdle(interrupted.id)
        check(await pending.submitted.count == 1, "resume never sends twice")
        check(try store.read(interrupted.id).relay?.phase == .completed, "resumed observation")
        let crash = try row("重启保护", .gemini)
        let desktopFirst = RelayPlan.desktop(lead: .gemini, automatic: true)
        let original = try store.beginRelay(threadID: crash.id, expectedLatest: crash.latest.id, plan: desktopFirst, resuming: false)
        try store.recordGeminiStep(threadID: crash.id, state: original, attempt: UUID())
        let fresh = DesktopDouble(.absent)
        let restart = TeamRelay(store: store, transport: DesktopCodex(), gemini: fresh)
        restart.recoverInterrupted(try store.threads())
        check(await fresh.requests.isEmpty, "no work at startup")
        try restart.start(thread: store.readThread(crash.id), plan: desktopFirst, resume: true)
        let takeover = try await awaitCard(restart, crash.id)
        check(takeover.sendAttempt != nil && takeover.help != nil, "relaunch without a bound window")
        check(await fresh.submitted.isEmpty, "relaunch cannot repost")
        restart.stop(crash.id)
        await restart.waitUntilIdle(crash.id)
    }
}
