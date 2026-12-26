import SwiftUI

/// Each node targets a concrete packet. The diagram never infers a link from
/// the wording of a reply, or from two agents having similar display names.
struct BoardFeature: View {
    let item: BoardItem
    @ObservedObject var model: WorkstationModel
    @ObservedObject var team: TeamRelay
    let demo: Bool
    let open: (BoardTarget) -> Void
    let compare: (BoardTarget) -> Void
    @Environment(\.workstationPalette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var retryError: String?
    private var tint: Color { item.phase.color(p) }
    private var live: RelayLive? { demo ? nil : team.live[item.id] }
    private var writable: Bool { !demo && !model.isReadOnly }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Image(systemName: item.phase.icon).font(.system(size: 12, weight: .semibold))
                Text(item.status).font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.78)
                Spacer(minLength: 1)
                if let live, !item.gathering, !item.waitingForGemini {
                    Text(live.startedAt, style: .timer).monospacedDigit().fixedSize()
                }
                if let state = item.checkpoint {
                    if let fork = item.fork, item.branches.count >= 2 {
                        Button { compare(BoardTarget(fork, in: item.id)) } label: {
                            Label("复核对照", systemImage: "rectangle.split.2x1")
                                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(p.returnLine)
                                .padding(.horizontal, 7).padding(.vertical, 3).background(p.successWash, in: Capsule())
                        }.buttonStyle(.plain).help("并排查看每份复核的任务、原文与用时")
                    } else { Text(state.plan.mode.title).foregroundStyle(p.muted) }
                    if !item.gathering {
                        Text("第 \(live?.turn ?? state.turnCount) 轮").monospacedDigit().foregroundStyle(p.muted)
                    }
                } else {
                    Text(item.updated, style: .time).foregroundStyle(p.muted)
                }
            }.font(.system(size: 11)).foregroundStyle(tint)
            Button { open(item.latest) } label: {
                Text(item.thread.subject).font(.system(size: 15, weight: .semibold))
                    .lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help("定位到最新消息")
            if item.branches.isEmpty { route } else { parallel }
            HStack(alignment: .top, spacing: 6) {
                if item.phase.needsAttention {
                    Image(systemName: "exclamationmark.bubble").foregroundStyle(tint)
                }
                Text(item.activity)
                    .foregroundStyle(item.phase.needsAttention ? tint : p.muted)
                    .lineLimit(2).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.font(.system(size: 12))
            if !demo, let turn = team.desktopTurn(for: item.id), turn.help != nil {
                HStack(spacing: 7) {
                    Button {
                        do {
                            try team.retryDesktop(turn)
                            retryError = nil
                        } catch { retryError = error.localizedDescription }
                    } label: {
                        Label(turn.sendAttempt == nil ? "后台重试" : "只检查原窗口", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold)).padding(.horizontal, 10).frame(height: 27)
                            .foregroundStyle(p.returnLine).background(p.successWash, in: Capsule())
                    }.buttonStyle(.plain).disabled(!turn.canRetry)
                    Text(retryError ?? (turn.sendAttempt == nil ? "不会打开 Gemini 窗口" : "不会重复发送"))
                        .font(.system(size: 11)).foregroundStyle(p.muted).lineLimit(2)
                }
            }
            if let live, !item.gathering, !item.phase.needsAttention {
                Text(live.text).font(.system(size: 11)).lineLimit(1).foregroundStyle(p.returnLine)
            }
            Rectangle().fill(p.line).frame(height: 0.7)
            HStack(spacing: 7) {
                if demo {
                    Text("只读").foregroundStyle(p.quiet)
                } else if writable {
                    bookmark(item.thread.latest, label: true)
                }
                Spacer(minLength: 1)
                if let live, writable {
                    Button { team.stop(item.id) } label: {
                        Label(live.stopping ? "暂停中" : "暂停", systemImage: "pause.fill")
                    }.buttonStyle(.plain).foregroundStyle(p.muted).disabled(live.stopping)
                        .help("暂停主任务及其运行中的分支，保留已有回执")
                }
                let exchange = demo ? nil : team.desktopTurn(for: item.id)
                Button {
                    if let exchange { model.openGemini(exchange) } else { open(item.latest) }
                } label: {
                    HStack(spacing: 5) {
                        Text(exchange != nil ? "交接卡" : demo ? "查看示例原文" : item.phase.needsAttention ? "回去处理" : "回到会话")
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold))
                    }.font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal, 11).frame(height: 28)
                        .foregroundStyle(p.returnLine).background(p.successWash, in: Capsule())
                }.buttonStyle(.plain)
            }.font(.system(size: 11.5, weight: .medium))
        }
        .padding(14).background(p.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(p.line))
    }

    private func bookmark(_ packet: Packet, label: Bool) -> some View {
        let picked = model.excerptIDs.contains(packet.id)
        let full = !picked && model.excerptIDs.count >= RelayExcerpt.limit
        return Button { model.toggleExcerpt(packet.id) } label: {
            HStack(spacing: 4) {
                Image(systemName: picked ? "bookmark.fill" : "bookmark")
                if label { Text(picked ? "已摘录" : "摘录此条") }
            }
            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(picked ? p.returnLine : p.muted)
            .padding(.horizontal, label ? 2 : 5).frame(minWidth: 22, minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(full ? "已选满 8 条，请先整理" : picked ? "从摘录中移除" : "加入摘录交接")
        .accessibilityLabel(picked ? "从摘录中移除" : "加入摘录交接")
        .disabled(full)
    }

    /// The fork stays visible while results arrive and while the lead merges.
    private var parallel: some View {
        let height = CGFloat(item.branches.count) * 52 - 4
        let done = item.returned == item.branches.count
        return HStack(spacing: 0) {
            Button { open(item.fork.map { BoardTarget($0, in: item.id) } ?? item.latest) } label: {
                VStack(spacing: 4) {
                    AgentAvatar(client: item.lead, diameter: 39, active: done)
                    Text(item.name(item.lead)).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.74)
                    Text(done ? (item.phase == .done ? "已汇总" : "已收齐") : "负责人")
                        .font(.system(size: 10)).foregroundStyle(done ? p.returnLine : p.muted)
                }.frame(width: 61).contentShape(Rectangle())
            }.buttonStyle(.plain).help("查看负责人的分工原文")
            Canvas { context, bounds in
                for (index, branch) in item.branches.enumerated() {
                    let start = CGPoint(x: 0, y: bounds.height / 2)
                    let y = 24 + CGFloat(index) * 52
                    let end = CGPoint(x: bounds.width, y: y)
                    var path = Path()
                    path.move(to: start)
                    path.addCurve(to: end, control1: CGPoint(x: bounds.width * 0.52, y: start.y),
                                  control2: CGPoint(x: bounds.width * 0.45, y: y))
                    let c = branch.phase.color(p)
                    context.stroke(path, with: .color(c.opacity(0.76)),
                                   style: StrokeStyle(lineWidth: 1.45, lineCap: .round, dash: branch.phase == .done ? [] : [3, 3]))
                    let dot = branch.phase == .done ? start : end
                    context.fill(Path(ellipseIn: CGRect(x: dot.x-2.4, y: dot.y-2.4, width: 4.8, height: 4.8)), with: .color(c))
                }
            }.frame(width: 27, height: height).padding(.trailing, 3).accessibilityHidden(true)
            VStack(spacing: 4) {
                ForEach(item.branches) { lane in branch(lane) }
            }
        }.frame(maxWidth: .infinity)
    }

    private func branch(_ lane: BoardBranch) -> some View {
        let color = lane.phase.color(p)
        let title = item.name(lane.job.to)
        let runtime = item.checkpoint.map { state in
            state.plan.usesDesktop && lane.job.to == .gemini ? (state.plan.autoDesktop ? "桌面自动交接" : "Gemini 桌面端") : lane.job.to == .codex ? "Codex CLI" : RelayPlan.displayModel(state.plan.model(for: lane.job.to))
                .replacingOccurrences(of: "Gemini 4 ", with: "")
                .replacingOccurrences(of: "Claude ", with: "")
        } ?? ""
        let received = lane.phase == .done
        let status = received ? "已回" : lane.phase.label
        return HStack(spacing: 0) {
            Button { if let target = lane.target { open(target) } } label: {
                HStack(spacing: 7) {
                    AgentAvatar(client: lane.job.to, diameter: 29)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(title).font(.system(size: 11.5, weight: .semibold))
                            Spacer(minLength: 0)
                            Image(systemName: lane.phase.icon).font(.system(size: 10, weight: .medium)).foregroundStyle(color)
                            Text(status).font(.system(size: 10.5, weight: .medium)).foregroundStyle(color)
                        }.lineLimit(1).minimumScaleFactor(0.75)
                        HStack(spacing: 5) {
                            Text(runtime).lineLimit(1).truncationMode(.middle)
                            if let active = team.live[lane.id], !demo {
                                Text(active.startedAt, style: .timer).monospacedDigit().fixedSize()
                            } else if let seconds = lane.thread?.latest.relayRecord?.seconds, seconds.isFinite {
                                Text(seconds < 1 ? "不到 1 秒" : String(format: "%.0f 秒", seconds)).monospacedDigit().fixedSize()
                            }
                        }.font(.system(size: 10.5)).foregroundStyle(p.muted)
                    }
                }
                .padding(.leading, 8).padding(.trailing, 4)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 48)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(lane.target == nil)
                .accessibilityLabel("\(title) · \(runtime) · \(status)，\(lane.job.task)")
                .help(lane.job.task)
            if received && writable, let reply = lane.thread?.latest { bookmark(reply, label: false) }
        }
        .padding(.trailing, 5)
        .background(color.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.15)))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: lane.phase)
    }

    private struct Stop: Identifiable {
        let packet: Packet
        let client: Client?
        let active: Bool
        var id: String { packet.id.uuidString + (active ? "-current" : "-history") }
    }

    private var stops: [Stop] {
        var hops: [Stop] = []
        for packet in item.thread.messages.suffix(12) {
            let client: Client? = packet.author == .user ? nil : packet.from
            if let last = hops.last, last.client == client { hops.removeLast() }
            hops.append(Stop(packet: packet, client: client, active: false))
        }
        if item.isOpen && (item.thread.waitingFor != nil || item.checkpoint?.next != nil) {
            hops.append(Stop(packet: item.thread.latest, client: item.actor, active: true))
        }
        return Array(hops.suffix(4))
    }

    private var route: some View {
        let hops = stops
        return HStack(spacing: 2) {
            ForEach(hops) { stop in
                if stop.id != hops.first?.id {
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .medium)).foregroundStyle(p.quiet)
                        .frame(maxWidth: 32)
                }
                Button { open(BoardTarget(stop.packet, in: item.id)) } label: {
                    VStack(spacing: 5) {
                        Group {
                            if let client = stop.client {
                                AgentAvatar(client: client, diameter: 32, active: stop.active)
                            } else {
                                Image(systemName: "person.fill").font(.system(size: 14)).foregroundStyle(p.muted)
                                    .frame(width: 32, height: 32).background(p.codeSurface, in: Circle())
                            }
                        }.padding(2).overlay(Circle().strokeBorder(stop.active ? tint : .clear, lineWidth: 1.3))
                        Text(stop.client.map(item.name) ?? "你")
                            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(stop.active ? tint : p.muted)
                            .lineLimit(1).minimumScaleFactor(0.74)
                    }.frame(maxWidth: 68).contentShape(Rectangle())
                }.buttonStyle(.plain).help(stop.active ? item.status : "查看这一步的原文")
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(p.codeSurface.opacity(0.58), in: RoundedRectangle(cornerRadius: 11))
    }
}
