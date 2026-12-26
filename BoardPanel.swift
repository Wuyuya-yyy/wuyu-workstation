import AppKit
import SwiftUI

@MainActor
private final class BoardPanel: NSPanel {
    var escape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { escape?() }

    init(_ rect: CGRect, title: String) {
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.title = title
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    func display<Content: View>(_ view: Content, manual: Bool = false) {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = CGRect(origin: .zero, size: frame.size)
        contentView = host
        if manual { makeKeyAndOrderFront(nil) }
        orderFrontRegardless()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = 0.2
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.135
                animator().alphaValue = 1
            }
        }
    }
}

/// A single interactive HUD and a separate short-lived, non-activating card.
/// No global event tap, Accessibility grant, screen recording or system banner.
@MainActor
final class BoardController {
    private let model: WorkstationModel
    private let anchor: () -> BoardAnchor?
    private let blocked: () -> Bool
    private let pointer: () -> CGPoint
    private var board: BoardPanel?
    private var presentation: BoardPresentation?
    private var hoverTask: Task<Void, Never>?
    private var departureTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var noticePanel: BoardPanel?
    private var notices: [BoardNotice] = []
    private var pointerClient: Client?
    private var generation = 0
    private var height: CGFloat = 510
    var pinned: Bool { presentation?.pinned == true }
    var compact: Bool { presentation?.compact == true }
    var isVisible: Bool { board?.isVisible == true }
    var hasNotice: Bool { noticePanel?.isVisible == true }

    init(model: WorkstationModel, anchor: @escaping () -> BoardAnchor?, blocked: @escaping () -> Bool,
         pointer: @escaping () -> CGPoint = { NSEvent.mouseLocation }) {
        self.model = model
        self.anchor = anchor
        self.blocked = blocked
        self.pointer = pointer
    }

    func hover(_ client: Client?, inside: Bool) {
        if !inside && pointerClient != client { return }
        pointerClient = inside ? client : nil
        hoverTask?.cancel()
        guard inside, presentation?.pinned != true, hoverAllowed else { return }
        let delay = isVisible ? 180 : 360
        hoverTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, self.hoverAllowed, self.presentation?.pinned != true,
                  self.anchor()?.dock?.contains(self.pointer()) == true else { return }
            self.show(client, manual: false)
        }
    }

    private var hoverAllowed: Bool {
        !blocked() && model.sheet == nil && model.isStageBarVisible && NSEvent.pressedMouseButtons == 0 &&
        BoardPreferences.allowsHover(option: NSEvent.modifierFlags.contains(.option))
    }

    func reposition() {
        guard let box = board, let origin = anchor() else { return }
        let frame = origin.frame(width: compact ? 304 : 392, height: compact ? 65 : height)
        if box.frame != frame { box.setFrame(frame, display: true) }
    }

    func showTour() {
        dismiss()
        show(nil, manual: true)
        presentation?.demonstrate()
    }

    func show(_ client: Client?, manual: Bool) {
        guard model.sheet == nil, manual || !blocked(), let origin = anchor() else { return }
        if let current = presentation, isVisible {
            if manual && current.pinned && (client == nil || current.client == client?.group) { dismiss(); return }
            current.compact = false
            current.showQuota = false
            current.client = client?.group
            if manual { current.pinned = true; board?.makeKeyAndOrderFront(nil) }
            return
        }
        clearNotice()
        let ui = BoardPresentation(client: client, pinned: manual)
        height = model.displayedBoard.items.isEmpty ? 342 : 510
        let box = BoardPanel(origin.frame(height: height), title: "无语工作站接力看板")
        ui.resize = { [weak self, weak box] height in
            guard let self, let box, self.board === box else { return }
            if !self.compact && height > 0 { self.height = height }
            self.reposition()
        }
        board = box
        presentation = ui
        box.escape = { [weak self] in self?.dismiss() }
        box.display(RelayBoardView(model: model, state: ui, close: { [weak self] in self?.dismiss() }), manual: manual)
        departureTask?.cancel()
        departureTask = Task { @MainActor [weak self] in
            var grace = BoardDeparture()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(95)) } catch { break }
                guard let self, let panel = self.board, panel.isVisible else { break }
                let keep = self.presentation?.pinned == true || self.blocked() || NSEvent.pressedMouseButtons != 0
                if grace.shouldClose(self.pointer(), at: ProcessInfo.processInfo.systemUptime,
                                     dock: self.anchor()?.dock, panel: panel.frame, held: keep) {
                    self.dismiss()
                    break
                }
            }
        }
    }

    func dismiss() {
        hoverTask?.cancel()
        hoverTask = nil
        departureTask?.cancel()
        departureTask = nil
        board?.orderOut(nil)
        board = nil
        presentation = nil
        pointerClient = nil
        clearNotice()
    }

    func update(_ incoming: [BoardNotice], reading: UUID?) {
        guard BoardPreferences.enabled(BoardPreferences.alerts), !model.isReadOnly, model.sheet == nil,
              model.isStageBarVisible, !isVisible, !blocked() else {
            clearNotice()
            return
        }
        // Use the current state even for status-only updates. A retry, deletion
        // or archive should withdraw a card before its timeout.
        let byID = Dictionary(uniqueKeysWithValues: model.board.items.map { ($0.id, $0) })
        let old = notices
        notices = notices.filter { notice in
            guard let item = byID[notice.target.threadID], item.latest == notice.target, reading != item.id else { return false }
            if notice.urgent { return item.phase.needsAttention && item.phase != .paused }
            return item.phase != .working && !item.phase.needsAttention
        }
        for notice in incoming.reversed() where notice.target.threadID != reading {
            notices.removeAll { $0.target.threadID == notice.target.threadID }
            notices.insert(notice, at: 0)
        }
        guard notices != old else { return }
        presentNext()
    }

    private func presentNext() {
        noticeTask?.cancel()
        noticePanel?.orderOut(nil)
        noticePanel = nil
        generation += 1
        let id = generation
        guard let event = notices.first(where: \.urgent) ?? notices.first,
              let origin = anchor(), let row = model.board.items.first(where: { $0.latest == event.target }) else {
            notices = []
            return
        }
        let box = BoardPanel(origin.frame(width: 332, height: 83), title: "无语工作站接力提醒")
        let showTitles = BoardPreferences.enabled(BoardPreferences.titles)
        let card = BoardNoticeView(notice: event, subject: showTitles ? row.thread.subject : nil,
                                   others: notices.count - 1, theme: model.themeStore,
                                   open: { [weak self] in
                                       guard let self, self.generation == id else { return }
                                       self.clearNotice()
                                       if event.kind == .desktop, let turn = self.model.team.desktopTurn(for: event.target.threadID) {
                                           self.model.openGemini(turn)
                                       } else { self.model.locateOnBoard(event.target) }
                                   }, close: { [weak self] in
                                       guard let self, self.generation == id else { return }
                                       self.notices.removeAll { $0 == event }
                                       self.presentNext()
                                   })
        box.escape = { [weak self] in self?.clearNotice() }
        noticePanel = box
        box.display(card)
        noticeTask = Task { @MainActor [weak self] in
            var remaining = event.urgent ? 42 : 26
            while remaining > 0 {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, self.generation == id, let panel = self.noticePanel else { return }
                if !panel.frame.contains(self.pointer()) { remaining -= 1 }
            }
            guard let self, self.generation == id else { return }
            self.notices.removeAll { $0 == event }
            self.presentNext()
        }
    }

    func clearNotice() {
        generation += 1
        noticeTask?.cancel()
        noticeTask = nil
        notices = []
        noticePanel?.orderOut(nil)
        noticePanel = nil
    }
}

struct BoardNoticeView: View {
    let notice: BoardNotice
    let subject: String?
    let others: Int
    @ObservedObject var theme: WorkstationThemeStore
    let open: () -> Void
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var p: WorkstationPalette { theme.palette(for: scheme) }
    var body: some View {
        let accent = notice.urgent ? p.warning : p.returnLine
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        HStack(spacing: 7) {
            Button(action: open) {
                HStack(spacing: 11) {
                    AgentAvatar(client: notice.client, diameter: 41, active: true)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Text(notice.name).foregroundStyle(p.ink)
                            Text(notice.kind.rawValue).foregroundStyle(accent)
                            if others > 0 { Text("+\(others)").foregroundStyle(p.muted) }
                        }.font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        if let subject {
                            Text(subject).font(.system(size: 11.5)).lineLimit(1).foregroundStyle(p.muted)
                        }
                        HStack(spacing: 5) {
                            Text(notice.kind == .desktop ? "打开交接卡" : "回到会话")
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                        }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(p.replyHighlight)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            ControlGlyph("xmark", "忽略这条提醒", size: 11, action: close)
        }.padding(.leading, 16).padding(.trailing, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.workstationPalette, p)
        .background(p.sidebar, in: shape)
        .overlay(shape.strokeBorder(p.line))
    }
}
