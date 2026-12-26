import SwiftUI
import AppKit

/// The side-by-side view is read-only. Comparing replies never puts siblings
/// into each other's prompts. Cross-project sharing uses a fresh, reviewed task.
struct ReviewComparisonView: View {
    @ObservedObject var model: WorkstationModel
    let target: BoardTarget
    @Environment(\.workstationPalette) private var p
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let pair = ReviewPair(target, tree: model.tree)
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 760)
        let largest = pair?.lanes.map { $0.thread?.latest.body.count ?? 0 }.max() ?? 0
        let ideal = min(680, 414 + CGFloat(largest) * 0.62)
        let width = min((pair?.lanes.count ?? 2) > 2 ? 1110 : 844, max(580, screen.width - 46))
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "rectangle.split.2x1").foregroundStyle(p.returnLine)
                    .font(.system(size: 18, weight: .medium))
                Text("复核对照").font(.system(size: 17, weight: .semibold))
                if let pair {
                    Text("\(pair.lanes.count { $0.phase == .done }) / \(pair.lanes.count) 已回")
                        .font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(p.returnLine).padding(.horizontal, 9).padding(.vertical, 4)
                        .background(p.successWash, in: Capsule())
                }
                Spacer()
                ControlGlyph("xmark", "关闭复核对照", size: 12) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 19).frame(height: 53)
            if let pair {
                HStack(spacing: 11) {
                    AgentAvatar(client: pair.fork.from, diameter: 34)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pair.fork.subject).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(SessionTimeline.summary(pair.fork.body)).font(.system(size: 12)).foregroundStyle(p.muted).lineLimit(2)
                    }
                    Spacer()
                    Button("查看初稿") { locate(target) }.buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(p.replyHighlight)
                }.padding(.horizontal, 18).padding(.vertical, 11).background(p.sidebar)
                GeometryReader { area in
                    let n = CGFloat(pair.lanes.count)
                    let column = max(266, floor((area.size.width - 12 * (n-1))/n))
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(pair.lanes) { lane in
                                review(lane, pair: pair).frame(width: column, height: area.size.height)
                            }
                        }
                    }.scrollBounceBehavior(.basedOnSize)
                }.padding(.horizontal, 16).padding(.vertical, 14)
            } else {
                Spacer()
                Text("原分工已不在当前会话中，请关闭后重新选择。").foregroundStyle(p.muted)
                Spacer()
            }
            Rectangle().fill(p.line).frame(height: 0.7)
            HStack(spacing: 10) {
                if model.isReadOnly {
                    Label("只读预览 · 不发送摘录", systemImage: "eye")
                } else {
                    Text("可摘录多份回复，在交接前删改。")
                    if !model.excerptIDs.isEmpty {
                        Button("清空已选") { model.clearExcerpts() }.buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 3)
                if model.isReadOnly {
                    Button("完成") { dismiss() }.buttonStyle(WorkstationButtonStyle(.secondary))
                } else {
                    Button { model.reviewExcerpts() } label: {
                        Label("整理摘录 \(model.excerptIDs.count)", systemImage: "bookmark.fill")
                    }
                    .buttonStyle(WorkstationButtonStyle(.primary)).disabled(model.excerptIDs.isEmpty)
                }
            }.foregroundStyle(p.muted).font(.system(size: 12)).frame(height: 55).padding(.horizontal, 19)
        }
        .frame(width: width, height: min(ideal, max(355, screen.height - 94)))
        .foregroundStyle(p.ink).background(p.canvas).tint(p.accent)
    }

    private func locate(_ point: BoardTarget) {
        model.sheet = nil
        if model.isReadOnly { model.selectedThreadID = point.threadID } else { model.selectThread(point.threadID) }
        model.navigation.tab = .timeline
        model.navigation.showInspector = !model.navigation.panelVisible
        model.navigation.locate(point.packetID, from: .original)
    }

    private func review(_ lane: BoardBranch, pair: ReviewPair) -> some View {
        let agent = lane.job.to
        let leadColor = p.signal(agent)
        let runtime = lane.thread?.latest.relayRecord?.runtime ?? lane.thread?.root.relay?.plan.runtime(for: agent)
        let statusColor = lane.phase.color(p)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                AgentAvatar(client: agent, diameter: 35)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pair.plan.name(agent)).font(.system(size: 13.5, weight: .semibold))
                    if let runtime {
                        Text(runtime.replacingOccurrences(of: " · Antigravity ACP", with: ""))
                            .font(.system(size: 11)).foregroundStyle(p.muted).lineLimit(1).truncationMode(.middle)
                            .help(runtime)
                    }
                }
                Spacer(minLength: 1)
                Label(lane.phase == .done ? "已回" : lane.phase.label, systemImage: lane.phase.icon)
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(statusColor).fixedSize()
            }.padding(.horizontal, 14).frame(height: 57)
                .background(leadColor.opacity(0.066))
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(lane.job.task).workstationFont(12, weight: .medium)
                        .foregroundStyle(leadColor).textSelection(.enabled)
                    Rectangle().fill(p.line).frame(height: 0.7)
                    if let branch = lane.thread, branch.latest.id != branch.root.id {
                        MarkdownContentView(text: branch.latest.body, showRaw: model.showRawMarkdown)
                    }
                    if lane.phase != .done {
                        let placeholder = lane.phase == .missing ? "原复核不可用。" : "收到回复后，会在这里显示。"
                        Text(lane.thread?.root.relay?.note ?? placeholder)
                            .font(.system(size: 12)).foregroundStyle(lane.phase.needsAttention ? statusColor : p.muted)
                            .textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.scrollBounceBehavior(.basedOnSize)
            HStack(spacing: 9) {
                if let dest = lane.target {
                    Button { locate(dest) } label: { Label("原文", systemImage: "arrow.up.right") }
                        .buttonStyle(.plain).foregroundStyle(p.replyHighlight)
                }
                if let turn = lane.thread?.latest.relayRecord, turn.seconds >= 0 && turn.seconds < 86_400 {
                    Text(SessionTimeline.duration(turn.seconds)).foregroundStyle(p.muted)
                }
                Spacer(minLength: 1)
                if let dest = lane.target, !model.isReadOnly, lane.phase == .done {
                    let chosen = model.excerptIDs.contains(dest.packetID)
                    let full = !chosen && model.excerptIDs.count >= RelayExcerpt.limit
                    Button { model.toggleExcerpt(dest.packetID) } label: {
                        Label(chosen ? "已摘录" : "摘录", systemImage: chosen ? "bookmark.fill" : "bookmark")
                            .foregroundStyle(chosen ? p.returnLine : p.ink)
                            .padding(.horizontal, 9).frame(height: 25)
                            .background(chosen ? p.successWash : p.hover, in: Capsule())
                    }.buttonStyle(.plain).disabled(full)
                        .help(full ? "已选满 8 条，请先整理" : "加入或移出摘录交接")
                }
            }.font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 14).frame(height: 40)
                .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 0.7) }
        }
        .background(p.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(p.line))
    }
}
