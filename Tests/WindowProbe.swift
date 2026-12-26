import AppKit
import SwiftUI

private struct ProbeTransport: AgentTransport {
    func perform(_ work: AgentWork, progress: @escaping @Sendable (AgentProgress) -> Void) async throws -> AgentAnswer {
        progress(.accepted)
        try await Task.sleep(for: .milliseconds(850))
        if work.client == .codex {
            return AgentAnswer(text: "已核对输入格式。\nWUYU {\"action\":\"handoff\",\"to\":\"antigravity\",\"task\":\"请检查负数边界\"}", runtime: "隔离测试")
        }
        throw BridgeError("本轮模拟连接中断。")
    }
}

/// Local rendering probe. Captures only the views of this isolated test app.
@main
@MainActor
struct WindowProbe {
    static let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Wuyu-Probe-\(UUID())", isDirectory: true)
    static let probeID = "local.nightye.wuyu-tests.windowprobe"

    static func main() throws {
        precondition(Bundle.main.bundleIdentifier == probeID)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        UserDefaults.standard.removePersistentDomain(forName: probeID)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: probeID)
            try? FileManager.default.removeItem(at: scratch)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--movie"), CommandLine.arguments.indices.contains(index + 2) {
            try walkthrough(URL(fileURLWithPath: CommandLine.arguments[index + 1]), movie: URL(fileURLWithPath: CommandLine.arguments[index + 2]))
            return
        }
        if CommandLine.arguments.contains("--quiet-only") { try quietProbe(); return }
        if CommandLine.arguments.contains("--desktop-only") { try desktopProbe(); return }
        let store = BridgeStore(directory: scratch)
        try store.prepareDirectory()
        for packet in SessionExample.packets {
            let target = scratch.appendingPathComponent(packet.id.uuidString + ".json")
            try BridgeStore.encoder().encode(packet).write(to: target)
        }
        let model = WorkstationModel(store: store, transport: ProbeTransport())
        model.refresh(initial: true)
        model.selectThread(SessionExample.rootID)
        model.themeStore.selectPreset(.default)
        model.themeStore.fontPercent = 100
        model.themeStore.appearance = .light
        let nav = model.navigation
        if CommandLine.arguments.contains("--board-only") { try boardProbe(model); return }
        try dockProbe(model)
        if CommandLine.arguments.contains("--dock-only") { return }
        let view = BridgeView(model: model)
        let window = makeWindow(view, 1280, 828)
        let style = CommandLine.arguments.contains("--brand") ? AvatarStyle.brand : AvatarStyle.chibi
        UserDefaults.standard.set(style.rawValue, forKey: AvatarStyle.key)
        try render(window, "workspace")
        nav.locate(SessionExample.packets[3].id, from: .timeline)
        try render(window, "jump")
        nav.locate(SessionExample.packets[2].id, from: .original)
        try render(window, "original")
        nav.clearJump()
        nav.locate(SessionExample.packets[10].id, from: .conversation)
        try render(window, "branches")
        nav.clearJump()
        if CommandLine.arguments.contains("--quick") { return }
        let panel = makeWindow(DetachedTimeline(model: model, navigation: nav, theme: model.themeStore), 630, 810)
        try render(panel, "detached")
        let rail = makeWindow(AgentDock(model: model, stage: model.stageManager, vertical: true), 58, AgentDock.length)
        try render(rail, "dock")
        let flightView = makeWindow(
            HStack(spacing: 0) {
                AgentDock(model: model, stage: model.stageManager, vertical: true).frame(width: 58)
                DockFlight(edge: .left, sender: .claude, receiver: .antigravity, dockSize: CGSize(width: 58, height: AgentDock.length))
            }.padding(12).background(RGBColor(hex: 0x354999).color), 189, AgentDock.length + 24)
        try render(flightView, "flight")
        let top = makeWindow(AgentDock(model: model, stage: model.stageManager, vertical: false), AgentDock.length, 58)
        try render(top, "top")
        let big = makeWindow(AgentDock(model: model, stage: model.stageManager, vertical: true), 86, AgentDock.length * 86 / AgentDock.thickness)
        try render(big, "big-dock")
        let narrow = makeWindow(AgentDock(model: model, stage: model.stageManager, vertical: true), 56, AgentDock.length * 56 / AgentDock.thickness)
        try render(narrow, "narrow-dock")
        model.compactDock = false
        model.stageBarEdge = .right
        let tools = makeWindow(StageBarView(model: model, stage: model.stageManager, themeStore: model.themeStore), 56, 400)
        try render(tools, "rail-short")
        tools.setContentSize(NSSize(width: 56, height: 794))
        try render(tools, "rail-slim")
        tools.setContentSize(NSSize(width: 132, height: 670))
        try render(tools, "rail-wide")
        model.stageBarEdge = .top
        tools.setContentSize(NSSize(width: 720, height: 40))
        try render(tools, "bar-short")
        tools.setContentSize(NSSize(width: 1310, height: 55))
        try render(tools, "bar-wide")
        model.compactDock = true
        UserDefaults.standard.set("gemini-4-neon-xhigh", forKey: "workstation.model.antigravity")
        for tab in [InspectorTab.tasks, .changes, .files] {
            nav.tab = tab
            try render(window, tab.rawValue)
        }
        let setup = makeWindow(RelaySetup(existing: nil, fetchCatalog: false, onStart: { _ in })
            .environment(\.workstationPalette, model.themeStore.palette(for: .light)), 650,
            min(760, max(455, (NSScreen.main?.visibleFrame.height ?? 850) - 92)))
        try render(setup, "relay-setup")
        let exchange = makeWindow(ComposeView(draft: .exchange(model.selectedThread!), onSave: { _ in })
            .environment(\.workstationPalette, model.themeStore.palette(for: .light))
            .environment(\.workstationTextScale, 1.35), 680, 540)
        try render(exchange, "exchange")
        let branch = makeWindow(ComposeView(draft: .workflow(.custom, parent: model.selectedThread!.latest), onSave: { _ in })
            .environment(\.workstationPalette, model.themeStore.palette(for: .light))
            .environment(\.workstationTextScale, 1.35), 680, min(650, max(440, (NSScreen.main?.visibleFrame.height ?? 800) - 108)))
        try render(branch, "new-branch")
        nav.tab = .timeline
        model.selectThread(SessionExample.packets[7].id)
        try render(window, "child")
        model.selectThread(SessionExample.rootID)
        if let option = CommandLine.arguments.firstIndex(of: "--verified-mailbox"), CommandLine.arguments.indices.contains(option + 1) {
            let relayStore = BridgeStore(directory: URL(fileURLWithPath: CommandLine.arguments[option + 1]))
            let relayRecords = try relayStore.threads(includeArchived: true)
            precondition(!relayRecords.isEmpty && relayRecords.allSatisfy { $0.root.relay != nil })
            model.threads = relayRecords
            model.selectThread(relayRecords[0].id)
            try render(window, "verified")
            nav.tab = .tasks
            try render(window, "verified-tasks")
            nav.tab = .timeline
            model.refresh()
            model.selectThread(SessionExample.rootID)
        }
        if let option = CommandLine.arguments.firstIndex(of: "--replay"), CommandLine.arguments.indices.contains(option + 1) {
            let url = URL(fileURLWithPath: CommandLine.arguments[option + 1])
            let preview = try LocalTranscript.open(url)
            let ids = try store.list().map(\.id)
            let former = model.selectedThreadID
            model.present(preview)
            precondition(model.isReplay && model.selectedThread?.messages.count == 4)
            try render(window, "project-handoff")
            nav.locate(model.selectedThread!.messages[2].id, from: .timeline)
            try render(window, "project-review")
            let parallel = model.workspaceThreads.first { $0.root.relay?.plan.mode == .parallel }!
            model.selectThread(parallel.id)
            precondition(model.timeline?.branchCount == 2)
            try render(window, "parallel")
            nav.locate(model.timeline!.events[4].id, from: .timeline)
            try render(window, "parallel-jump")
            let adaptive = model.workspaceThreads.first { $0.root.relay?.plan.mode == .adaptive }!
            model.selectThread(adaptive.id)
            try render(window, "adaptive")
            model.toggleExample()
            let after = try store.list().map(\.id)
            precondition(!model.isReadOnly && after == ids && model.selectedThreadID == former)
        }
        let draft = RelayDraft(title: "检查输入格式", body: "独立检查输入校验逻辑，找出边界情况。", workspace: nil,
                               plan: RelayPlan(participants: [.codex, .antigravity]))
        try model.startRelay(draft, existing: nil)
        let taskID = model.selectedThreadID!
        try render(window, "running")
        settle(1.65)
        precondition(model.selectedThread?.root.relay?.phase == .failed && model.selectedThread?.messages.count == 2)
        model.feedback = nil
        try render(window, "failed")
        try model.addQuestion("补充输入", in: model.selectedThread!, to: .codex)
        precondition(model.selectedThread?.id == taskID && model.selectedThread?.root.relay == nil)
        model.feedback = nil
        model.deleteThread(model.selectedThread!)
        model.feedback = nil
        model.selectThread(SessionExample.rootID)
        model.themeStore.appearance = .dark
        try render(window, "dark")
        model.themeStore.selectPreset(.everforest)
        model.themeStore.appearance = .light
        model.themeStore.contrast = .high
        model.themeStore.fontPercent = 135
        let longOne = try store.send(from: .codex, to: .antigravity, subject: "从零整理操作系统的进程与内存章节，核对关键公式和例题", body: String(repeating: "这是一个较长的项目记录，验证窗口缩放和两栏、三栏切换。", count: 60),
                                     workspacePath: "/案例/计算机科学与技术/操作系统-重要课程资料整理与复习")
        let longTwo = try store.send(from: .dsh, to: .codex, subject: "Project-Wuyu-Video-Prediction-Cross-Device-Verification-2026", body: "只读检查", workspacePath: "/案例/计算机科学与技术/操作系统-重要课程资料整理与复习")
        model.refresh()
        model.selectThread(longOne.id)
        window.setContentSize(NSSize(width: 1266, height: 754))
        try render(window, "sidebar-135")
        model.selectThread(longTwo.id)
        window.setContentSize(NSSize(width: 1000, height: 610))
        try render(window, "sidebar-1000")
        window.setContentSize(NSSize(width: 920, height: 620))
        try render(window, "sidebar-compact")
        nav.showSidebar = true
        try render(window, "sidebar-drawer")
        try store.deleteThread(longOne.id)
        try store.deleteThread(longTwo.id)
        model.refresh()
        model.selectThread(SessionExample.rootID)
        nav.showSidebar = true
        window.setContentSize(NSSize(width: 1250, height: 730))
        settle(0.20)
        let setupCurrent = makeWindow(RelaySetup(existing: model.selectedThread, draft: "请增加空白输入的检查。", fetchCatalog: false, onStart: { _ in })
            .environment(\.workstationPalette, model.themeStore.palette(for: .light)), 650,
            min(760, max(455, (NSScreen.main?.visibleFrame.height ?? 850) - 92)))
        try render(setupCurrent, "relay-existing")
        nav.showInspector = false
        nav.panelVisible = true
        window.setContentSize(NSSize(width: 600, height: 730))
        try render(window, "split-window")
        nav.panelVisible = false
        nav.showInspector = true
        window.setContentSize(NSSize(width: 1250, height: 730))
        try render(window, "current")
        window.setContentSize(NSSize(width: 820, height: 500))
        try render(window, "small")
        nav.showSidebar = false
        try render(window, "small-main")
        model.toggleExample()
        window.setContentSize(NSSize(width: 1280, height: 800))
        nav.showSidebar = true
        try render(window, "example")
        model.themeStore.appearance = .dark
        model.themeStore.fontPercent = 85
        try render(window, "small-font")
        model.toggleExample()
        model.threads = []
        model.selectedThreadID = nil
        try render(window, "empty")
        model.themeStore.selectPreset(.everforest)
        model.themeStore.fontPercent = 135
        model.themeStore.appearance = .light
        try render(window, "launch")
        window.setContentSize(NSSize(width: 820, height: 500))
        try render(window, "launch-small")
        print("Window probe completed")
    }

    static func makeWindow<V: View>(_ root: V, _ width: CGFloat, _ height: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: root)
        host.safeAreaRegions = []
        host.sizingOptions = []
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = host
        window.setContentSize(NSSize(width: width, height: height))
        window.orderBack(nil)
        return window
    }

    static func settle(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.012)) } while Date() < end
    }

    static func render(_ window: NSWindow, _ name: String) throws {
        settle(0.45)
        guard let view = window.contentView else { fatalError("Expected content view") }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let area = view.bounds
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: area) else { fatalError("Cannot create bitmap") }
        view.cacheDisplay(in: area, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name + ".png"))
        print("\(name) \(Int(area.width))x\(Int(area.height)) @\(window.backingScaleFactor)x")
    }
}

extension WindowProbe {
    static func dockProbe(_ model: WorkstationModel) throws {
        let theme = model.themeStore
        theme.appearance = .dark
        theme.selectPreset(.everforest)
        theme.contrast = .high
        theme.fontPercent = 135
        model.stageBarEdge = .right
        model.compactDock = true
        model.autoHideDock = true
        UserDefaults.standard.set("xhigh", forKey: "workstation.codexReasoningEffort")
        let colors = theme.palette(for: .dark)
        let pages: [(DockPage, String)] = [(.home,"menu"),(.split,"split"),(.edges,"edges"),(.avatars,"avatars"),
                                           (.themes,"themes"),(.agent(.antigravity),"google"),(.agent(.dsh),"dsh")]
        let canvas = CGRect(x: 0, y: 0, width: 1920, height: 1044)
        for (page, name) in pages {
            let entries = DockCommand.commands(for: page, model: model)
            let height = DockPaletteLayout.height(entries, visible: canvas)
            let layout = DockActionsView(page: page, rows: entries, go: { _ in }, close: {})
                .environment(\.workstationPalette, colors)
                .frame(width: DockPaletteLayout.width, height: height)
            let snapshot = makeWindow(HStack(spacing: 10) {
                layout
                AgentDock(model: model, stage: model.stageManager, vertical: true).frame(width: 86, height: 430)
            }.padding(14).background(Color(red: 0.094, green: 0.101, blue: 0.137)), 408, max(430, height) + 28)
            try render(snapshot, "actions-" + name)
            snapshot.orderOut(nil)
            for edge in StageBarEdge.allCases {
                for extent in [CGFloat(46), 86, 134] {
                    let bar = CGRect(x: edge == .right ? 1920 - extent - 6 : 6,
                                     y: edge == .top ? 1044 - extent - 6 : 6,
                                     width: edge.isVertical ? extent : 430,
                                     height: edge.isVertical ? 430 : extent)
                    let rect = DockPaletteLayout.frame(edge: edge, bar: bar, height: height, visible: canvas)
                    precondition(rect.width == 284 && canvas.contains(rect) && !bar.intersects(rect), "Menu clipped or overlaps dock")
                }
            }
            for entry in entries {
                let width = (entry.title as NSString).size(withAttributes: [.font:NSFont.systemFont(ofSize: 13)]).width
                precondition(width < 214 || entry.title.count > 27, "Collapsed menu label \(entry.title)")
            }
        }
        print("PASS · independent action panel placement, seven layouts on four sides and readable labels")
        let settings = SettingsView(themeStore: theme, stageManager: model.stageManager,
                                    stageBarEdge: .constant(.right), compactDock: .constant(true),
                                    autoHideDock: .constant(true), onDockGeometryChanged: nil)
        let prefs = makeWindow(settings.mcpAndUpdateSection
            .padding(11).foregroundStyle(colors.ink).background(colors.canvas).environment(\.workstationPalette, colors)
            .environment(\.workstationTextScale, 1.0), 588, 245)
        try render(prefs, "mcp-xhigh")
        let dockSettings = makeWindow(settings.appearanceSection
            .padding(12).foregroundStyle(colors.ink).background(colors.canvas)
            .environment(\.workstationPalette, colors), 600, 650)
        try render(dockSettings, "capsule-settings")
        let capsule = makeWindow(AgentDock(model: model, stage: model.stageManager, vertical: true), 86, 430)
        try render(capsule, "capsule-default")
        capsule.setContentSize(NSSize(width: 62, height: 430))
        try render(capsule, "capsule-narrow")
        capsule.setContentSize(NSSize(width: 86, height: 310))
        try render(capsule, "capsule-short")
        capsule.setContentSize(NSSize(width: 112, height: 577))
        try render(capsule, "capsule-large")
        let horizontal = makeWindow(AgentDock(model: model, stage: model.stageManager, vertical: false), 535, 61)
        try render(horizontal, "capsule-horizontal")
        horizontal.setContentSize(NSSize(width: 204, height: 42))
        try render(horizontal, "capsule-mini")
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 86, height: 430))
        let grip = StageBarEdgeResizeOverlay(frame: host.bounds)
        grip.edgeProvider = { .right }
        grip.usesCapsule = { true }
        host.addSubview(grip)
        for point in [NSPoint(x: 3, y: 215), NSPoint(x: 83, y: 215), NSPoint(x: 43, y: 427), NSPoint(x: 43, y: 1), NSPoint(x: 14, y: 416), NSPoint(x: 70, y: 414)] {
            precondition(host.hitTest(point) === grip, "Missing edge or corner \(point)")
        }
        for i in 0..<CapsuleGeometry.slots {
            precondition(host.hitTest(CapsuleGeometry(size: host.frame.size, vertical: true).point(i)) !== grip)
        }
        if let screen = NSScreen.main {
            for edge in StageBarEdge.allCases {
                let canvas = model.stageManager.stageCanvasFrame(edge: edge, on: screen, reserveBar: true)
                precondition(canvas == screen.visibleFrame, "auto-hide must not reserve screen space")
            }
        }
        print("PASS · AppKit hit testing, icon passthrough and four full-screen work areas")
        for window in [prefs, dockSettings, capsule, horizontal] { window.orderOut(nil) }
        theme.appearance = .light
        theme.selectPreset(.default)
        theme.contrast = .standard
        theme.fontPercent = 100
    }
}
