import AppKit
import Foundation

/// A per-session OS lock dies with the owning app. Another open copy cannot race a
/// live handoff. Stale "running" metadata is never interpreted as permission to run.
private final class RelayLease {
    private let fd: Int32
    init(store: BridgeStore, threadID: UUID) throws {
        try store.prepareDirectory()
        let path = store.directory.appendingPathComponent(".relay-\(threadID.uuidString).lock").path
        let handle = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { throw BridgeError("无法创建本地协作锁。") }
        guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
            close(handle)
            throw BridgeError("已有另一个工作站实例正在处理这个会话。")
        }
        fd = handle
    }
    deinit { close(fd) }
}

struct RelayLive: Equatable, Sendable {
    let runID: UUID
    var client: Client
    var turn: Int
    var limit: Int
    var startedAt: Date
    var text: String
    var accepted = false
    var stopping = false
}

@MainActor
final class TeamRelay: ObservableObject {
    let store: BridgeStore
    let transport: any AgentTransport
    private let gemini: any GeminiDesktopChannel
    @Published private(set) var live: [UUID: RelayLive] = [:]
    @Published private(set) var desktopTurns = [UUID: GeminiTurn]()
    private var replies = [UUID: CheckedContinuation<RelayDecision, Error>]()
    private var tasks = [UUID: Task<Void, Never>]()
    private var workers = [UUID: [UUID]]()
    var onRefresh: (() -> Void)?
    var onFinish: ((UUID, String, Bool) -> Void)?

    init(store: BridgeStore, transport: any AgentTransport = NativeAgentTransport(),
         gemini: any GeminiDesktopChannel = NativeGeminiDesktop.shared) {
        self.store = store
        self.transport = transport
        self.gemini = gemini
    }

    func recoverInterrupted(_ threads: [ConversationThread]) {
        for thread in threads {
            guard let state = thread.root.relay, state.isActive, tasks[thread.id] == nil,
                  let lease = try? RelayLease(store: store, threadID: thread.id) else { continue }
            withExtendedLifetime(lease) {
                try? store.suspendRelay(threadID: thread.id, runID: state.id)
            }
        }
    }

    func start(thread: ConversationThread, plan: RelayPlan, resume: Bool = false) throws {
        try launch(thread: thread, plan: plan, resume: resume, parentContext: nil)
    }

    private func launch(thread: ConversationThread, plan: RelayPlan, resume: Bool, parentContext: String?) throws {
        guard tasks[thread.id] == nil else { throw BridgeError("这条会话正在接力。") }
        let lease = try RelayLease(store: store, threadID: thread.id)
        let project = plan.projectPath ?? thread.workspacePath
        if plan.includeFiles { _ = try Self.materials(plan: plan) }
        let state = try store.beginRelay(threadID: thread.id, expectedLatest: thread.latest.id,
                                         plan: plan, resuming: resume)
        let id = thread.id
        live[id] = RelayLive(runID: state.id, client: state.next ?? plan.lead,
                             turn: state.turnCount + 1, limit: plan.maxTurns, startedAt: Date(), text: "正在准备交接")
        tasks[id] = Task { @MainActor [weak self] in
            defer { withExtendedLifetime(lease) {} }
            await self?.run(id: id, initial: state, project: project, parentContext: parentContext)
        }
        onRefresh?()
    }

    func stop(_ threadID: UUID) {
        guard let task = tasks[threadID] else { return }
        live[threadID]?.stopping = true
        live[threadID]?.text = "正在停止当前运行端…"
        task.cancel()
        replies.removeValue(forKey: threadID)?.resume(throwing: CancellationError())
        desktopTurns[threadID] = nil
        for child in workers[threadID] ?? [] { stop(child) }
    }

    func desktopTurn(for threadID: UUID) -> GeminiTurn? {
        desktopTurns[threadID] ?? workers[threadID]?.compactMap { desktopTurns[$0] }.first
    }

    /// Waiting here suspends a Swift task, not an inference process. Keep the
    /// same lease and packet identity as an automated turn. A cancellation or
    /// relaunch cannot convert clipboard contents into a response.
    private func waitForDesktop(_ turn: GeminiTurn) async throws -> RelayDecision {
        try Task.checkCancellation()
        let id = turn.threadID
        live[id]?.text = turn.help ?? "请打开 Gemini 交接卡，确认发送和回信"
        defer { desktopTurns[id] = nil; replies[id] = nil }
        return try await withCheckedThrowingContinuation { continuation in
            replies[id] = continuation
            desktopTurns[id] = turn
        }
    }

    /// Only the app's native round is automated. A desktop response is always
    /// data: Gemini cannot select a model, approve a tool or widen the plan.
    private func desktopReply(_ turn: GeminiTurn, state: RelayCheckpoint) async throws -> (RelayDecision, String) {
        let manual = "Gemini 桌面端 · 人工确认"
        guard state.plan.autoDesktop else { return (try await waitForDesktop(turn), manual) }
        let id = turn.threadID
        while true {
            try Task.checkCancellation()
            let request = DesktopRequest(id: turn.sendAttempt ?? UUID(), text: turn.initialMessage,
                                         timeout: Double(state.plan.minutesPerTurn * 60),
                                         resuming: turn.sendAttempt != nil)
            do {
                let reply = try await receiveDesktop(request, turn: turn, state: state)
                return (reply, state.plan.runtime(for: .gemini))
            } catch let reason as DesktopIssue {
                try Task.checkCancellation()
                let message = reason.localizedDescription
                try store.recordGeminiStep(threadID: id, state: state, attempt: nil, help: message)
                turn.help = message
                onRefresh?()
                do { return (try await waitForDesktop(turn), manual) }
                catch is DesktopRetry {
                    turn.help = nil
                    onRefresh?()
                }
            }
        }
    }

    private func receiveDesktop(_ request: DesktopRequest, turn: GeminiTurn,
                                state: RelayCheckpoint) async throws -> RelayDecision {
        let id = turn.threadID
        let raw = try await gemini.exchange(request, beforeSubmit: { [weak self] in
            try Task.checkCancellation()
            guard let self, let activity = self.live[id], activity.runID == state.id,
                  activity.turn == turn.number, !activity.stopping, !request.resuming else {
                throw CancellationError()
            }
            // Persist before the irreversible UI action. No uncertain result
            // is retried automatically, even across a crash or explicit resume.
            try self.store.recordGeminiStep(threadID: id, state: state, attempt: request.id)
            turn.sendAttempt = request.id
            self.onRefresh?()
        }, progress: { [weak self] step in
            guard let self, let activity = self.live[id], activity.runID == state.id,
                  activity.turn == turn.number, !activity.stopping else { return }
            self.live[id]?.text = step.rawValue
        })
        try Task.checkCancellation()
        guard turn.sendAttempt == request.id, let text = request.receipt(from: raw),
              text != turn.initialMessage else { throw DesktopIssue.incomplete }
        guard RelayDecision.providerNotice(text) == nil else { throw DesktopIssue.provider }
        return GeminiTurn.returning(text, state: state)
    }

    private struct DesktopRetry: Error {}

    func retryDesktop(_ turn: GeminiTurn) throws {
        let id = turn.threadID
        guard desktopTurns[id]?.id == turn.id, let pending = replies[id], let live = live[id],
              !live.stopping, turn.canRetry, let state = try store.readThread(id).root.relay,
              state.waitingForDesktop, state.plan.autoDesktop, state.id == turn.runID,
              state.lastPacketID == turn.packetID, state.desktopAttempt == turn.sendAttempt else {
            throw BridgeError("这张交接卡已经变化，请重新检查。")
        }
        try store.recordGeminiStep(threadID: id, state: state, attempt: nil, retry: true)
        replies[id] = nil
        desktopTurns[id] = nil
        pending.resume(throwing: DesktopRetry())
    }

    func submit(_ turn: GeminiTurn) throws {
        let id = turn.threadID
        guard desktopTurns[id]?.id == turn.id, let pending = replies[id],
              let live = live[id], !live.stopping, live.runID == turn.runID,
              let state = try store.readThread(id).root.relay, state.waitingForDesktop,
              state.id == turn.runID, state.lastPacketID == turn.packetID,
              state.turnCount + 1 == turn.number else {
            throw BridgeError("这次交接已暂停或发生变化，请返回会话查看。")
        }
        let decision = try turn.decision(state: state)
        replies[id] = nil
        desktopTurns[id] = nil
        pending.resume(returning: decision)
    }

    func stopAll() {
        for id in Array(tasks.keys) { stop(id) }
    }

    private func update(_ event: AgentProgress, id: UUID, runID: UUID, packetID: UUID, client: Client, turn: Int) {
        guard let step = live[id], step.runID == runID, step.turn == turn, !step.stopping else { return }
        switch event {
        case .preparing(let text), .working(let text): live[id]?.text = text
        case .accepted:
            live[id]?.accepted = true
            live[id]?.text = "\(client.label) 已接收，正在处理"
            // Receipt of a new request by an agent is distinct from a GUI clipboard copy.
            if let packet = try? store.read(packetID), packet.to == client, packet.delivery?.state != .delivered {
                _ = try? store.recordDelivery(packetID, state: .delivered, detail: "运行端已响应")
            }
        }
    }

    private func run(id: UUID, initial: RelayCheckpoint, project: String?, parentContext: String?) async {
        let runID = initial.id
        var expectedTurns = initial.turnCount
        var report: (String, Bool)?
        defer {
            live[id] = nil
            tasks.removeValue(forKey: id)
            onRefresh?()
            if let report, parentContext == nil { onFinish?(id, report.0, report.1) }
        }
        do {
            while true {
                try Task.checkCancellation()
                let thread = try store.readThread(id)
                guard let state = thread.root.relay, state.id == runID, state.isActive, state.plan == initial.plan,
                      state.turnCount == expectedTurns, state.turnCount < initial.plan.maxTurns,
                      state.lastPacketID == thread.latest.id, let current = state.next else {
                    throw BridgeError("会话已被其他操作更新，自动接力已停止。")
                }
                try state.plan.validate(workspace: project)
                guard state.plan.participants.contains(current), state.turnCount < state.plan.maxTurns else {
                    throw BridgeError("目标不在本次授权范围内，或轮次已用完。")
                }
                if let jobs = state.outstanding {
                    guard parentContext == nil, state.plan.mode == .parallel, current == state.plan.lead,
                          jobs.map(\.to) == Array(state.plan.participants.dropFirst()),
                          jobs.count >= 2, Set(jobs.map(\.id)).count == jobs.count,
                          jobs.count + expectedTurns < state.plan.maxTurns else {
                        throw BridgeError("子会话名单或轮数与授权不符。")
                    }
                    try await reviews(thread: thread, state: state, jobs: jobs, project: project)
                    expectedTurns += jobs.count
                    continue
                }
                let turn = state.turnCount + 1
                let start = Date()
                live[id] = RelayLive(runID: state.id, client: current, turn: turn, limit: state.plan.maxTurns,
                                     startedAt: start, text: "正在准备第 \(turn) 轮")
                var material = try Self.materials(plan: initial.plan)
                if let parentContext { material += "\n" + parentContext }
                if let received = state.received {
                    for childID in received {
                        let child = try store.readThread(childID)
                        guard child.parentPacketID == state.lastPacketID, child.root.relay?.phase == .completed,
                              child.latest.relayRecord?.runID == child.root.relay?.id else {
                            throw BridgeError("某个子会话的结果已变化，停止自动汇总。")
                        }
                        material += "\n【\(child.latest.from.label) 的独立复核】\n\(child.latest.body.prefix(15000))"
                    }
                }
                let packetID = thread.latest.id
                let reply: RelayDecision
                let runtime: String
                var summary: RunSummary?
                var attempt: UUID?
                if state.isDesktopTurn {
                    let exchange = GeminiTurn(thread: thread, state: state, material: material)
                    (reply, runtime) = try await desktopReply(exchange, state: state)
                    attempt = exchange.sendAttempt
                } else {
                    let prompt = try RelayRules.prompt(thread: thread, state: state, supplemental: material)
                    let work = AgentWork(client: current, plan: state.plan, prompt: prompt,
                                         workspace: project.map { URL(fileURLWithPath: $0, isDirectory: true) })
                    let answer = try await transport.perform(work) { [weak self] event in
                        Task { @MainActor [weak self] in
                            self?.update(event, id: id, runID: runID, packetID: packetID, client: current, turn: turn)
                        }
                    }
                    reply = try RelayDecision.parse(answer.text)
                    runtime = answer.runtime
                    summary = answer.summary
                }
                try Task.checkCancellation()
                let commit = try RelayRules.advance(state, result: reply, runtime: runtime,
                                                    elapsed: Date().timeIntervalSince(start),
                                                    pendingSteps: thread.workflowSteps.filter { $0.completedPacketID == nil })
                let returnClient = thread.latest.from == current
                    ? state.plan.participants.first(where: { $0 != current }) : thread.latest.from
                _ = try store.reply(to: packetID, from: current, body: reply.body,
                                    nextTo: commit.state.next ?? returnClient,
                                    markDone: commit.state.phase == .completed, runSummary: summary, relayCommit: commit)
                expectedTurns += 1
                onRefresh?()
                if let attempt { await gemini.release(attempt) }
                if !commit.state.isActive {
                    let final = commit.state
                    report = (final.note ?? "已完成 \(final.turnCount) 轮接力，最后一轮由 \(current.label) 回复。", final.phase != .completed)
                    return
                }
                // A turn is durable before the next agent starts. No timer, inbox
                // polling or model output can silently launch a second conversation.
                await Task.yield()
            }
        } catch {
            let cancelled = error is CancellationError || Task.isCancelled
            let reason = cancelled ? nil : error.localizedDescription
            do {
                try store.suspendRelay(threadID: id, runID: runID, failure: reason)
                report = (reason ?? "已暂停，已完成的回执都保留在原会话中。", !cancelled)
            } catch {
                report = ("运行端已停止，记录状态失败。\(error.localizedDescription)", true)
            }
        }
    }

    /// Each child gets the same frozen draft but a different task. Sibling answers
    /// stay out of its context. Start all workers before awaiting any of them.
    private func reviews(thread: ConversationThread, state: RelayCheckpoint, jobs: [RelayBranch], project: String?) async throws {
        let parent = thread.id
        let context = """
        【负责人交来的原始目标】
        \(thread.root.body.prefix(18000))
        【本轮初稿 · \(thread.latest.from.label)】
        \(thread.latest.body.prefix(24000))
        仅复核分配给你的部分，不能改动项目。回复会自动交回负责人。
        """
        live[parent]?.text = "\(jobs.count) 位成员正在独立复核"
        workers[parent] = jobs.map(\.id)
        defer { workers[parent] = nil }
        do {
            let tree = try store.threads(includeArchived: true)
            for job in jobs {
                try Task.checkCancellation()
                let child: ConversationThread
                if let existing = tree.first(where: { $0.id == job.id }) {
                    guard existing.parentPacketID == thread.latest.id, existing.root.to == job.to,
                          existing.root.templateId == "relay_review", existing.root.body == job.task else {
                        throw BridgeError("子会话来源不匹配。")
                    }
                    if existing.root.relay?.phase == .completed { continue }
                    child = existing
                } else {
                    let title = "\(state.plan.name(job.to)) · " + String(SessionTimeline.summary(job.task).prefix(24))
                    let packet = try store.send(from: state.plan.lead, to: job.to, subject: title, body: job.task,
                                                workspacePath: project, templateId: "relay_review",
                                                parentPacketID: thread.latest.id, reservedID: job.id)
                    child = try store.readThread(packet.id)
                }
                var single = state.plan
                single.mode = .workflow
                single.participants = [job.to, state.plan.lead]
                single.access = job.to == .codex && state.plan.access != .conversation ? .inspect : .conversation
                single.maxTurns = 2
                let resume = child.root.relay.map { [.failed, .paused].contains($0.phase) } ?? false
                if let checkpoint = child.root.relay, !resume {
                    throw BridgeError(checkpoint.note ?? "子会话需要人工处理，请先查看该会话。")
                }
                try launch(thread: child, plan: single, resume: resume, parentContext: context)
            }
            for job in jobs { await waitUntilIdle(job.id) }
            try Task.checkCancellation()
            for job in jobs {
                let child = try store.readThread(job.id)
                guard child.root.relay?.phase == .completed else {
                    throw BridgeError("\(job.to.label) 复核未完成。\(child.root.relay?.note ?? "请检查子会话。")")
                }
            }
            try store.acceptBranches(threadID: thread.id, state: state, branches: jobs)
            onRefresh?()
        } catch {
            for job in jobs { stop(job.id) }
            for job in jobs { await waitUntilIdle(job.id) }
            throw error
        }
    }

    static func materials(plan: RelayPlan) throws -> String {
        guard plan.includeFiles else { return "" }
        let paths = plan.sharedPaths ?? []
        var parts = [String]()
        var remaining = 96 * 1024
        for path in paths {
            let url = URL(fileURLWithPath: path)
            guard path.hasPrefix("/"), url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path,
                  !GitContextHelper.isLikelySecretFile(url.lastPathComponent),
                  !url.pathComponents.contains(where: { [".ssh", ".aws", ".gnupg", "Keychains"].contains($0) }) else {
                throw BridgeError("附件可能是凭据或符号链接，未共享。请检查 \(url.lastPathComponent)。")
            }
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw BridgeError("无法读取所选文件 \(url.lastPathComponent)。") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var fileInfo = stat()
            guard fstat(fd, &fileInfo) == 0, fileInfo.st_mode & S_IFMT == S_IFREG,
                  fileInfo.st_size <= min(remaining, 32 * 1024) else {
                throw BridgeError("只可共享普通文本文件，每个上限 32 KiB，合计 96 KiB。")
            }
            let limit = min(remaining, 32 * 1024)
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit, let contents = String(data: data, encoding: .utf8), !contents.utf8.contains(0) else {
                throw BridgeError("\(url.lastPathComponent) 不是可共享的 UTF-8 文本或超出大小限制。")
            }
            remaining -= data.count
            parts.append("【用户选择共享的文件 · \(url.lastPathComponent)】\n\(contents)")
        }
        return parts.joined(separator: "\n")
    }

    func waitUntilIdle(_ id: UUID) async {
        await tasks[id]?.value
    }
}
