import SwiftUI
import AppKit

struct ConversationPane: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var navigation: SessionNavigation
    @ObservedObject var runner: CodexRunner
    let timeline: SessionTimeline
    let parent: UUID?
    @Environment(\.workstationPalette) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var failureTarget: Packet?
    @State private var failureReason = ""
    @State private var unread = 0
    @State private var atEnd = true

    private var thread: ConversationThread { timeline.root }
    private var isRunning: Bool { runner.runningThreadID == thread.id }

    var body: some View {
        VStack(spacing: 0) {
            if let parent {
                Button {
                    model.selectThread(parent)
                    if let id = thread.parentPacketID { navigation.locate(id, from: .original) }
                } label: {
                    Label("返回父会话", systemImage: "arrow.turn.up.left")
                        .workstationFont(11.5, weight: .medium).foregroundStyle(colors.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20).padding(.vertical, 8).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(timeline.events) { event in
                            ConversationEntry(
                                model: model, navigation: navigation, event: event,
                                owner: timeline.family.first(where: { $0.id == event.threadID }) ?? thread,
                                onFailure: { failureTarget = $0; failureReason = $0.delivery?.detail ?? "" }
                            )
                            .id(event.id)
                        }
                        if isRunning { liveRun }
                        Color.clear.frame(height: 12).id("end")
                    }
                    .padding(.horizontal, 12).padding(.top, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear { followJump(navigation.jump, proxy: proxy, animated: false) }
                .onChange(of: navigation.jump) { _, jump in followJump(jump, proxy: proxy, animated: true) }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 42
                } action: { _, bottom in
                    atEnd = bottom
                    if bottom { unread = 0 }
                }
                .onChange(of: timeline.events.count) { old, count in
                    guard count > old else { return }
                    if atEnd || timeline.events.last?.isUser == true {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { proxy.scrollTo("end", anchor: .bottom) }
                    } else { unread += count - old }
                }
                .onChange(of: isRunning) { _, started in
                    if started { proxy.scrollTo("end", anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !atEnd {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold))
                                if unread > 0 { Text("\(unread) 条新消息").font(.system(size: 11, weight: .medium)) }
                            }
                            .padding(9).background(colors.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(colors.line))
                            .shadow(color: .black.opacity(0.08), radius: 5, y: 1)
                        }
                        .buttonStyle(.plain).padding(.trailing, 15).padding(.bottom, 8)
                        .accessibilityLabel("跳到最新消息").help("跳到最新消息")
                    }
                }
            }
            if model.isReadOnly {
                HStack {
                    if let url = model.preview?.source {
                        Label(model.isReplay ? "只读回放" : "本地只读", systemImage: "doc.text").foregroundStyle(colors.muted).help(url.lastPathComponent)
                        ControlGlyph("arrow.clockwise", "重新读取这个文件", size: 12) { model.readTranscript(url) }
                    } else {
                        Label("只读示例", systemImage: "play.circle").foregroundStyle(colors.muted)
                    }
                    Spacer()
                    Button("返回我的会话") { model.toggleExample() }.buttonStyle(.plain).foregroundStyle(colors.accent)
                }
                .workstationFont(12, weight: .medium).padding(.horizontal, 16).frame(height: 47)
                .background(colors.sidebar.opacity(0.55))
            } else if thread.status == .archived {
                HStack {
                    Text("会话已归档").foregroundStyle(colors.muted)
                    Spacer()
                    Button("恢复会话") { model.setStatus(.open, for: thread) }
                }.padding(14)
            } else {
                if let checkpoint = thread.root.relay, checkpoint.phase != .completed {
                    RelayStatusView(model: model, team: model.team, thread: thread, state: checkpoint)
                }
                if thread.root.relay?.isActive != true {
                    InlineComposer(model: model, thread: thread)
                }
            }
        }
        .background(colors.conversation)
        .alert("记录未送达", isPresented: Binding(get: { failureTarget != nil }, set: { if !$0 { failureTarget = nil } }),
               presenting: failureTarget) { packet in
            TextField("填写实际错误，例如目标会话已关闭", text: $failureReason)
            Button("取消", role: .cancel) {}
            Button("记录") { model.delivery(packet, state: .failed, detail: failureReason) }
                .disabled(failureReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { packet in
            Text("仅在确认未送达 \(packet.to.label) 时标记。暂时没收到回复可以继续等待。")
        }
    }

    private func followJump(_ jump: SessionNavigation.Jump?, proxy: ScrollViewProxy, animated: Bool) {
        guard let jump, jump.source != .conversation, timeline.lookup[jump.id] != nil else { return }
        withAnimation(animated && !reduceMotion ? .easeInOut(duration: 0.26) : nil) {
            let long = (timeline.event(jump.id)?.packet.body.utf8.count ?? 0) > 1100
            proxy.scrollTo(jump.id, anchor: long ? .top : .center)
        }
    }

    private var liveRun: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                ProgressView().controlSize(.small)
                Text("Codex 正在执行 · \(runner.elapsedSeconds) 秒").workstationFont(12.5, weight: .semibold)
                Spacer()
                Button("停止") { runner.cancel() }.buttonStyle(WorkstationButtonStyle(.subtleDanger, compact: true))
            }
            Text(runner.liveStatusText).workstationFont(12).lineLimit(2)
            DisclosureGroup("最近的操作") {
                ForEach(Array(runner.liveLogLines.suffix(5).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: 11, design: .monospaced)).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.font(.system(size: 11)).foregroundStyle(colors.muted)
        }
        .padding(12).background(colors.accentWash, in: RoundedRectangle(cornerRadius: 11))
    }
}

private struct ConversationEntry: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var navigation: SessionNavigation
    let event: SessionTimeline.Event
    let owner: ConversationThread
    let onFailure: (Packet) -> Void
    @Environment(\.workstationPalette) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var hovered = false

    private var packet: Packet { event.packet }
    private var highlighted: Bool { navigation.highlighted == packet.id }
    private var longContent: Bool {
        packet.body.utf8.count > 1450 || packet.body.prefix(1400).filter(\.isNewline).count > 9
    }
    private var actionText: String {
        if let record = packet.relayRecord {
            let time = SessionTimeline.duration(record.seconds)
            let usage = packet.runSummary?.reportedTokens.map { " · \($0.formatted()) Token" } ?? ""
            return "第 \(record.turn) 轮 · \(record.runtime) · \(time)\(usage)"
        }
        if let summary = packet.runSummary, !summary.label.isEmpty { return summary.label }
        if event.failedDelivery { return "\(event.actionLine) · 未送达（\(packet.delivery?.detail ?? "投递失败")）" }
        if event.failedExecution { return "\(event.actionLine) · 执行失败" }
        if event.isReply { return event.actionLine }
        if let detail = event.detail { return "\(event.actionLine) · \(detail)" }
        return event.actionLine
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let branch = event.branchTitle {
                Button { model.selectThread(event.threadID) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch")
                        Text("子会话 · \(branch)").lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 9))
                    }.workstationFont(11, weight: .medium).foregroundStyle(colors.quiet)
                }.buttonStyle(.plain)
            }
            if event.isUser {
                HStack(alignment: .center, spacing: 8) {
                    Spacer(minLength: 12)
                    controls.opacity(hovered || highlighted || model.excerptIDs.contains(packet.id) ? 1 : 0)
                    Text(packet.body)
                        .workstationFont(13.5).lineSpacing(3).foregroundStyle(Color.white)
                        .lineLimit(longContent && !expanded ? 8 : nil)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(RGBColor(hex: 0x0B74DB).color, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help("发给 \(packet.to.label) · \(packet.createdAt.formatted())")
                if longContent {
                    Button(expanded ? "收起提问" : "展开完整提问") { expanded.toggle() }
                        .buttonStyle(.plain).workstationFont(11.5, weight: .medium).foregroundStyle(colors.accent)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if event.failedDelivery || event.failedExecution {
                    Text(event.detail ?? "").workstationFont(11.5).foregroundStyle(colors.danger)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 6) {
                    ClientGlyph(client: packet.from, size: 16).foregroundStyle(colors.signal(packet.from))
                    Text(event.kind == .response || event.kind == .incoming ? event.name : event.sender)
                        .workstationFont(12.5, weight: .semibold)
                        .foregroundStyle(event.kind == .response || event.kind == .incoming ? colors.returnLine : colors.ink)
                        .lineLimit(1)
                    Text(packet.createdAt, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                        .workstationFont(10.5).monospacedDigit().foregroundStyle(colors.quiet)
                        .help(packet.createdAt.formatted())
                    Spacer(minLength: 2)
                    controls.opacity(hovered || highlighted || model.excerptIDs.contains(packet.id) ? 1 : 0)
                }
                Text(actionText)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .lineLimit(event.failedDelivery ? 2 : 1)
                    .foregroundStyle(event.failedDelivery || (event.failedExecution && packet.relayRecord == nil) ? colors.danger : event.isReply ? colors.returnLine : colors.muted)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .frame(maxWidth: event.isReply ? nil : .infinity, alignment: .leading)
                    .background(event.isReply ? colors.returnLine.opacity(0.07) : colors.codeSurface.opacity(0.67), in: RoundedRectangle(cornerRadius: 5))
                    .help(actionText)
                if event.failedExecution, let error = packet.executionFailure {
                    Text(error).workstationFont(11.5).foregroundStyle(colors.danger).textSelection(.enabled)
                }
                messageBody
                if let branches = packet.relayRecord?.branches {
                    if branches.count >= 2 {
                        Button { model.compareReviews(BoardTarget(packet, in: owner.id)) } label: {
                            Label("复核对照 · \(branches.count) 路", systemImage: "rectangle.split.2x1")
                                .workstationFont(12, weight: .semibold).foregroundStyle(colors.returnLine)
                                .padding(.horizontal, 10).padding(.vertical, 5).background(colors.successWash, in: Capsule())
                        }.buttonStyle(.plain)
                    }
                    ForEach(branches, id: \.id) { job in
                        Button { model.selectThread(job.id) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "arrow.triangle.branch")
                                Text("\(job.to.label) · \(job.task)").lineLimit(3)
                            }.workstationFont(11.5, weight: .medium).foregroundStyle(colors.returnLine)
                        }.buttonStyle(.plain).disabled(model.tree.byID[job.id] == nil)
                    }
                }
                if let record = packet.relayRecord, let receiver = record.target, let task = record.question {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: record.action == "ask" ? "bubble.left.and.bubble.right" : "arrow.turn.down.right")
                        Text("\(record.action == "ask" ? "询问" : record.action == "return" ? "交还" : "交给") \(record.nextName ?? receiver.label) · \(task)")
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }.workstationFont(11.5, weight: .medium).foregroundStyle(colors.returnLine).padding(.top, 3)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? colors.replyHighlight.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(highlighted ? colors.replyHighlight.opacity(0.52) : .clear, lineWidth: 1.2).allowsHitTesting(false))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.19), value: highlighted)
        .onHover { hovered = $0 }
        .contextMenu { menuItems }
    }

    @ViewBuilder
    private var messageBody: some View {
        if longContent && !expanded && !model.showRawMarkdown {
            MarkdownContentView(text: String(packet.body.prefix(460)), showRaw: false)
                .frame(maxHeight: 172, alignment: .top).clipped()
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.80), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
            Button("展开全文 · \(packet.body.count) 字") { expanded = true }
                .buttonStyle(.plain).workstationFont(11.5, weight: .medium).foregroundStyle(colors.accent)
        } else {
            MarkdownContentView(text: packet.body, showRaw: model.showRawMarkdown)
            if longContent && !model.showRawMarkdown {
                Button("收起全文") {
                    expanded = false
                    navigation.locate(event.id, from: .original)
                }.buttonStyle(.plain).workstationFont(11.5).foregroundStyle(colors.accent)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            ControlGlyph("point.3.connected.trianglepath.dotted", "在时间线中定位", size: 12) { navigation.locate(packet.id, from: .conversation) }
                .opacity(hovered || highlighted ? 1 : 0)
            if !model.isReadOnly {
                let picked = model.excerptIDs.contains(packet.id)
                ControlGlyph(picked ? "bookmark.fill" : "bookmark", picked ? "从摘录交接中移除" : "加入摘录交接",
                             active: picked, size: 12) { model.toggleExcerpt(packet.id) }
                    .opacity(hovered || highlighted || picked ? 1 : 0)
            }
            Menu { menuItems } label: {
                Image(systemName: "ellipsis").font(.system(size: 13)).foregroundStyle(colors.quiet).frame(width: 21, height: 21)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("消息操作").accessibilityLabel("消息操作")
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("在时间线中定位") { navigation.locate(packet.id, from: .conversation) }
        if let original = event.original {
            Button("查看原消息") { navigation.locate(original.id, from: .original) }
        }
        if let response = event.firstResponse {
            Button("查看回信") { navigation.locate(response.id, from: .original) }
        }
        Button("复制正文") { if model.copy(packet.body) { model.report("已复制正文。") } }
        if !model.isReadOnly {
            Button(model.excerptIDs.contains(packet.id) ? "从摘录交接中移除" : "加入摘录交接") { model.toggleExcerpt(packet.id) }
            if !model.excerptIDs.isEmpty {
                Button("整理摘录并交接（\(model.excerptIDs.count)）…") { model.reviewExcerpts() }
            }
            Button("复制消息 ID") { if model.copy(packet.id.uuidString) { model.report("已复制消息 ID。") } }
            Divider()
            Button("回复这条消息…") { model.openReply(owner, to: packet) }.disabled(owner.root.relay?.isActive == true)
            Button("从这里新建子会话…") { model.openBranch(packet, in: owner) }
            if event.firstResponse == nil {
                Menu("投递结果") {
                    Button("确认已送达") { model.delivery(packet, state: .delivered) }
                    Button("记录未送达…") { onFailure(packet) }
                    if packet.delivery != nil {
                        Button("撤销标记") { model.delivery(packet, state: nil) }
                    }
                }
            }
        }
    }
}

private struct InlineComposer: View {
    @ObservedObject var model: WorkstationModel
    let thread: ConversationThread
    @Environment(\.workstationPalette) private var colors
    @State private var bodyText = ""
    @State private var chosen: Client?
    @FocusState private var focused: Bool
    private var target: Client { chosen ?? thread.waitingFor ?? thread.root.relay?.plan.lead ?? thread.latest.to }
    private var ready: Bool { !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 9) {
                Menu {
                    Button("写回执…") { model.openReply(thread) }
                    Button("记录客户端消息…") { model.openExchange(thread) }
                    Button("将剪贴板存为回执") { model.quickCaptureClipboardReply(for: thread) }
                    Button("新建子会话…") { model.openBranch(thread.latest, in: thread) }
                    Divider()
                    SessionActions(model: model, thread: thread)
                } label: {
                    Image(systemName: "plus.circle").font(.system(size: 17)).foregroundStyle(colors.muted)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("交接、回执和子会话").accessibilityLabel("更多协作操作")
                HStack(spacing: 4) {
                    AgentAvatar(client: target.group, diameter: 23)
                    Menu {
                        ForEach(Client.groups) { client in
                            Button(client.dockLabel) { chosen = client.dockClient }
                                .disabled(thread.currentStage != nil && thread.currentStage?.client.group != client)
                        }
                        Divider()
                        let other: Client = GoogleRoute.saved() == .desktop ? .antigravity : .gemini
                        Button(other == .gemini ? "Gemini 桌面端（手动）" : "Antigravity") { chosen = other }
                            .disabled(thread.currentStage != nil && thread.currentStage?.client != other)
                    } label: {
                        Text(target.groupShortName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    }.menuStyle(.borderlessButton).fixedSize().tint(colors.muted).help("提问对象")
                }.fixedSize()
                TextField("追加问题…", text: $bodyText, axis: .vertical)
                    .lineLimit(1...5).textFieldStyle(.plain).workstationFont(13)
                    .focused($focused)
                    .onSubmit { send() }
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 24))
                        .foregroundStyle(ready ? colors.replyHighlight : colors.quiet.opacity(0.62))
                }.buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command).disabled(!ready)
                .accessibilityLabel("写入黑板").help("写入黑板（⌘↩），不会自动发送到其他应用")
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(colors.field, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(focused ? colors.replyHighlight : colors.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.035), radius: 4, y: 2)
            HStack(spacing: 14) {
                Button { model.openReply(thread) } label: { Label("写回执", systemImage: "arrowshape.turn.up.left") }
                Button { model.openBranch(thread.latest, in: thread) } label: { Label("子会话", systemImage: "arrow.triangle.branch") }
                Spacer(minLength: 2)
                Button { model.openRelay(thread) } label: {
                    Label(ready ? "交给团队" : GoogleRoute.saved() == .desktop ? "团队接力" : "自动接力", systemImage: "play.fill")
                        .foregroundStyle(colors.accent)
                }.help("选择成员和权限，桌面端由你确认交接")
            }
            .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(colors.muted)
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 15).padding(.bottom, 10).padding(.top, 8)
        .onAppear { bodyText = model.drafts[thread.id] ?? "" }
        .onChange(of: bodyText) { _, value in model.drafts[thread.id] = value.isEmpty ? nil : value }
        .onChange(of: thread.latest.id) { chosen = nil }
    }

    private func send() {
        guard ready else { return }
        do {
            try model.addQuestion(bodyText, in: thread, to: target)
            bodyText = ""
            chosen = nil
            focused = true
        } catch { model.report(error.localizedDescription, isError: true) }
    }
}
