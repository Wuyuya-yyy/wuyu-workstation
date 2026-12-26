import Foundation

/// Four read-only snapshots of one fork and join. The IDs are stable while
/// stepping through a tour. No store, account or transport is involved.
struct RelayTour: Sendable {
    let stages: [SessionPreview]
    static let titles = ["分派复核", "收到首份回信", "交回负责人", "汇总完成"]

    init(now: Date = Date()) {
        let plan = RelayPlan(mode: .parallel, models: ["antigravity": "gemini-4-neon-xhigh"])
        let jobs = [
            RelayBranch(id: UUID(), to: .antigravity, task: "核对封面和目录的页码。"),
            RelayBranch(id: UUID(), to: .gemini, task: "验证跨页批注和空白页。")
        ]
        let rootID = UUID(), splitID = UUID(), finalID = UUID()
        let replies = [UUID(), UUID()]
        let subject = "让论文批注能跳回原页"
        func date(_ offset: Int) -> Date { now.addingTimeInterval(Double(offset - 118)) }
        let request = Packet(id: rootID, createdAt: date(0), from: .antigravity, to: .codex,
                             subject: subject, body: "导出论文批注，点页码时要回到原文。请分两路检查，再合并建议。",
                             replyTo: nil, threadId: rootID, status: .inProgress, templateId: "team", author: .user)
        let base = RelayCheckpoint(plan: plan, latest: request)
        let split = Packet(id: splitID, createdAt: date(24), from: .codex, to: .antigravity,
                           subject: subject, body: "按阅读顺序列出批注，显示印刷页码，用 PDF 页序定位。请分别核对页码映射和跨页跳转。",
                           replyTo: rootID, threadId: rootID, author: .agent,
                           relayRecord: RelayRecord(runID: base.id, turn: 1, runtime: "Codex CLI", target: nil,
                                                    question: nil, action: "parallel", seconds: 24, reason: nil,
                                                    branches: jobs, actorName: "Codex"))
        let answer = Packet(id: finalID, createdAt: date(117), from: .codex, to: .gemini,
                            subject: subject, body: "保留印刷页码，按 PDF 页序定位。跨页批注保留两个跳转链接，空白页跳过。",
                            replyTo: splitID, threadId: rootID, author: .agent,
                            relayRecord: RelayRecord(runID: base.id, turn: 4, runtime: "Codex CLI", target: nil,
                                                     question: nil, action: "finish", seconds: 31, reason: nil, actorName: "Codex"))
        stages = (0...3).map { stage in
            var root = request, state = base
            let done = stage == 3
            state.next = done ? nil : .codex
            state.turnCount = [1, 1, 3, 4][stage]
            state.phase = done ? .completed : .running
            state.updatedAt = date([24, 52, 86, 117][stage])
            state.lastPacketID = done ? finalID : splitID
            state.participantsUsed = stage >= 2 ? plan.participants : [.codex]
            if stage < 2 { state.outstanding = jobs }
            else { state.received = jobs.map(\.id) }
            if stage == 2 { state.question = "两份意见都已交回，正在合并页码与跨页跳转方案。" }
            root.relay = state
            root.status = done ? .done : .inProgress
            var packets = [root, split]
            for (i, job) in jobs.enumerated() {
                let returned = stage > i
                let end = i == 0 ? 52 : 86
                let name = plan.name(job.to)
                var child = Packet(id: job.id, createdAt: date(25), from: .codex, to: job.to,
                                   subject: i == 0 ? "封面与目录" : "跨页与空白页", body: job.task,
                                   replyTo: nil, threadId: job.id, status: returned ? .done : .inProgress,
                                   templateId: "relay_review", parentPacketID: splitID, author: .agent)
                var lane = RelayCheckpoint(plan: RelayPlan(mode: .workflow, participants: [job.to, .codex]), latest: child)
                lane.updatedAt = date(returned ? end : 25)
                if returned {
                    lane.phase = .completed
                    lane.next = nil
                    lane.lastPacketID = replies[i]
                    lane.turnCount = 1
                    packets.append(Packet(id: replies[i], createdAt: date(end), from: job.to, to: .codex,
                                          subject: child.subject,
                                          body: i == 0 ? "封面不印页码，目录保留印刷页码，链接按 PDF 页序。" : "跨页批注应保留两个链接，空白页无需导出。",
                                          replyTo: job.id, threadId: job.id, author: .agent,
                                          relayRecord: RelayRecord(runID: lane.id, turn: 1, runtime: plan.runtime(for: job.to),
                                                                   target: .codex, question: nil, action: "review_return",
                                                                   seconds: Double(end - 25), reason: nil, actorName: name)))
                }
                child.relay = lane
                packets.append(child)
            }
            if done { packets.append(answer) }
            return SessionPreview(source: nil, threads: BridgeStore.assemble(packets, includeArchived: true),
                                  initialID: rootID, omittedLargeLines: 0)
        }
    }
}
