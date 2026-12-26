import AppKit
import SwiftUI

enum BoardPreferences {
    static let hover = "workstation.hud.board.hover"
    static let alerts = "workstation.hud.board.alerts"
    static let titles = "workstation.hud.board.titles"
    static let sound = "workstation.hud.board.sound"
    enum Trigger: String, CaseIterable {
        case dwell = "悬停", option = "按住 ⌥ 悬停", manual = "仅手动"
    }
    static func enabled(_ key: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? (key != titles)
    }
    static func allowsHover(option: Bool, defaults: UserDefaults = .standard) -> Bool {
        let choice = defaults.string(forKey: hover).flatMap(Trigger.init(rawValue:)) ?? .dwell
        return choice == .dwell || (choice == .option && option)
    }
}

@MainActor
final class BoardPresentation: ObservableObject {
    @Published var client: Client?
    @Published var pinned: Bool
    @Published var compact = false
    @Published var showQuota = false
    var trackedID: UUID?
    @Published var tour: RelayTour?
    @Published var step = 0
    var resize: ((CGFloat) -> Void)?
    var preview: SessionPreview? { tour?.stages[step] }

    init(client: Client? = nil, pinned: Bool = false) {
        self.client = client?.group
        self.pinned = pinned
    }

    func demonstrate() {
        compact = false
        showQuota = false
        client = nil
        pinned = true
        step = 0
        tour = RelayTour()
    }
}

private enum BoardFilter: String, CaseIterable {
    case all = "全部", open = "接力中", attention = "待处理", done = "已完成"
    func accepts(_ item: BoardItem) -> Bool {
        switch self {
        case .all: true
        case .attention: item.phase.needsAttention
        case .done: item.phase == .done
        case .open: item.phase == .working || item.phase == .waiting
        }
    }
}

extension BoardPhase {
    func color(_ p: WorkstationPalette) -> Color {
        switch self {
        case .failed: p.danger
        case .needsUser, .limit, .paused: p.warning
        case .working: p.replyHighlight
        case .waiting, .missing: p.muted
        case .done: p.returnLine
        }
    }
    var icon: String {
        switch self {
        case .failed: "exclamationmark.circle.fill"
        case .needsUser: "questionmark.bubble.fill"
        case .limit: "hourglass"
        case .paused: "pause.circle.fill"
        case .working: "waveform"
        case .waiting: "clock"
        case .done: "checkmark.circle.fill"
        case .missing: "minus.circle"
        }
    }
}

struct RelayBoardView: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var state: BoardPresentation
    @ObservedObject private var theme: WorkstationThemeStore
    let close: () -> Void
    @State private var filter = BoardFilter.all
    @State private var selected: UUID?
    @State private var availableHeight: CGFloat = 600
    @State private var wantedHeight: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var p: WorkstationPalette { theme.palette(for: scheme) }
    private var demo: Bool { state.tour != nil || model.showingTour }

    init(model: WorkstationModel, state: BoardPresentation, close: @escaping () -> Void) {
        self.model = model
        self.state = state
        self.theme = model.themeStore
        self.close = close
    }

    var body: some View {
        let snapshot = state.preview.map { RelayBoard($0.threads) } ?? model.displayedBoard
        let matching = snapshot.items.filter { $0.involves(state.client) }
        let shown = matching.filter(filter.accepts)
        let focus = state.compact ? snapshot.items.first { $0.id == state.trackedID } : (shown.first { $0.id == selected } ?? shown.first)
        let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
        let browsing = state.tour == nil && !snapshot.items.isEmpty
        let chrome: CGFloat = state.tour != nil ? 146 : (browsing ? 201 : 104)
        Group {
            if state.showQuota {
                QuotaView(monitor: model.quotaMonitor, back: { state.showQuota = false }, close: close,
                          resize: { state.resize?($0) })
            } else if state.compact {
                miniature(focus, pending: snapshot.items.count { $0.phase.needsAttention })
            } else {
                full(snapshot, matching, shown, focus, browsing: browsing, chrome: chrome)
            }
        }
        .onChange(of: state.showQuota) { _, show in if !show { state.resize?(wantedHeight) } }
        .onChange(of: state.compact) { _, compact in
            state.resize?(compact ? 65 : wantedHeight)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { availableHeight = $0 }
        .foregroundStyle(p.ink).tint(p.returnLine)
        .environment(\.workstationPalette, p)
        .background {
            ZStack(alignment: .top) {
                p.sidebar
                LinearGradient(colors: [p.signal(state.client ?? .antigravity).opacity(0.12), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing).frame(height: 144)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.line, lineWidth: 1).allowsHitTesting(false))
    }

    private func full(_ snapshot: RelayBoard, _ matching: [BoardItem], _ shown: [BoardItem],
                      _ focus: BoardItem?, browsing: Bool, chrome: CGFloat) -> some View {
        VStack(spacing: 0) {
            header(focus)
            if state.tour != nil { tourControls }
            else if browsing {
                if availableHeight >= 480 || wantedHeight <= availableHeight + 4 { BoardStats(board: snapshot, client: state.client) }
                filters(matching)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 10) {
                        if let focus {
                            BoardFeature(item: focus, model: model, team: model.team, demo: demo,
                                         open: locate, compare: { target in
                                             if let preview = state.preview { model.present(preview) }
                                             if model.isReadOnly && !demo { model.toggleExample() }
                                             model.compareReviews(target)
                                         }).id("focus")
                            if shown.count > 1 {
                                HStack {
                                    Text("其他会话").font(.system(size: 11, weight: .semibold)).foregroundStyle(p.muted)
                                    Spacer()
                                    Text("点击切换").font(.system(size: 10.5)).foregroundStyle(p.quiet)
                                }.padding(.horizontal, 4).padding(.top, 2)
                                LazyVStack(spacing: 3) {
                                    ForEach(shown) { item in
                                        if item.id != focus.id {
                                            BoardListRow(item: item) {
                                                selected = item.id
                                                proxy.scrollTo("focus", anchor: .top)
                                            }
                                        }
                                    }
                                }
                            }
                        } else { empty }
                    }.padding(.vertical, 5).padding(.horizontal, 13)
                        .onGeometryChange(for: CGFloat.self) { min(600, ceil($0.size.height + chrome + 4)) } action: { height in
                            wantedHeight = height
                            state.resize?(height)
                        }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: state.client) { reset(); proxy.scrollTo("focus", anchor: .top) }
                .onChange(of: filter) { selected = nil; proxy.scrollTo("focus", anchor: .top) }
            }
            footer
        }
    }

    private func miniature(_ item: BoardItem?, pending: Int) -> some View {
        HStack(spacing: 5) {
            Button {
                if let item { locate(item.latest) } else { state.compact = false }
            } label: {
                HStack(spacing: 10) {
                    if let item {
                        HStack(spacing: -9) {
                            AgentAvatar(client: item.gathering ? item.lead : item.actor, diameter: 33)
                                .padding(1).background(p.sidebar, in: Circle())
                            if item.gathering, let next = item.branches.first(where: { $0.phase != .done }) {
                                AgentAvatar(client: next.job.to, diameter: 27)
                                    .padding(1.5).background(p.sidebar, in: Circle())
                            }
                        }
                    } else { StationBadge(size: 32) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item?.thread.subject ?? "接力看板").font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 4) {
                            if let item {
                                Image(systemName: item.phase.icon)
                                Text(item.status)
                            } else { Text("原会话已归档或移除") }
                            if pending > 0 && item?.phase.needsAttention != true {
                                Text("· \(pending) 待处理").foregroundStyle(p.warning)
                            }
                        }.lineLimit(1).minimumScaleFactor(0.85).font(.system(size: 11))
                            .foregroundStyle(item?.phase.color(p) ?? p.muted)
                    }
                    Spacer(minLength: 2)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(item == nil ? "展开看板" : "回到会话")
            ControlGlyph("arrow.up.left.and.arrow.down.right", "展开接力看板", size: 12) { state.compact = false }
            ControlGlyph("xmark", "关闭接力条", size: 11, action: close).keyboardShortcut(.cancelAction)
        }.padding(.leading, 13).padding(.trailing, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func locate(_ target: BoardTarget) {
        if let preview = state.preview { model.present(preview) }
        model.locateOnBoard(target, tour: demo)
    }

    private func reset() { filter = .all; selected = nil }

    private func header(_ focus: BoardItem?) -> some View {
        HStack(spacing: 8) {
            if let client = state.client { AgentAvatar(client: client, diameter: 29) }
            else { StationBadge(size: 30) }
            VStack(alignment: .leading, spacing: 2) {
                Text(state.client.map(\.dockLabel) ?? "接力看板")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(p.ink).lineLimit(1)
                if demo {
                    Text("离线示例 · 不调用模型").foregroundStyle(p.returnLine)
                } else if let client = state.client {
                    Text(model.stageManager.runningClients.contains { $0.group == client.group } ?
                         "客户端已打开 · 相关会话" : "客户端未打开 · 相关会话")
                } else { Text("无语工作站 · 全部项目") }
            }.font(.system(size: 11)).foregroundStyle(p.muted).lineLimit(1)
            Spacer(minLength: 2)
            if state.tour == nil {
                Menu {
                    Button("全部成员") { state.client = nil }
                    ForEach(Client.groups) { client in
                        Button(client.dockLabel) { state.client = client }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 13, weight: .medium))
                        .foregroundStyle(state.client == nil ? p.muted : p.returnLine).frame(width: 25, height: 26)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("按成员筛选").help("按成员筛选")
            }
            if let focus, state.tour == nil {
                ControlGlyph("arrow.down.right.and.arrow.up.left", "只跟踪这一项，收成接力条", size: 12) {
                    selected = focus.id
                    state.trackedID = focus.id
                    filter = .all
                    state.pinned = true
                    state.compact = true
                }
            }
            ControlGlyph(state.pinned ? "pin.fill" : "pin", state.pinned ? "取消固定，移开自动收起" : "固定看板",
                         active: state.pinned, size: 13) { state.pinned.toggle() }
            ControlGlyph("xmark", "关闭接力看板", size: 12, action: close)
                .keyboardShortcut(.cancelAction)
        }.frame(height: 55).padding(.leading, 16).padding(.trailing, 12)
    }

    private func filters(_ items: [BoardItem]) -> some View {
        HStack(spacing: 3) {
            ForEach(BoardFilter.allCases, id: \.self) { option in
                let count = items.count(where: option.accepts)
                let active = filter == option
                Button { filter = option } label: {
                    HStack(spacing: 4) {
                        Text(option.rawValue)
                        Text("\(count)").monospacedDigit().foregroundStyle(option == .attention && count > 0 ? p.warning : (active ? p.ink : p.muted))
                    }
                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.78)
                    .frame(maxWidth: .infinity).frame(height: 26)
                    .foregroundStyle(active ? p.ink : p.muted)
                    .background(active ? p.surface : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(active ? p.line : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(3).background(p.codeSurface, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
    }

    private var tourControls: some View {
        HStack(spacing: 9) {
            Text("\(state.step + 1) / 4").monospacedDigit().fontWeight(.semibold).foregroundStyle(p.returnLine)
            Text(RelayTour.titles[state.step]).fontWeight(.medium)
            Spacer(minLength: 1)
            ControlGlyph("chevron.left", "上一步", size: 11) { state.step = max(0, state.step - 1) }
                .disabled(state.step == 0)
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { state.step = (state.step + 1) % 4 }
            } label: {
                Label(state.step == 3 ? "重看" : "下一步", systemImage: state.step == 3 ? "arrow.uturn.backward" : "arrow.right")
                    .foregroundStyle(p.returnLine).padding(7).background(p.successWash, in: Capsule())
            }.buttonStyle(.plain)
        }.font(.system(size: 12)).padding(.horizontal, 18).padding(.bottom, 8)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            HStack(spacing: -5) {
                ForEach(Client.groups) { agent in
                    AgentAvatar(client: agent, diameter: 39).padding(2)
                        .background(p.surface, in: Circle())
                }
            }.padding(.bottom, 4)
            Text(state.client.map { "\($0.groupShortName) 暂无相关会话" } ?? (filter == .all ? "团队准备好了" : "这里暂时没有会话"))
                .font(.system(size: 15, weight: .semibold))
            if filter != .all || state.client != nil {
                Button("查看所有会话") { state.client = nil; reset() }.buttonStyle(.plain).foregroundStyle(p.returnLine)
            } else {
                Text("发起协作后，在这里看谁接手、谁回信。\n先用四步示例试一次并行复核。")
                    .foregroundStyle(p.muted).lineSpacing(3).multilineTextAlignment(.center)
                Button { reset(); state.demonstrate() } label: {
                    Label("看接力示例", systemImage: "play.circle.fill")
                        .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).frame(height: 30)
                        .foregroundStyle(p.returnLine).background(p.successWash, in: Capsule())
                }.buttonStyle(.plain).padding(.top, 4)
            }
        }.font(.system(size: 12)).frame(maxWidth: .infinity).padding(.vertical, 25)
            .background(p.surface, in: RoundedRectangle(cornerRadius: 15))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if state.tour != nil {
                Button("退出演示") { state.tour = nil; reset() }
                Spacer()
                Text("模拟数据 · 不写入黑板").foregroundStyle(p.muted)
            } else {
                if !model.excerptIDs.isEmpty && !model.isReadOnly {
                    Button { model.reviewExcerpts() } label: {
                        Label("整理摘录 \(model.excerptIDs.count)", systemImage: "bookmark.fill")
                    }.foregroundStyle(p.returnLine)
                } else if model.displayedBoard.items.isEmpty {
                    Text("⌥⌘B  快速打开").font(.system(size: 11)).foregroundStyle(p.muted)
                } else {
                    Button { reset(); state.demonstrate() } label: {
                        Label("离线演示", systemImage: "play.circle")
                    }
                }
                Spacer(minLength: 4)
                Button { state.pinned = true; state.showQuota = true } label: {
                    Label("查额度", systemImage: "chart.pie").lineLimit(1)
                }.help("查看运行端额度，需手动查询")
                ControlGlyph("gearshape", "看板与提醒设置", size: 13) { close(); model.openSettings() }
                Button { close(); model.openRelay() } label: {
                    Label("新建协作", systemImage: "plus")
                        .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).frame(height: 29)
                        .foregroundStyle(p.accentText).background(p.accent, in: Capsule())
                }
            }
        }.font(.system(size: 12, weight: .medium)).foregroundStyle(p.muted).buttonStyle(.plain)
            .frame(height: 49).padding(.horizontal, 17)
            .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
    }
}

private struct BoardStats: View {
    let board: RelayBoard
    let client: Client?
    @Environment(\.workstationPalette) private var p
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { tick in
            let stats = board.activity(for: client, now: tick.date)
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(stats.replies)").font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("份回信").font(.system(size: 12, weight: .medium))
                        Text("近 24 小时").font(.system(size: 10.5)).foregroundStyle(p.muted)
                    }
                    Text(stats.replies == 0 ? "等待第一份回信" : stats.totals)
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(p.muted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .help("仅统计近 24 小时未归档的工作站回信。分数表示上报用量的回信数，未上报的部分不估算。")
                }
                Spacer(minLength: 0)
                let peak = stats.hours.max() ?? 0
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(0..<24, id: \.self) { index in
                        let value = stats.hours[index]
                        Capsule().fill(value == 0 ? p.line : p.returnLine.opacity(0.48 + 0.52 * Double(value) / Double(peak)))
                            .frame(width: 4, height: value == 0 ? 3 : 6 + 24 * CGFloat(value) / CGFloat(peak))
                            .help("距今 \(23-index)–\(24-index) 小时 · \(value) 份回信")
                    }
                }.frame(height: 31, alignment: .bottom)
                    .accessibilityElement(children: .ignore).accessibilityLabel("每小时回信量，最多 \(peak) 份")
            }.padding(.horizontal, 19).frame(height: 49)
        }
    }
}

private struct BoardListRow: View {
    let item: BoardItem
    let choose: () -> Void
    @State private var hover = false
    @Environment(\.workstationPalette) private var p

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 9) {
                AgentAvatar(client: item.gathering ? item.lead : item.actor, diameter: 29)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.thread.subject).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    HStack(spacing: 5) {
                        Image(systemName: item.phase.icon)
                        Text(item.status).lineLimit(1)
                        Text("·").foregroundStyle(p.quiet)
                        Text(item.updated, style: .time).foregroundStyle(p.muted)
                    }.font(.system(size: 10.5)).foregroundStyle(item.phase.color(p))
                }
                Spacer(minLength: 1)
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(p.quiet)
            }.padding(.horizontal, 8).frame(height: 46)
                .background(hover ? p.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help(item.thread.subject)
    }
}
