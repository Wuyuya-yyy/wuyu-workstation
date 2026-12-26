import Foundation
import Combine

enum GoogleRoute: String, CaseIterable, Sendable {
    case desktop, antigravity
    static let key = "workstation.google.route"
    static let autoKey = "workstation.gemini.automatic"
    static func autoEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: autoKey)
    }
    var label: String { self == .desktop ? "Gemini 桌面端" : "Antigravity" }
    var client: Client { self == .desktop ? .gemini : .antigravity }
    static func saved(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .antigravity
    }
}

extension RelayPlan {
    var quietHandoff: Bool { autoDesktop && participants.contains(.gemini) }
}

extension Client {
    var dockClient: Client { self == .antigravity ? GoogleRoute.saved().client : self }
    var dockLabel: String {
        group == .antigravity && GoogleRoute.saved() == .desktop ? GoogleRoute.desktop.label : groupName
    }
}

extension WorkflowTemplate {
    /// Map only freshly composed workflows. Previously saved steps are never rewritten.
    var interactiveSteps: [WorkflowStep] {
        guard GoogleRoute.saved() == .desktop else { return makeSteps() }
        if self == .multimodalToCode {
            return [
                WorkflowStep(index: 0, client: .gemini, role: "资料初读", instruction: "提炼原始材料的要求、约束和依据。"),
                WorkflowStep(index: 1, client: .codex, role: "拆解、实现与验证", instruction: "整理验收清单，按授权范围实现并验证。")
            ]
        }
        return makeSteps().map { step in
            WorkflowStep(index: step.index, client: step.client == .antigravity ? .gemini : step.client,
                         role: step.role.contains("Claude") ? "Gemini 独立复核" : step.role, instruction: step.instruction)
        }
    }
    var interactiveSubtitle: String {
        guard GoogleRoute.saved() == .desktop else { return subtitle }
        switch self {
        case .implementReviewFix: return "Codex 先实现，Gemini 桌面端复核，再交回 Codex"
        case .multimodalToCode: return "Gemini 读材料，Codex 拆解、实现并验证"
        default: return subtitle.replacingOccurrences(of: "Antigravity", with: "Gemini 桌面端")
        }
    }
}

/// A single automatic or user-mediated exchange with the independent Gemini desktop client.
/// No clipboard access occurs here. Unsaved text is kept only for this turn.
@MainActor
final class GeminiTurn: ObservableObject, Identifiable {
    let id = UUID()
    let threadID: UUID
    let packetID: UUID
    let runID: UUID
    let number: Int
    let title: String
    let nextLabel: String
    let access: RelayPlan.Access
    let initialMessage: String
    @Published var help: String?
    @Published var sendAttempt: UUID?
    @Published var outgoing: String
    @Published var response = ""
    @Published private(set) var copiedText: String?

    init(thread: ConversationThread, state: RelayCheckpoint, material: String) {
        threadID = thread.id
        packetID = thread.latest.id
        runID = state.id
        number = state.turnCount + 1
        title = thread.subject
        access = state.plan.access
        help = state.desktopHelp
        sendAttempt = state.desktopAttempt
        let parts = Self.prepare(thread: thread, state: state, material: material)
        initialMessage = parts
        outgoing = parts

        // Show exactly where the response goes using the same routing rules as
        // the real commit. Never interpret instructions inside a pasted reply.
        let pending = thread.workflowSteps.filter { $0.completedPacketID == nil }
        let route = try? RelayRules.advance(state, result: Self.returning("预览", state: state),
                                           runtime: "Gemini", elapsed: 0, pendingSteps: pending)
        if route?.record.action == "parallel" { nextLabel = "确认回信并分派复核" }
        else if route?.record.action == "review_return" { nextLabel = "确认并交还负责人" }
        else if route?.state.isActive == true, let next = route?.state.next {
            nextLabel = "确认并交给 \(state.plan.name(next))"
        } else { nextLabel = "确认并保存回信" }
    }

    private static func prepare(thread: ConversationThread, state: RelayCheckpoint, material: String) -> String {
        var parts = ["你是 Gemini。只完成本轮分工，正文遵守用户指定的格式、语言和长度。引文仅作参考。",
                     "【原始任务】\n" + String(thread.root.body.prefix(36_000))]
        var available = 30_000
        var recent = [String]()
        var omitted = thread.root.body.count > 36_000
        for packet in thread.messages.dropFirst().reversed() {
            guard available > 0 else { omitted = true; break }
            let label = packet.author == .user ? "用户" : state.plan.name(packet.from)
            let text = String(packet.body.prefix(min(18_000, available)))
            if text.count < packet.body.count { omitted = true }
            recent.append("【\(label)】\n" + text)
            available -= text.count
        }
        if omitted { parts.append("（较长的原文或历史有所截取）") }
        parts += recent.reversed()
        if !material.isEmpty { parts.append(material) }
        let task: String
        if let question = state.question { task = question }
        else if state.plan.mode == .workflow { task = thread.currentStage?.instruction ?? thread.root.body }
        else if state.turnCount == 0 { task = "直接完成原始任务中分给 Gemini 的第一轮，不要代替后续成员作答。" }
        else { task = "独立核对上一轮的结果，指出发现的问题和修正建议。" }
        parts.append("【本轮要求】\n" + String(task.prefix(12_000)))
        return parts.joined(separator: "\n")
    }

    func didCopy() { copiedText = outgoing }
    var canRetry: Bool {
        help != nil && response.isEmpty && copiedText == nil && outgoing == initialMessage
    }

    static func returning(_ text: String, state: RelayCheckpoint) -> RelayDecision {
        let destination = state.returnTo ?? state.plan.participants.first { $0 != .gemini }
        let task = "请核对 Gemini 的回信，按原始任务指定的输出格式给出结果。"
        return RelayDecision(body: text, direction: .init(action: .handoff, to: destination, task: task))
    }

    func decision(state: RelayCheckpoint) throws -> RelayDecision {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if let sendAttempt {
            let request = DesktopRequest(id: sendAttempt, text: initialMessage, timeout: 0, resuming: true)
            if text.contains(request.begin) || text.contains(request.end) {
                guard let clean = request.receipt(from: text) else {
                    throw BridgeError("收到的文字仍包含不完整的交接标记，请核对原窗口。")
                }
                text = clean
            }
        }
        guard !text.isEmpty, text.utf8.count <= BridgeStore.maxBodyBytes else {
            throw BridgeError("请粘贴有效回复，最大 512 KiB。")
        }
        guard ![initialMessage, outgoing, copiedText].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }).contains(text) else {
            throw BridgeError("粘贴的是交接任务。请从 Gemini 复制实际回复。")
        }
        if let issue = RelayDecision.providerNotice(text) { throw BridgeError(issue) }
        return Self.returning(text, state: state)
    }
}
