import Foundation

extension RelayChecks {
    static func boardCases() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tour = RelayTour(now: now)
        let stages = tour.stages.map { RelayBoard($0.threads) }
        for (i, board) in stages.enumerated() {
            check(board.items.count == 1 && board.pending == (i == 3 ? 0 : 1), "one task per team")
            let item = board.items[0]
            check(item.branches.count == 2 && item.returned == min(i,2), "join progress \(i)")
            check(item.name(.antigravity) == "Gemini ①" && item.name(.gemini) == "Gemini ②", "separate voices")
            check(item.involves(.gemini) && item.involves(.antigravity) && !item.involves(.dsh), "combined Google filter")
            check(board.activity(for: nil, now: now).replies == i + 1, "replies including forks once")
            check(board.activity(for: .antigravity, now: now).replies == min(i, 2), "two workers combined")
            check(board.activity(for: nil, now: now).reporting == 0, "no estimates")
            check(board.activity(for: nil, now: now.addingTimeInterval(86_400)).replies == 0, "rolling boundary")
            check(BoardNotice.changes(previous: board, next: board).isEmpty, "repeat refresh is quiet")
            if i > 0 {
                let events = BoardNotice.changes(previous: stages[i-1], next: board)
                check(events.count == (i == 3 ? 1 : 0), "branch replies never flood")
                if i == 3 { check(events.first?.kind == .finished && events.first?.target == item.latest, "jump to final") }
            }
        }
        check(stages[1].badge(for: .antigravity) == .working && stages[1].badge(for: .codex) == nil,
              "lead waits while reviewer works")
        check(stages[2].badge(for: .codex) == .working && stages[2].badge(for: .gemini) == nil, "lead owns join")
        let sample = stages[1].items[0]
        let fork = BoardTarget(sample.fork!)
        let pair = ReviewPair(fork, tree: SessionTree(tour.stages[1].threads))
        check(pair?.lanes.map(\.phase) == [.done, .working], "two different return states")
        check(ReviewPair(BoardTarget(sample.thread.root), tree: SessionTree(tour.stages[1].threads)) == nil, "only the fork opens comparison")
        let branch = stages[1].items[0].branches[0]
        check(branch.target?.threadID == branch.id && branch.target?.packetID == branch.thread?.latest.id, "exact branch target")
        var oldPackets = tour.stages[3].threads.flatMap(\.messages)
        for index in oldPackets.indices where oldPackets[index].relayRecord?.action == "review_return" {
            let old = oldPackets[index].relayRecord!
            oldPackets[index].relayRecord = RelayRecord(runID: old.runID, turn: old.turn, runtime: old.runtime, target: nil,
                                                         question: nil, action: "finish", seconds: old.seconds, reason: nil)
        }
        let oldPair = ReviewPair(fork, tree: SessionTree(BridgeStore.assemble(oldPackets)))
        check(oldPair?.lanes.allSatisfy { $0.phase == .done } == true, "legacy finish returns in old archives")
        let trimmed = RelayBoard(tour.stages[3].threads.filter { $0.id != branch.id })
        check(trimmed.items[0].branches[0].phase == .missing && trimmed.items[0].branches[0].target == nil,
              "deleted child is not actionable")
        var wrong = tour.stages[1].threads.flatMap(\.messages)
        if let index = wrong.firstIndex(where: { $0.id == branch.id }) { wrong[index].parentPacketID = UUID() }
        let mislinked = RelayBoard(BridgeStore.assemble(wrong))
        check(mislinked.items.count == 2 && mislinked.items.first { $0.id == stages[1].items[0].id }?.branches[0].target == nil,
              "do not infer links from a matching job name or id")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Wuyu-Board-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = BridgeStore(directory: temp)
        func board() throws -> RelayBoard { RelayBoard(try store.threads(includeArchived: true)) }
        let empty = try board()
        let request = try store.send(from: .claude, to: .codex, subject: "PRIVATE_TITLE", body: "PRIVATE_REQUEST",
                                     workspacePath: "/PRIVATE_FOLDER", attachedFiles: ["/PRIVATE_FILE"], author: .user)
        let first = try board()
        check(!first.items[0].involves(.claude) && first.items[0].involves(.codex), "user placeholder is not an agent")
        check(BoardNotice.changes(previous: empty, next: first).isEmpty, "new task is not a reply")
        try store.recordDelivery(request.id, state: .failed, detail: "unreachable")
        let failure = try board()
        check(BoardNotice.changes(previous: first, next: failure).first?.kind == .deliveredFailure, "status-only failure")
        try store.recordDelivery(request.id, state: .delivered)
        var usage = RunSummary()
        usage.codexUsage(["input_tokens": 500, "cached_input_tokens": 410, "output_tokens": 200])
        let draft = try store.reply(to: request.id, from: .codex, body: "PRIVATE_ANSWER", runSummary: usage)
        let replied = try board()
        check(replied.activity(for: nil).tokens == 700, "usage survives persistence")
        check(BoardNotice.changes(previous: failure, next: replied).first?.kind == .reply, "manual reply")
        _ = try store.updateStatus(threadOrPacketId: request.id, status: .archived)
        check(try board().items.isEmpty, "exclude archive")
        _ = try store.updateStatus(threadOrPacketId: request.id, status: .replied)
        check(BoardNotice.changes(previous: empty, next: try board(), known: [request.id, draft.id]).isEmpty, "restore is quiet")
        let next = try store.send(from: .codex, to: .gemini, subject: "OTHER_PRIVATE_TITLE",
                                  body: "SECOND", workspacePath: "/SECOND_PRIVATE_FOLDER", author: .user)
        var clip = RelayExcerpt(draft)
        clip.text = "REVIEWED_ONLY"
        let other = RelayExcerpt(next)
        let text = try RelayExcerpt.assemble(goal: "汇总", excerpts: [clip,other])
        check(!text.contains("PRIVATE") && !text.contains(request.id.uuidString) &&
              text.contains("REVIEWED_ONLY") && text.contains("SECOND"), "only explicitly edited text")
        check(text.range(of: "REVIEWED_ONLY")!.lowerBound < text.range(of: "SECOND")!.lowerBound, "pick order")
        reject("duplicate selections") { _ = try RelayExcerpt.assemble(goal: "汇总", excerpts: [clip,clip]) }
        reject("empty instructions") { _ = try RelayExcerpt.assemble(goal: "\n ", excerpts: [clip]) }
        clip.text = ""
        reject("empty selection text") { _ = try RelayExcerpt.assemble(goal: "汇总", excerpts: [clip]) }
        clip.text = String(repeating: "测", count: RelayExcerpt.maxCharacters)
        reject("no silent clipping") { _ = try RelayExcerpt.assemble(goal: "汇总", excerpts: [clip]) }
        let old = try JSONDecoder().decode(RunSummary.self, from: Data(#"{"commands":0,"nonzeroExits":0,"changedFiles":[]}"#.utf8))
        check(old.reportedTokens == nil && old.label.isEmpty, "read old run metadata")
        var invalid = RunSummary()
        for n: Any in [true, 1.25, -1, 4_000_000_000_000, "12", NSNull()] as [Any] {
            invalid.codexUsage(["input_tokens": n, "output_tokens": 0])
            invalid.acpUsage(["totalTokens": n])
            check(invalid.reportedTokens == nil, "ignore malformed usage \(n)")
        }
        invalid.acpUsage(["totalTokens": 0])
        check(invalid.reportedTokens == 0, "explicit zero is known")
    }
}
