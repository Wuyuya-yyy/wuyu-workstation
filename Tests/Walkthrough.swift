import AppKit
import SwiftUI

/// Capture actual SwiftUI surfaces using the read-only receipts, without recording
/// the desktop, running any providers, or reading the default mailbox.
private struct ReviewSurface: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var navigation: SessionNavigation
    @State private var lastPacket: Packet?
    var body: some View {
        ZStack(alignment: .leading) {
            Color(red: 0.16, green: 0.23, blue: 0.48)
            HStack(spacing: 24) {
                AgentDock(model: model, stage: model.stageManager, vertical: true)
                    .frame(width: AgentDock.thickness, height: AgentDock.length)
                BridgeView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.padding(.leading, 20).padding(.trailing, 34).padding(.vertical, 27)
            if let packet = lastPacket {
                DockFlight(edge: .left, sender: packet.from, receiver: packet.to, dockSize: CGSize(width: AgentDock.thickness, height: AgentDock.length))
                    .id(packet.id)
                    .frame(width: DockFlight.reach, height: AgentDock.length).offset(x: 73)
                    .transition(.opacity)
            }
        }
        .onChange(of: model.latestArrival?.id) { _, _ in lastPacket = model.latestArrival }
        .task(id: lastPacket?.id) {
            guard lastPacket != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1300)) } catch { return }
            withAnimation(.easeOut(duration: 0.15)) { lastPacket = nil }
        }
    }
}

extension WindowProbe {
    @MainActor
    static func walkthrough(_ archive: URL, movie: URL) throws {
        let preview = try LocalTranscript.open(archive)
        guard let adaptive = preview.threads.first(where: { $0.root.relay?.plan.mode == .adaptive }),
              let project = preview.threads.first(where: { $0.root.relay?.plan.access == .edit }),
              let parallel = preview.threads.first(where: { $0.root.relay?.plan.mode == .parallel }),
              adaptive.messages.count == 4, project.messages.count == 4 else { throw BridgeError("缺少验收记录。") }
        let model = WorkstationModel(store: BridgeStore(directory: scratch))
        model.themeStore.selectPreset(.default)
        model.themeStore.fontPercent = 110
        model.themeStore.appearance = .light
        model.present(preview)
        model.selectThread(adaptive.id)
        let nav = model.navigation
        let width = 1440, height = 900, fps = 24
        let duration = CommandLine.arguments.contains("--bench") ? 4 : 24
        let useLayer = !CommandLine.arguments.contains("--cache")
        let window = makeWindow(ReviewSurface(model: model, navigation: nav), CGFloat(width), CGFloat(height))
        settle(0.5)
        let host = window.contentView!
        host.wantsLayer = true
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { throw BridgeError("无法创建回放画布。") }
        context.interpolationQuality = .high
        let encoder = Process(), input = Pipe(), signal = DispatchSemaphore(value: 0)
        encoder.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        encoder.arguments = ["ffmpeg", "-hide_banner", "-v", "error", "-y", "-f", "rawvideo", "-pixel_format", "bgra",
                             "-video_size", "\(width)x\(height)", "-framerate", "\(fps)", "-i", "pipe:0", "-an",
                             "-c:v", "libx264", "-crf", "16", "-preset", "veryfast", "-pix_fmt", "yuv420p",
                             "-movflags", "+faststart", movie.path]
        encoder.standardInput = input
        encoder.terminationHandler = { _ in signal.signal() }
        try encoder.run()
        let children = SessionTree(preview.threads).family(of: parallel).dropFirst().sorted { $0.updatedAt < $1.updatedAt }
        guard children.count == 2 else { throw BridgeError("缺少两份并行结果。") }
        func locate(_ p: Packet, letter: Bool = false) {
            nav.locate(p.id, from: .timeline)
            if letter { model.latestArrival = p }
        }
        let events: [(Double, () -> Void)] = [
            (0.9, { locate(adaptive.messages[1], letter: true) }),
            (2.7, { locate(adaptive.messages[2], letter: true) }),
            (4.4, { locate(adaptive.messages[3]) }),
            (6.3, { model.selectThread(project.id) }),
            (7.2, { locate(project.messages[1], letter: true) }),
            (9.3, { locate(project.messages[2], letter: true) }),
            (11.3, { locate(project.messages[3]) }),
            (13.1, { nav.tab = .tasks }),
            (14.8, { nav.tab = .timeline; model.selectThread(parallel.id) }),
            (15.6, { locate(parallel.messages[1]) }),
            (17.4, { locate(children[0].latest, letter: true) }),
            (19.2, { locate(children[1].latest, letter: true) }),
            (21.0, { locate(parallel.latest) }),
        ]
        let started = ProcessInfo.processInfo.systemUptime
        var written = 0, cue = 0, nativeFrames = 0
        var captureTime = 0.0, writeTime = 0.0
        while written < duration * fps {
            let t = ProcessInfo.processInfo.systemUptime - started
            while cue < events.count && t >= events[cue].0 {
                events[cue].1()
                cue += 1
            }
            let needed = min(duration * fps, Int(t * Double(fps)) + 1)
            if needed <= written {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
                continue
            }
            try autoreleasepool {
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                let at = ProcessInfo.processInfo.systemUptime
                if useLayer, let layer = host.layer {
                    CATransaction.flush()
                    context.saveGState()
                    if host.isFlipped { context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1) }
                    layer.render(in: context)
                    context.restoreGState()
                } else {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    guard let frame = bitmap.cgImage else { throw BridgeError("捕获窗口失败。") }
                    context.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
                let encoded = ProcessInfo.processInfo.systemUptime
                captureTime += encoded - at
                let data = Data(bytesNoCopy: context.data!, count: width * height * 4, deallocator: .none)
                while written < needed { try input.fileHandleForWriting.write(contentsOf: data); written += 1 }
                writeTime += ProcessInfo.processInfo.systemUptime - encoded
                nativeFrames += 1
            }
        }
        try input.fileHandleForWriting.close()
        guard signal.wait(timeout: .now() + .seconds(30)) == .success, encoder.terminationStatus == 0 else {
            throw BridgeError("导出录像失败。")
        }
        print("PASS · native view captures", nativeFrames, "video frames", written, "capture", captureTime, "encode", writeTime)
    }
}
