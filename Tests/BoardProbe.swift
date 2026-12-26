import AppKit
import SwiftUI

extension WindowProbe {
    static func boardProbe(_ model: WorkstationModel) throws {
        let ui = BoardPresentation()
        let window = makeWindow(RelayBoardView(model: model, state: ui, close: {}), 392, 538)
        ui.resize = { [weak window] height in window?.setContentSize(NSSize(width: 392, height: height)) }
        try render(window, "board-all")
        ui.client = .antigravity
        try render(window, "board-filter")
        ui.client = nil
        let original = model.threads
        model.threads = []
        try render(window, "board-empty")
        ui.demonstrate()
        settle(0.15)
        for step in 0...3 {
            ui.step = step
            model.themeStore.appearance = step < 2 ? .dark : .light
            try render(window, "board-step-\(step)")
        }
        model.themeStore.appearance = .dark
        let strip = makeWindow(HStack(spacing: 10) {
            RelayBoardView(model: model, state: ui, close: {}).frame(width: 392, height: 448)
            AgentDock(model: model, stage: model.stageManager, vertical: true).frame(width: 76, height: 406)
        }.padding(20).background(Color(red: 0.085, green: 0.094, blue: 0.137)), 518, 488)
        for step in 0...3 {
            ui.step = step
            try render(strip, "tour-\(step)")
        }
        strip.orderOut(nil)
        let sample = ui.tour!.stages[1]
        ui.tour = nil
        model.threads = sample.threads + original
        model.themeStore.appearance = .dark
        let combined = makeWindow(HStack(spacing: 10) {
            RelayBoardView(model: model, state: ui, close: {}).frame(width: 392, height: 538)
            AgentDock(model: model, stage: model.stageManager, vertical: true).frame(width: 76, height: 410)
        }.padding(20).background(Color(red: 0.085, green: 0.094, blue: 0.137)), 518, 578)
        try render(combined, "board-dock")
        model.threads = sample.threads
        settle(0.15)
        try render(window, "board-live")
        ui.resize = nil
        ui.trackedID = sample.initialID
        ui.compact = true
        window.setContentSize(NSSize(width: 304, height: 65))
        try render(window, "board-mini")
        ui.compact = false
        model.threads = RelayTour().stages[3].threads
        ui.resize = nil
        window.setContentSize(NSSize(width: 338, height: 445))
        try render(window, "board-narrow")
        model.themeStore.appearance = .light
        let review = model.board.items.first!
        let compared = makeWindow(ReviewComparisonView(model: model, target: BoardTarget(review.fork!))
            .environment(\.workstationPalette, model.themeStore.palette(for: .light)), 844, 433)
        try render(compared, "board-compare-light")
        compared.orderOut(nil)
        model.threads = original
        let p = model.themeStore.palette(for: .light)
        let excerpts = [SessionExample.packets[1], SessionExample.packets[10]].map { RelayExcerpt($0) }
        let selection = makeWindow(RelaySetup(existing: nil, draft: "请核对这两份结论，给我一份跨页批注的验收清单。",
                                             excerpts: excerpts, fetchCatalog: false, onStart: { _ in })
            .environment(\.workstationPalette, p), 650, min(760, max(455, (NSScreen.main?.visibleFrame.height ?? 850) - 92)))
        try render(selection, "board-excerpts")
        let settings = makeWindow(BoardSettings().padding(12).foregroundStyle(p.ink)
            .background(p.canvas).environment(\.workstationPalette, p).tint(p.accent), 600, 360)
        try render(settings, "board-preferences")
        let event = BoardNotice(target: BoardTarget(original[0].latest), kind: .needsUser,
                                client: .antigravity, name: "Gemini ①")
        let notice = makeWindow(BoardNoticeView(notice: event, subject: nil, others: 1, theme: model.themeStore, open: {}, close: {}), 332, 83)
        try render(notice, "board-notice")
        for w in [window, combined, selection, settings, notice] { w.orderOut(nil) }
        print("PASS · native board tour, live views and excerpt review")
        try exerciseBoard()
        if let i = CommandLine.arguments.firstIndex(of: "--replay"), CommandLine.arguments.indices.contains(i+1) {
            let preview = try LocalTranscript.open(URL(fileURLWithPath: CommandLine.arguments[i+1]))
            let parent = preview.threads.first { $0.root.relay?.plan.mode == .parallel }!
            let fork = parent.messages.first { $0.relayRecord?.branches != nil }!
            let dest = BoardTarget(fork, in: parent.id)
            let before = try model.store.list().map(\.id)
            model.present(preview)
            guard let old = ReviewPair(dest, tree: model.tree) else { fatalError("Missing old review") }
            precondition(old.lanes.count == 2 && old.lanes.allSatisfy { $0.phase == .done })
            precondition(old.lanes.map { $0.thread!.latest.body }.joined().contains("1547"))
            precondition(model.displayedBoard.items.allSatisfy { $0.id != parent.id }, "private replay is not surfaced as live work")
            let actual = makeWindow(ReviewComparisonView(model: model, target: dest)
                .environment(\.workstationPalette, p), 844, 420)
            try render(actual, "board-legacy")
            actual.orderOut(nil)
            model.toggleExample()
            let after = try model.store.list().map(\.id)
            precondition(before == after)
            print("PASS · read-only 3.1 fork and join replay, no mailbox writes")
        }
    }
}
