import AppKit
import SwiftUI

enum AvatarStyle: String, CaseIterable, Identifiable {
    case chibi, companion, brand
    static let key = "workstation.avatar.style"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chibi: "Q 版 AI 娘"
        case .companion: "小助手"
        case .brand: "品牌标志"
        }
    }
}

struct AgentAvatar: View {
    let client: Client
    let diameter: CGFloat
    var active = false
    @AppStorage(AvatarStyle.key) private var style: AvatarStyle = .chibi
    private static let chibis: [Client: NSImage] = {
        var portraits = [Client: NSImage]()
        for client in Client.allCases {
            guard let url = Bundle.main.url(forResource: "Face-\(client.rawValue)", withExtension: "png") else { continue }
            portraits[client] = NSImage(contentsOf: url)
        }
        return portraits
    }()

    private static let portraits: [Client: NSImage] = {
        guard let url = Bundle.main.url(forResource: "Agents", withExtension: "png"),
              let sheet = NSImage(contentsOf: url),
              let atlas = sheet.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [:] }
        let w = atlas.width / 2, h = atlas.height / 2
        var images = [Client: NSImage]()
        for (index, client) in [Client.codex, .antigravity, .gemini].enumerated() {
            let quadrant = CGRect(x: index % 2 * w, y: index / 2 * h, width: w, height: h)
            guard let face = atlas.cropping(to: quadrant) else { continue }
            images[client] = NSImage(cgImage: face, size: CGSize(width: w, height: h))
        }
        if let url = Bundle.main.url(forResource: "Companions", withExtension: "png"),
           let sheet = NSImage(contentsOf: url), let duo = sheet.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let w = duo.width / 2
            for (i, client) in [Client.claude, .dsh].enumerated() {
                if let face = duo.cropping(to: CGRect(x: w * i, y: 0, width: w, height: duo.height)) {
                    images[client] = NSImage(cgImage: face, size: NSSize(width: w, height: duo.height))
                }
            }
        }
        return images
    }()

    static func light(_ client: Client) -> Color {
        let hex: UInt32 = switch client {
        case .codex: 0x10D3A4
        case .antigravity: 0x7DA7FF
        case .gemini: 0x8094FF
        case .claude: 0xF58E68
        case .dsh: 0x729AFF
        }
        return RGBColor(hex: hex).color
    }

    var body: some View {
        let fill = Self.light(client)
        ZStack {
            Circle().fill(RGBColor(hex: 0x0D0D12).color)
            if style == .chibi, let image = Self.chibis[client.group] {
                Circle().fill(fill.opacity(0.26))
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: diameter * 0.90, height: diameter * 0.90)
            } else if style == .brand {
                ClientGlyph(client: client, size: diameter * 0.64)
                    .foregroundStyle(fill)
            } else if let image = Self.portraits[client] {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: diameter * (client == .claude || client == .dsh ? 0.70 : 0.76),
                           height: diameter * 0.76)
            } else {
                ClientGlyph(client: client, size: diameter * 0.6).foregroundStyle(Self.light(client))
            }
            Circle().strokeBorder(active ? fill : .white.opacity(0.16), lineWidth: active ? 1.5 : 1)
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct StationBadge: View {
    let size: CGFloat
    @AppStorage(AvatarStyle.key) private var style: AvatarStyle = .chibi
    private static let portrait = Bundle.main.url(forResource: "Face-wuyu", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    var body: some View {
        Group {
            if style == .chibi, let image = Self.portrait {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .background(RGBColor(hex: 0x393255).color, in: Circle()).clipShape(Circle())
            } else {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().scaledToFit()
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct AgentDock: View {
    @ObservedObject var model: WorkstationModel
    @ObservedObject var stage: WindowStageManager
    let vertical: Bool
    static let thickness: CGFloat = 58
    static let length: CGFloat = 290
    static let agents: [Client] = [.codex, .antigravity, .claude, .dsh]
    @State private var hovering: Client?
    @State private var incoming: Packet?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            capsule(CapsuleGeometry(size: proxy.size, vertical: vertical))
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func capsule(_ geometry: CapsuleGeometry) -> some View {
        let end = min(70, max(22, geometry.icon * 0.79))
        return ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            Button { model.onToggleMainWindow?() } label: {
                StationBadge(size: end * 0.93)
                    .frame(width: end, height: end).contentShape(Circle())
            }.buttonStyle(.plain).onHover { model.onBoardHover?(nil, $0) }
                .accessibilityLabel("展开或隐藏无语工作站").accessibilityHint("悬停查看全员接力，拖动边缘调整长宽")
                .position(geometry.point(0))
            ForEach(Array(Self.agents.enumerated()), id: \.element) { index, client in
                clientButton(client)
                    .scaleEffect(geometry.icon / 41)
                    .frame(width: geometry.icon, height: geometry.icon)
                    .position(geometry.point(index + 1))
            }
            Button { model.onDockActions?(.home) } label: {
                Image(systemName: "ellipsis").font(.system(size: min(22, max(12, end * 0.43)), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.83))
                    .frame(width: end, height: end).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("悬浮栏菜单").help("会话、分屏与悬浮栏设置")
            .position(geometry.point(CapsuleGeometry.slots - 1))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.96), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 0.8))
        .environment(\.colorScheme, .dark)
        .onChange(of: model.latestArrival?.id) { _, _ in incoming = model.latestArrival }
        .task(id: incoming?.id) {
            guard incoming != nil else { return }
            do { try await Task.sleep(for: .milliseconds(2300)) } catch { return }
            incoming = nil
        }
    }

    private func clientButton(_ client: Client) -> some View {
        let phase = model.board.badge(for: client)
        let running = stage.runningClients.contains { $0.group == client }
        let picked = stage.activeLayout?.involvedClients.contains { $0.group == client } == true
        let hot = hovering == client || incoming?.to.group == client
        let name = "\(client.dockLabel) · \(running ? "客户端已打开" : "客户端未打开") · \(phase?.label ?? "暂无待办")"
        return Button { model.focusTab(client.dockClient) } label: {
            ZStack {
                AgentAvatar(client: client, diameter: 39, active: hot || picked)
                if phase?.needsAttention != true && (incoming?.to.group == client || incoming?.from.group == client) {
                    Image(systemName: incoming?.from.group == client ? "paperplane.fill" : "envelope.fill")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 15, height: 15).background(.black, in: Circle()).offset(x: 14, y: -13)
                } else {
                    AgentStatusMark(phase: phase, running: running).offset(x: 14, y: -13)
                }
            }
            .frame(width: 41, height: 41).contentShape(Circle())
            .scaleEffect(hot && !reduceMotion ? 1.085 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72), value: hot)
        }
        .buttonStyle(.plain).onHover { inside in
            if inside { hovering = client } else if hovering == client { hovering = nil }
            model.onBoardHover?(client, inside)
        }
        .accessibilityLabel(name).accessibilityHint("悬停查看接力，点击打开客户端，右键查看待办和分屏")
    }
}

struct AgentStatusMark: View {
    let phase: BoardPhase?
    let running: Bool
    private var accent: Color {
        switch phase {
        case .failed: RGBColor(hex: 0xFF798A).color
        case .needsUser, .limit, .paused: RGBColor(hex: 0xFFBB61).color
        case .working: RGBColor(hex: 0x53E5B0).color
        default: RGBColor(hex: 0xA3BBFB).color
        }
    }
    var body: some View {
        if let phase {
            Image(systemName: phase.icon).font(.system(size: 9, weight: .bold))
                .foregroundStyle(accent).frame(width: 15, height: 15).background(.black, in: Circle())
                .overlay(Circle().strokeBorder(accent.opacity(0.48), lineWidth: 0.75))
                .accessibilityHidden(true)
        } else if running {
            Circle().fill(Color.white.opacity(0.82)).frame(width: 6, height: 6)
                .overlay(Circle().stroke(.black, lineWidth: 1)).accessibilityHidden(true)
        }
    }
}

/// Non-interactive, short-lived window beside the capsule. Only identifiers and
/// the two clients are needed to present the animation, never message bodies.
struct DockFlight: View {
    let edge: StageBarEdge
    let sender: Client?
    let receiver: Client
    let dockSize: CGSize
    static let reach: CGFloat = 107

    static func panelFrame(dock: CGRect, edge: StageBarEdge) -> CGRect {
        let reach = Self.reach
        return switch edge {
        case .left: CGRect(x: dock.maxX - 7, y: dock.minY, width: reach, height: dock.height)
        case .right: CGRect(x: dock.minX - reach + 7, y: dock.minY, width: reach, height: dock.height)
        case .top: CGRect(x: dock.minX, y: dock.minY - reach + 7, width: dock.width, height: reach)
        case .bottom: CGRect(x: dock.minX, y: dock.maxY - 7, width: dock.width, height: reach)
        }
    }

    private func location(_ client: Client) -> CGFloat {
        let index = AgentDock.agents.firstIndex(of: client.group) ?? 0
        let point = CapsuleGeometry(size: dockSize, vertical: edge.isVertical).point(index + 1)
        return edge.isVertical ? point.y : point.x
    }

    private func point(_ along: CGFloat, _ away: CGFloat) -> CGPoint {
        switch edge {
        case .left: CGPoint(x: away, y: along)
        case .right: CGPoint(x: Self.reach - away, y: along)
        case .top: CGPoint(x: along, y: away)
        case .bottom: CGPoint(x: along, y: Self.reach - away)
        }
    }

    private var path: Path {
        let b = location(receiver)
        let a = sender?.group == receiver.group ? b - 25 : (sender.map(location) ?? b - 34)
        let height = min(Self.reach - 4, 50 + abs(b - a) * 0.43)
        return Path { path in
            path.move(to: point(a, sender == nil ? 91 : 11))
            path.addCurve(to: point(b, 11), control1: point(a, height), control2: point(b, height))
        }
    }

    @State private var arrived = false
    var body: some View {
        ZStack {
            path.stroke(.white.opacity(0.82), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [2, 4]))
                .shadow(color: .black.opacity(0.45), radius: 1.5)
                .opacity(arrived ? 0 : 1)
            FlyingLetter(path: path, color: AgentAvatar.light(receiver))
            Image(systemName: "envelope.fill").font(.system(size: 17, weight: .medium))
                .symbolRenderingMode(.palette).foregroundStyle(.white, .black)
                .shadow(color: .black.opacity(0.55), radius: 1.5)
                .scaleEffect(arrived ? 1 : 0.55).opacity(arrived ? 1 : 0)
                .position(point(location(receiver), 19))
        }
        .onAppear {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.7).delay(0.69)) { arrived = true }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
