import AppKit
import SwiftUI

struct SessionInspector: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var navigation: SessionNavigation
    let timeline: SessionTimeline
    let detached: Bool
    @Environment(\.workstationPalette) private var colors
    @Environment(\.workstationTextScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playing = false
    @State private var revealed = 1
    @State private var flight: UUID?
    @State private var hovered: UUID?
    @State private var isReadingHistory = false
    @State private var newCount = 0

    private var root: ConversationThread { timeline.root }
    private var selection: UUID? { hovered ?? navigation.highlighted }
    private var rows: ArraySlice<SessionTimeline.Event> {
        timeline.events.prefix(playing ? revealed : timeline.events.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            strip
            Rectangle().fill(colors.line.opacity(0.74)).frame(height: 0.7)
            switch navigation.tab {
            case .timeline: timelineView
            case .tasks: taskView
            case .changes: ChangesView(model: model, thread: root)
            case .files: fileView
            }
        }
        .foregroundStyle(colors.ink)
        .background(colors.inspector)
        .onChange(of: navigation.tab) { playing = false; hovered = nil }
        .onChange(of: timeline.events.count) { _, _ in playing = false }
        .onChange(of: navigation.jump) { _, jump in if jump != nil { playing = false } }
        .task(id: flight) {
            guard flight != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1050)) } catch { return }
            flight = nil
        }
    }

    private var strip: some View {
        HStack(spacing: 0) {
            ForEach(InspectorTab.allCases) { tab in
                let current = navigation.tab == tab
                Button {
                    navigation.tab = tab
                } label: {
                    Text(tab.rawValue)
                        .workstationFont(12.5, weight: current ? .semibold : .regular)
                        .foregroundStyle(current ? colors.ink : colors.muted)
                        .lineLimit(1).fixedSize()
                        .frame(height: 39)
                        .overlay(alignment: .bottom) {
                            if current { Capsule().fill(colors.ink).frame(height: 2) }
                        }
                        .padding(.horizontal, 7).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
            }
            Spacer(minLength: 1)
            if navigation.tab == .timeline && timeline.events.count > 1 {
                ControlGlyph(playing ? "stop.fill" : "play.fill", playing ? "结束回放" : "回放会话经过", active: playing, size: 11) {
                    if !playing { revealed = 1; hovered = nil; navigation.clearJump() }
                    playing.toggle()
                }
            }
            ControlGlyph(detached || navigation.panelVisible ? "arrow.down.right.and.arrow.up.left" : "macwindow.on.rectangle",
                         detached || navigation.panelVisible ? "收回独立时间线" : "打开独立悬浮时间线", size: 13) {
                model.onToggleTimelinePanel?()
            }
        }
        .padding(.leading, 9).padding(.trailing, 7)
        .background(colors.sidebar)
    }

    private var timelineView: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let railWidth = max(94, min(248, width * (width < 395 ? 0.313 : 0.343)))
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(rows) { event in
                            if needsDate(event) {
                                Text(event.packet.createdAt.formatted(.dateTime.year().month().day().weekday().locale(Locale(identifier: "zh_CN"))))
                                    .workstationFont(10.5, weight: .medium).foregroundStyle(colors.quiet)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, railWidth + 9).padding(.top, 8).padding(.bottom, 1)
                            }
                            timelineRow(event, railWidth: railWidth)
                                .anchorPreference(key: TimelineAnchors.self, value: .bounds) { [event.id: $0] }
                                .id(event.id)
                        }
                        Color.clear.frame(height: 24).id("end")
                    }
                    .padding(.top, 7)
                    .overlayPreferenceValue(TimelineAnchors.self) { anchors in
                        GeometryReader { proxy in
                            TimelineRail(timeline: timeline, frames: anchors.mapValues { proxy[$0] },
                                         width: railWidth, highlighted: selection, flight: flight) { id in locate(id) }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height > 52
                } action: { _, reading in
                    isReadingHistory = reading
                    if !reading { newCount = 0 }
                }
                .overlay(alignment: .bottom) {
                    if newCount > 0 && !playing {
                        Button("查看 \(newCount) 条新消息") {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { proxy.scrollTo("end", anchor: .bottom) }
                        }
                        .buttonStyle(WorkstationButtonStyle(.secondary, compact: true)).padding(.bottom, 10)
                    }
                }
                .onAppear {
                    if let jump = navigation.jump, timeline.lookup[jump.id] != nil { proxy.scrollTo(jump.id, anchor: .center) }
                }
                .onChange(of: navigation.jump) { _, jump in
                    guard let jump, timeline.lookup[jump.id] != nil else { return }
                    if jump.source == .original || jump.source == .conversation || (jump.source == .panel && !detached) {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) { proxy.scrollTo(jump.id, anchor: .center) }
                    }
                }
                .onChange(of: timeline.events.count) { old, count in
                    guard count > old, let last = timeline.events.last else { return }
                    if isReadingHistory && !last.isUser { newCount += count - old }
                    else {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
                        flight = last.id
                    }
                }
                .task(id: playing) {
                    guard playing else { return }
                    proxy.scrollTo(root.id, anchor: .top)
                    while playing && revealed < timeline.events.count {
                        do { try await Task.sleep(for: .milliseconds(reduceMotion ? 800 : 1180)) } catch { return }
                        guard !Task.isCancelled, playing else { return }
                        revealed += 1
                        flight = timeline.events[revealed - 1].id
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) }
                    }
                    do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
                    playing = false
                }
            }
        }
    }

    private func needsDate(_ event: SessionTimeline.Event) -> Bool {
        guard let index = timeline.lookup[event.id] else { return false }
        if index == 0 { return !Calendar.current.isDateInToday(event.packet.createdAt) }
        return !Calendar.current.isDate(event.packet.createdAt, inSameDayAs: timeline.events[index - 1].packet.createdAt)
    }

    private func locate(_ id: UUID, original: Bool = false) {
        if detached { model.onShowMainWindow?() }
        if playing { playing = false }
        navigation.locate(id, from: original ? .original : (detached ? .panel : .timeline))
    }

    @ViewBuilder private func timelineRow(_ event: SessionTimeline.Event, railWidth: CGFloat) -> some View {
        let showResponse = !playing || (event.firstResponse.flatMap { timeline.lookup[$0.id] } ?? -1) < revealed
        let detail = showResponse ? event.detail : "等待回复"
        let warning = event.failedDelivery || event.failedExecution
        let detailWeight: Font.Weight = warning ? .medium : .regular
        let detailColor: Color = warning ? colors.danger : (event.threadStatus == .archived ? colors.quiet : colors.returnLine)
        let detailLimit: Int = warning ? 3 : 2
        let selected = selection == event.id
        let related = timeline.event(selection).map { $0.original?.id == event.id || $0.firstResponse?.id == event.id } ?? false
        let hasTrip = event.firstResponse != nil && !event.isChild && event.packet.to != timeline.primary && !event.isUser
        let extraSpace: CGFloat = (event.failedDelivery || hasTrip) && !event.isChild ? 96 : (event.kind == .incoming ? 79 : 66)
        VStack(alignment: .leading, spacing: 2) {
            Button { locate(event.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(event.name).workstationFont(12.5, weight: .semibold)
                            .foregroundStyle(colors.ink).lineLimit(1).minimumScaleFactor(0.85)
                        Spacer(minLength: 1)
                        Text(event.packet.createdAt, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                            .font(.system(size: 11 * min(scale, 1.16))).monospacedDigit().foregroundStyle(colors.quiet)
                            .fixedSize()
                    }
                    if let branchTitle = event.branchTitle {
                        Text("子会话 · \(branchTitle)").workstationFont(11).foregroundStyle(colors.quiet).lineLimit(1)
                    }
                    Text(event.summary).workstationFont(12).foregroundStyle(colors.muted)
                        .lineLimit(2).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail)
                            .workstationFont(11.5, weight: detailWeight)
                            .foregroundStyle(detailColor)
                            .lineLimit(detailLimit).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(selected ? colors.hover : related ? colors.returnLine.opacity(0.085) : .clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside { hovered = event.id } else if hovered == event.id { hovered = nil }
            }
            .help(event.name + " · " + event.summary + (event.detail.map { "\n" + $0 } ?? ""))
            .accessibilityHint("定位到对话中的原文")
            if let original = event.original, !event.isChild && event.kind != .turn {
                Button { locate(original.id, original: true) } label: {
                    Label("查看原消息", systemImage: "arrow.turn.down.right")
                        .workstationFont(11.5).foregroundStyle(colors.quiet)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.leading, 8).padding(.bottom, 6)
            }
        }
        .padding(.leading, railWidth)
        .padding(.trailing, 11)
        .padding(.top, 4)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, minHeight: extraSpace * max(0.95, scale), alignment: .topLeading)
        .contextMenu {
            Button("定位到原文") { locate(event.id) }
            if let original = event.original { Button("查看原消息") { locate(original.id, original: true) } }
            if let reply = event.firstResponse { Button("查看回信") { locate(reply.id, original: true) } }
            if event.isChild { Button("打开子会话") { model.selectThread(event.threadID) } }
            if !model.isReadOnly, let owner = timeline.family.first(where: { $0.id == event.threadID }) {
                Button("从这里新建子会话…") { model.openBranch(event.packet, in: owner) }
                Button("回复这条消息…") { model.openReply(owner, to: event.packet) }
            }
        }
    }

    private var taskView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(root.subject).workstationFont(15, weight: .semibold)
                if let state = root.root.relay {
                    section("\(state.plan.mode.title) · \(state.displayPhase)")
                    Text("已完成 \(state.turnCount) 轮 · 最多 \(state.plan.maxTurns) 轮 · \(state.plan.access.title)")
                        .workstationFont(11.5).foregroundStyle(colors.muted)
                    ForEach(state.plan.participants) { agent in
                        HStack(spacing: 7) {
                            AgentAvatar(client: agent, diameter: 23, active: state.next == agent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(state.plan.name(agent)).workstationFont(12, weight: .medium)
                                Text(state.plan.runtime(for: agent)).workstationFont(10.5).foregroundStyle(colors.muted)
                            }
                        }
                    }
                    if let note = state.note { Text(note).workstationFont(11.5).foregroundStyle(colors.muted) }
                }
                if let waiting = root.waitingFor {
                    Label("当前等待 \(waiting.label)", systemImage: "clock").workstationFont(12).foregroundStyle(colors.returnLine)
                } else { Text(root.status.label).workstationFont(12).foregroundStyle(colors.muted) }
                if !root.workflowSteps.isEmpty {
                    section("工作流 · \(root.completedStepCount)/\(root.workflowSteps.count)")
                    ForEach(root.workflowSteps) { step in
                        let done = step.completedPacketID != nil
                        let current = root.currentStage?.index == step.index && root.isActive
                        Button {
                            if let id = step.completedPacketID { locate(id) }
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: done ? "checkmark.circle.fill" : (current ? "record.circle" : "circle"))
                                    .foregroundStyle(done || current ? colors.returnLine : colors.quiet)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("\(step.client.label) · \(step.role)").workstationFont(12.5, weight: .medium)
                                    Text(step.instruction).workstationFont(11.5).foregroundStyle(colors.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!done)
                    }
                }
                let problems = timeline.events.filter { $0.failedDelivery || $0.failedExecution }
                if !problems.isEmpty {
                    section("需要处理 · \(problems.count)")
                    ForEach(problems) { event in
                        Button { locate(event.id) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(event.summary).workstationFont(12.5).lineLimit(2)
                                Text(event.detail ?? "").workstationFont(11.5).foregroundStyle(colors.danger).lineLimit(3)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                section("子会话 · \(timeline.branchCount)")
                ForEach(timeline.family.dropFirst()) { branch in
                    Button { model.selectThread(branch.id) } label: {
                        HStack {
                            ClientGlyph(client: branch.root.to, size: 16).foregroundStyle(colors.signal(branch.root.to))
                            Text(branch.subject).workstationFont(12.5).lineLimit(1)
                            Spacer()
                            Text(branch.root.relay?.displayPhase ?? branch.status.label).workstationFont(11).foregroundStyle(colors.muted)
                            Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(colors.quiet)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if !model.isReadOnly {
                    Button { model.openBranch(root.latest, in: root) } label: { Label("新建子会话", systemImage: "plus") }
                        .buttonStyle(WorkstationButtonStyle(.secondary, compact: true))
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section(_ text: String) -> some View {
        Text(text).workstationFont(11.5, weight: .semibold).foregroundStyle(colors.quiet).padding(.top, 7)
    }

    private var fileView: some View {
        let changes = root.messages.flatMap { $0.runSummary?.changedFiles ?? [] } + (root.root.relay?.plan.sharedPaths ?? [])
        let files = root.attachedFiles + Set(changes).subtracting(root.attachedFiles).sorted()
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let path = root.root.relay?.plan.projectPath ?? root.workspacePath {
                    section("项目目录")
                    fileRow(path, folder: true)
                }
                section("关联文件 · \(files.count)")
                if files.isEmpty {
                    Text("这条会话还没有附件。新建会话或写回执时可以添加。")
                        .workstationFont(12).foregroundStyle(colors.muted)
                } else {
                    ForEach(files, id: \.self) { file in fileRow(file, folder: false) }
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fileRow(_ path: String, folder: Bool) -> some View {
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) :
            URL(fileURLWithPath: root.workspacePath ?? "/", isDirectory: true).appendingPathComponent(path)
        return Button {
            guard FileManager.default.fileExists(atPath: url.path) else {
                model.report("路径已不存在：\(url.path)", isError: true)
                return
            }
            if folder { NSWorkspace.shared.open(url) }
            else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: folder ? "folder" : "doc.text").foregroundStyle(colors.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(url.lastPathComponent).workstationFont(12.5, weight: .medium).lineLimit(1).truncationMode(.middle)
                    Text(url.deletingLastPathComponent().path).workstationFont(10.5).foregroundStyle(colors.quiet).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.system(size: 11)).foregroundStyle(colors.quiet)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(url.path).disabled(model.isReadOnly)
    }
}

private struct ChangesView: View {
    @ObservedObject var model: WorkstationModel
    let thread: ConversationThread
    @State private var diff: String?
    @State private var capturing = false
    @State private var note: String?
    @Environment(\.workstationPalette) private var colors

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(thread.messages.filter { $0.runSummary != nil }) { packet in
                    if let run = packet.runSummary {
                        Text("Codex · \(run.label)").workstationFont(12, weight: .medium)
                        ForEach(run.changedFiles, id: \.self) { file in
                            Label(file, systemImage: "doc.text").workstationFont(11.5)
                                .lineLimit(2).foregroundStyle(colors.muted).textSelection(.enabled)
                        }
                    }
                }
                Text(diff == nil ? "交接时的 Git 快照" : "当前项目 · 临时快照")
                    .workstationFont(13, weight: .semibold)
                if let path = thread.root.relay?.plan.projectPath ?? thread.workspacePath, !model.isReadOnly {
                    HStack {
                        Button(capturing ? "读取中…" : "查看当前改动") {
                            capturing = true
                            Task {
                                let snapshot = await Task.detached(priority: .userInitiated) {
                                    GitContextHelper.captureSnapshot(at: path)
                                }.value
                                note = snapshot == nil ? "无法读取 Git 改动，请检查项目目录。" : nil
                                diff = snapshot.map(GitContextHelper.formatSnapshotMarkdown)
                                capturing = false
                            }
                        }.buttonStyle(WorkstationButtonStyle(.secondary, compact: true)).disabled(capturing)
                        if diff != nil {
                            Button("返回交接快照") { diff = nil }.buttonStyle(.plain).foregroundStyle(colors.accent)
                        }
                    }
                }
                if let note { Text(note).workstationFont(12).foregroundStyle(colors.danger) }
                if let text = diff ?? thread.gitDiffSummary {
                    MarkdownContentView(text: text, showRaw: model.showRawMarkdown)
                } else {
                    Text("这次交接没有附带 Git 快照。").workstationFont(12).foregroundStyle(colors.muted)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DetachedTimeline: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var navigation: SessionNavigation
    @ObservedObject var theme: WorkstationThemeStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = theme.palette(for: scheme)
        VStack(spacing: 0) {
            if let thread = model.selectedThread, let timeline = model.timeline {
                HStack(spacing: 8) {
                    Circle().fill(thread.isActive ? colors.returnLine : colors.quiet).frame(width: 6, height: 6)
                    Text((model.isTranscript ? "只读 · " : model.isReadOnly ? "示例 · " : "") + thread.subject).workstationFont(12.5, weight: .semibold).lineLimit(1)
                    Spacer()
                    if timeline.branchCount > 0 { Text("\(timeline.branchCount) 个子会话").workstationFont(11).foregroundStyle(colors.quiet) }
                }
                .padding(.horizontal, 14).frame(height: 34).background(colors.sidebar)
                SessionInspector(model: model, navigation: navigation, timeline: timeline, detached: true)
                    .id(thread.id)
            } else {
                Button("打开工作站并选择会话") { model.onShowMainWindow?() }
                    .buttonStyle(WorkstationButtonStyle(.secondary))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(colors.ink).background(colors.inspector)
        .environment(\.workstationPalette, colors)
        .environment(\.workstationTextScale, WorkstationTextSize.scale(for: theme.fontPercent))
    }
}
