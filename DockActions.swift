import AppKit
import SwiftUI

/// Keep the palette in its own panel. A menu attached directly to a 42–86 pt
/// borderless panel can inherit its content width and collapse every menu title.
enum DockPage: Equatable {
    case home, agent(Client), split, edges, avatars, themes, waiting(Client), sizes

    var title: String {
        switch self {
        case .home: "无语工作站"
        case .agent(let client): client.dockLabel
        case .split: "窗口分屏"
        case .edges: "停靠位置"
        case .avatars: "头像风格"
        case .themes: "选择主题"
        case .waiting(let client): "\(client.groupShortName) 的待办"
        case .sizes: "尺寸预设"
        }
    }
}

@MainActor
struct DockCommand {
    let title: String
    let icon: String
    let selected: Bool
    let divider: Bool
    let page: DockPage?
    let perform: () -> Void

    init(_ title: String, _ icon: String, selected: Bool = false, divider: Bool = false,
         page: DockPage? = nil, perform: @escaping () -> Void = {}) {
        self.title = title
        self.icon = icon
        self.selected = selected
        self.divider = divider
        self.page = page
        self.perform = perform
    }

    static func commands(for page: DockPage, model: WorkstationModel) -> [Self] {
        switch page {
        case .home:
            var rows = [
                Self("接力看板", "waveform.path.ecg") { model.onShowBoard?(nil) },
                Self(GoogleRoute.saved() == .desktop ? "新建协作" : "新建自动协作", "plus.circle") { model.openRelay() },
                Self("新建手动会话", "square.and.pencil") { model.openCompose(.custom) },
                Self(model.isMainWindowVisible ? "收起工作台" : "展开工作台", "macwindow") { model.onToggleMainWindow?() },
                Self(model.navigation.panelVisible ? "收回独立时间线" : "打开独立时间线", "point.3.connected.trianglepath.dotted") { model.onToggleTimelinePanel?() },
            ]
            if let active = model.activePendingThread {
                rows.append(Self("当前会话自动接力", "arrow.triangle.2.circlepath") { model.openRelay(active) })
                rows.append(Self("剪贴板存回执", "clipboard") { model.quickCaptureClipboardReply(for: active) })
            }
            rows += [
                Self("窗口分屏", "rectangle.split.2x1", divider: true, page: .split),
                Self("停靠位置与尺寸", "arrow.up.left.and.arrow.down.right", page: .edges),
                Self("头像风格", "person.crop.circle", page: .avatars),
                Self("配色主题", "paintpalette", page: .themes),
                Self("靠边唤出，移开收起", "sidebar.right", selected: model.autoHideDock, divider: true) { model.autoHideDock.toggle() },
                Self(model.compactDock ? "切换为完整工具栏" : "切换为头像胶囊", "switch.2") { model.compactDock.toggle() },
                Self("工作站设置", "gearshape") { model.openSettings() },
                Self("隐藏悬浮栏", "eye.slash") { model.onToggleStageBar?() },
            ]
            return rows
        case .agent(let client):
            let main = client.dockClient
            var rows = [Self("打开 \(main.label)", "arrow.up.forward.app") { model.focusTab(main) }]
            rows.append(Self("\(client.groupShortName) 的接力看板", "waveform.path.ecg") { model.onShowBoard?(client) })
            if client == .antigravity {
                let alternate: Client = main == .gemini ? .antigravity : .gemini
                rows.append(Self(alternate == .gemini ? "打开 Gemini 桌面端" : "打开 Antigravity", "macwindow") { model.focusTab(alternate) })
            }
            let count = model.board.items.count { $0.responsibility(client) != nil }
            if count > 0 { rows.append(Self("待办会话 · \(count)", "tray", page: .waiting(client))) }
            for other in Client.allCases where other != main {
                rows.append(Self("与 \(other.label) 双拼", "rectangle.split.2x1") { model.applySplit(main, other) })
            }
            rows.append(Self("全部操作", "ellipsis.circle", divider: true, page: .home))
            return rows
        case .waiting(let client):
            return model.board.items.filter { $0.responsibility(client) != nil }.map { item in
                Self(item.thread.subject, "bubble.left") { model.locateOnBoard(item.latest) }
            }
        case .split:
            return [
                Self("Codex 与 Antigravity", "rectangle.split.2x1") { model.applySplit(.codex, .antigravity) },
                Self("Codex 与 Gemini 桌面端", "rectangle.split.2x1") { model.applySplit(.codex, .gemini, ratio: 0.54) },
                Self("Codex 与 Claude", "rectangle.split.2x1") { model.applySplit(.codex, .claude) },
                Self("Codex 与 DSH", "rectangle.split.2x1") { model.applySplit(.codex, .dsh) },
                Self("Antigravity 与 Gemini", "rectangle.split.2x1") { model.applySplit(.antigravity, .gemini) },
                Self("Codex、反重力与 Gemini", "rectangle.split.3x1", divider: true) { model.applyThreeSplit(.codex, .antigravity, .gemini) },
                Self("Codex、反重力与 Claude", "rectangle.split.3x1") { model.applyThreeSplit(.codex, .antigravity, .claude) },
            ]
        case .edges:
            var rows = StageBarEdge.allCases.map { edge in
                Self("停靠在\(edge.label)", edge.symbolName, selected: edge == model.stageBarEdge) { model.stageBarEdge = edge }
            }
            if model.compactDock {
                rows.append(Self("重置胶囊尺寸与位置", "arrow.counterclockwise", divider: true) {
                    CapsuleGeometry.reset(vertical: model.stageBarEdge.isVertical)
                    model.onDockGeometryChanged?()
                })
                rows.append(Self("精确调整尺寸", "slider.horizontal.3") { model.openSettings() })
            } else {
                rows.append(Self("尺寸预设", "ruler", divider: true, page: .sizes))
                rows.append(Self("悬浮调节长宽", "slider.horizontal.3") { model.onToggleDockSizeHud?() })
                rows.append(Self("重置工具栏尺寸", "arrow.counterclockwise") { model.resetDockDimensions() })
            }
            return rows
        case .avatars:
            let current = AvatarStyle(rawValue: UserDefaults.standard.string(forKey: AvatarStyle.key) ?? "") ?? .chibi
            return AvatarStyle.allCases.map { style in
                Self(style.title, "person.crop.circle", selected: style == current) {
                    UserDefaults.standard.set(style.rawValue, forKey: AvatarStyle.key)
                }
            }
        case .themes:
            return WorkstationThemePreset.allCases.map { preset in
                Self(preset.label, "paintpalette", selected: model.themeStore.preset == preset && !model.themeStore.hasCustomOverrides) {
                    model.themeStore.selectPreset(preset)
                }
            } + [Self("自定义配色", "slider.horizontal.3", divider: true) { model.openSettings() }]
        case .sizes:
            if model.stageBarEdge.isVertical {
                return [66,80,132,166].map { width in
                    Self("宽度 \(width) pt", "arrow.left.and.right") { model.setDockVerticalWidth(CGFloat(width)) }
                } + [58,76,90,100].map { amount in
                    Self("长度 \(amount)% 屏高", "arrow.up.and.down", divider: amount == 58) { model.setDockVerticalLengthPercent(CGFloat(amount)) }
                }
            }
            return [42,48,58].map { height in
                Self("高度 \(height) pt", "arrow.up.and.down") { model.setDockHorizontalHeight(CGFloat(height)) }
            } + [75,90,98].map { amount in
                Self("长度 \(amount)% 屏宽", "arrow.left.and.right", divider: amount == 75) { model.setDockHorizontalLengthPercent(CGFloat(amount)) }
            }
        }
    }
}

struct DockPaletteLayout {
    static let width: CGFloat = 284
    static let rowHeight: CGFloat = 34

    @MainActor static func height(_ rows: [DockCommand], visible: CGRect) -> CGFloat {
        min(visible.height - 20, 54 + CGFloat(rows.count) * rowHeight + CGFloat(rows.count { $0.divider }) * 9)
    }

    static func frame(edge: StageBarEdge, bar: CGRect, height: CGFloat, visible: CGRect) -> CGRect {
        let gap: CGFloat = 10
        let bounds = visible.insetBy(dx: 9, dy: 9)
        let w = min(width, bounds.width)
        let h = min(height, bounds.height)
        var x = bar.midX - w / 2, y = bar.midY - h / 2
        switch edge {
        case .left: x = bar.maxX + gap
        case .right: x = bar.minX - w - gap
        case .top: y = bar.minY - h - gap
        case .bottom: y = bar.maxY + gap
        }
        return CGRect(x: max(bounds.minX, min(bounds.maxX - w, x)).rounded(),
                      y: max(bounds.minY, min(bounds.maxY - h, y)).rounded(), width: w, height: h)
    }
}

struct DockActionsView: View {
    let page: DockPage
    let rows: [DockCommand]
    let go: (DockPage) -> Void
    let close: () -> Void
    @Environment(\.workstationPalette) private var colors
    @State private var focus: Int?
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if page != .home {
                    ControlGlyph("chevron.left", "返回全部操作", size: 12) { go(.home) }
                } else { StationBadge(size: 25) }
                Text(page.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 2)
                ControlGlyph("xmark", "关闭菜单", size: 11, action: close)
                    .keyboardShortcut(.cancelAction)
            }.frame(height: 40).padding(.horizontal, 11)
            Rectangle().fill(colors.line).frame(height: 1)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, command in
                        if command.divider {
                            Rectangle().fill(colors.line).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6)
                        }
                        Button {
                            if let child = command.page { go(child) }
                            else { close(); command.perform() }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: command.icon)
                                    .font(.system(size: 13, weight: .medium)).frame(width: 18)
                                    .foregroundStyle(command.selected ? colors.accent : colors.muted)
                                Text(command.title)
                                    .font(.system(size: 13, weight: command.selected ? .semibold : .regular))
                                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                                Spacer(minLength: 4)
                                if command.selected { Image(systemName: "checkmark").foregroundStyle(colors.accent) }
                                if command.page != nil { Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(colors.quiet) }
                            }
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity).frame(height: DockPaletteLayout.rowHeight)
                            .background(focus == index ? colors.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(command.title)
                        .onHover { inside in
                            if inside { focus = index } else if focus == index { focus = nil }
                        }
                    }
                }.padding(.horizontal, 6).padding(.vertical, 6)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .foregroundStyle(colors.ink)
        .background(colors.sidebar, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(colors.line, lineWidth: 1).allowsHitTesting(false))
    }
}
