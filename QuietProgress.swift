import AppKit
import SwiftUI

/// A status item is display-only. It cannot take focus, consume a click, or
/// reserve space in the user's other applications.
@MainActor
final class QuietProgressPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "无语工作站接力进度"
        isReleasedWhenClosed = false
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }
}

struct QuietProgress: Equatable {
    let id: UUID
    let client: Client
    let round: Int
    let total: Int?
    let phase: BoardPhase
    let status: String
    let start: Date?
    let additional: Int

    init(item: BoardItem, live: [UUID: RelayLive], others: Int = 0) {
        let checkpoint = item.checkpoint
        let worker = item.gathering ? item.branches.first(where: { $0.phase != .done }) : nil
        let current = worker.flatMap { live[$0.id] } ?? live[item.id]
        let number = checkpoint?.turnCount ?? 0
        let agent = worker?.job.to ?? item.actor
        let mode = checkpoint?.plan.mode
        let declared = checkpoint?.plan.participants.count ?? 0
        let fixedRounds = mode == .roundtable || mode == .parallel
        let stage = item.phase
        let waiting = item.waitingForGemini
        id = item.id
        client = waiting ? .gemini : agent
        phase = stage
        additional = others
        total = fixedRounds ? declared + 1 : nil
        round = stage == .done ? max(number, 1) : max(1, number + 1 + (item.gathering ? min(item.returned, max(0, item.branches.count - 1)) : 0))
        start = (stage == .working && !waiting) ? current?.startedAt : nil
        if waiting { status = (worker?.thread?.root.relay ?? checkpoint)?.desktopAttempt == nil ? "等待空白对话" : "等待接管" }
        else if stage != .working { status = stage == .done ? "接力完成" : stage.label }
        else if current?.stopping == true { status = "正在暂停" }
        else if item.gathering { status = "复核已回 \(item.returned)/\(item.branches.count)" }
        else if agent == .gemini {
            switch current?.text {
            case DesktopStep.checking.rawValue: status = "核对回信"
            case DesktopStep.submitted.rawValue: status = "等待回复"
            case DesktopStep.generating.rawValue: status = "正在回答"
            case DesktopStep.reconnecting.rawValue: status = "检查原回信"
            case DesktopStep.queued.rawValue: status = "等待交接"
            case DesktopStep.background.rawValue: status = "连接中"
            default: status = "准备交接"
            }
        } else if fixedRounds && number == declared { status = "正在汇总" }
        else if number == 0 { status = "正在起草" }
        else { status = "处理中" }
    }

    var counter: String {
        if let total, round <= total { return "\(round)/\(total)" }
        return "第 \(round) 轮"
    }
}

struct QuietProgressStrip: View {
    @ObservedObject var team: TeamRelay
    let item: BoardItem
    let others: Int
    var body: some View {
        QuietProgressLabel(progress: QuietProgress(item: item, live: team.live, others: others))
    }
}

struct QuietProgressLabel: View {
    let progress: QuietProgress
    static let size = CGSize(width: 238, height: 49)
    private var accent: Color {
        if progress.phase.needsAttention { return Color(red: 1, green: 0.72, blue: 0.38) }
        if progress.phase == .done { return Color(red: 0.38, green: 0.93, blue: 0.73) }
        return AgentAvatar.light(progress.client)
    }
    var body: some View {
        HStack(spacing: 9) {
            AgentAvatar(client: progress.client, diameter: 32, active: true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(progress.client.groupShortName).fontWeight(.semibold)
                    Text(progress.status).foregroundStyle(accent)
                    Spacer(minLength: 1)
                    if progress.additional > 0 {
                        Text("+\(progress.additional)").foregroundStyle(.white.opacity(0.80))
                    } else if let start = progress.start {
                        Text(start, style: .timer).monospacedDigit().fixedSize().foregroundStyle(.white.opacity(0.80))
                    } else {
                        Image(systemName: progress.phase.icon).foregroundStyle(accent)
                    }
                }.font(.system(size: 11.5)).lineLimit(1).minimumScaleFactor(0.84)
                HStack(spacing: 6) {
                    if let n = progress.total, (1...12).contains(n) {
                        HStack(spacing: 3) {
                            ForEach(1...n, id: \.self) { index in
                                Capsule().fill(index < progress.round || progress.phase == .done ? accent :
                                                index == progress.round ? accent.opacity(0.60) : Color.white.opacity(0.15))
                                    .frame(height: 3)
                            }
                        }
                    } else {
                        Text("自主接力").font(.system(size: 10))
                        Spacer(minLength: 1)
                    }
                    Text(progress.counter).font(.system(size: 10, weight: .medium, design: .rounded)).monospacedDigit()
                }.foregroundStyle(.white.opacity(0.80))
            }
        }.padding(.leading, 9).padding(.trailing, 14)
        .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.060, green: 0.065, blue: 0.090).opacity(0.97), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.17), lineWidth: 0.85))
        .accessibilityElement(children: .combine)
    }
}
