import SwiftUI

/// The rail and the labels share actual SwiftUI row bounds. Enlarged type, wrapping,
/// dates and the "original message" link cannot drift away from their connectors.
struct TimelineAnchors: PreferenceKey {
    static let defaultValue: [UUID: Anchor<CGRect>] = [:]
    static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct TimelineRail: View {
    typealias Edge = SessionTimeline.Link
    let timeline: SessionTimeline
    let frames: [UUID: CGRect]
    let width: CGFloat
    let highlighted: UUID?
    let flight: UUID?
    let locate: (UUID) -> Void
    @Environment(\.workstationPalette) private var palette
    @Environment(\.workstationTextScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var dot: CGFloat { min(26, 21 * max(0.93, scale)) }
    private var base: CGFloat { min(width * 0.255, max(23, width * 0.22)) }
    private var trunk: Color { palette.trunk }
    private var stride: CGFloat { (width - base - 16) / CGFloat(capacity) }
    private var capacity: Int {
        let spaces = max(2, min(4, Int((width - base - 14) / max(36, dot + 12))))
        let used = max(2, timeline.links.map(\.lane).max() ?? 1)
        return min(used, spaces)
    }
    private func laneX(_ lane: Int) -> CGFloat { base + stride * CGFloat(min(lane, capacity)) }
    private func anchor(_ id: UUID) -> CGFloat? { frames[id].map { $0.minY + 10 + scale * 8.2 } }
    private func accent(_ edge: Edge) -> Color {
        switch edge.style {
        case .failed: palette.danger
        case .branch: palette.quiet.opacity(0.79)
        case .pending: palette.returnLine.opacity(0.78)
        default: palette.returnLine
        }
    }

    var body: some View {
        let points = timeline.events.compactMap { anchor($0.id) }
        let starts = Set(timeline.links.map(\.start))
        let returns = Set(timeline.links.filter { $0.style == .roundTrip }.compactMap(\.end))
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if let first = points.first, let last = points.last {
                backbone(from: first, to: last)
                ForEach(timeline.links.filter { $0.style == .branch }) { edge in
                    if let start = anchor(edge.start) { branch(edge, start: start) }
                }
                ForEach(timeline.links.filter { $0.style != .branch }) { edge in
                    if let start = anchor(edge.start), let row = frames[edge.start] {
                        contact(edge, start: start, row: row)
                    }
                }
                ForEach(timeline.events) { event in
                    if !event.isChild, let y = anchor(event.id) {
                        if returns.contains(event.id) {
                            Circle().fill(palette.returnLine).frame(width: 8.5, height: 8.5)
                                .position(x: base, y: y).allowsHitTesting(false)
                        } else if !starts.contains(event.id) {
                            marker(event, x: base, y: y)
                        }
                    }
                }
            }
        }
        .frame(width: width)
    }

    @ViewBuilder private func backbone(from top: CGFloat, to bottom: CGFloat) -> some View {
        Path { path in
            path.move(to: CGPoint(x: base, y: top))
            path.addLine(to: CGPoint(x: base, y: bottom))
        }
        .stroke(trunk, style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
        .allowsHitTesting(false)
        if timeline.root.isActive {
            Path { path in
                path.move(to: CGPoint(x: base, y: bottom))
                let bottomEdge = frames.values.map(\.maxY).max() ?? bottom + 40
                path.addLine(to: CGPoint(x: base, y: bottomEdge + 15))
            }
            .stroke(trunk.opacity(0.72), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [1.4, 4.5]))
            .allowsHitTesting(false)
        }
    }

    private func marker(_ event: SessionTimeline.Event, x: CGFloat, y: CGFloat) -> some View {
        let active = highlighted == event.id || event.inProgress
        return Button { locate(event.id) } label: {
            ZStack {
                Circle().fill(event.isUser ? palette.replyHighlight : palette.conversation)
                if event.isUser {
                    Image(systemName: "person.fill").font(.system(size: dot * 0.51, weight: .medium)).foregroundStyle(.white)
                } else {
                    ClientGlyph(client: event.packet.from, size: dot * 0.75)
                        .foregroundStyle(palette.signal(event.packet.from))
                }
                Circle().strokeBorder(event.failedDelivery ? palette.danger : active ? palette.returnLine : palette.line,
                                      lineWidth: active ? 1.45 : 0.85)
            }
            .frame(width: dot, height: dot)
            .contentShape(Circle())
        }
        .buttonStyle(.plain).position(x: x, y: y)
        .help(event.name + " · " + event.summary)
        .accessibilityLabel("定位到 \(event.name)")
    }

    @ViewBuilder
    private func branch(_ edge: Edge, start: CGFloat) -> some View {
        let members = edge.memberIDs.compactMap { id -> (SessionTimeline.Event, CGFloat)? in
            guard let event = timeline.event(id), let y = anchor(id) else { return nil }
            return (event, y)
        }
        let end = members.last?.1 ?? start
        let rail = laneX(edge.lane)
        let grouped = edge.lane >= capacity && timeline.links.contains(where: { $0.lane > capacity && $0.style == .branch })
        let isFirstGrouped = grouped && timeline.links.first(where: { $0.lane >= capacity && $0.style == .branch })?.id == edge.id
        let siblings = timeline.links.filter { $0.lane >= capacity && $0.style == .branch }
        let joint = edge.fork.flatMap { id -> CGFloat? in
            guard let y = anchor(id), let box = frames[id] else { return nil }
            return min(start - 19, y + max(12, (box.maxY - y) * 0.40))
        } ?? start - 30
        let parentLane = edge.fork.flatMap { id in timeline.links.first(where: { $0.style == .branch && $0.memberIDs.contains(id) })?.lane }
        let source = parentLane.map(laneX) ?? base
        let bendY = max(start - 46, joint)
        let ink = accent(edge)
        if !grouped || isFirstGrouped {
            let last = isFirstGrouped ? siblings.flatMap(\.memberIDs).compactMap(anchor).max() ?? end : end
            Path { path in
                path.move(to: CGPoint(x: source, y: bendY))
                path.addCurve(to: CGPoint(x: rail, y: start),
                              control1: CGPoint(x: source, y: bendY + 15),
                              control2: CGPoint(x: rail, y: start - 22))
                path.addLine(to: CGPoint(x: rail, y: max(start + 7, last)))
            }
            .stroke(ink, style: StrokeStyle(lineWidth: 1.1, lineCap: .round, dash: grouped ? [3, 3] : []))
            .allowsHitTesting(false)
        }
        if isFirstGrouped {
            Text("+\(siblings.count)")
                .font(.system(size: 10, weight: .medium)).foregroundStyle(palette.muted)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(palette.conversation, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.line))
                .position(x: rail, y: start + 17)
                .help("\(siblings.count) 个并行子会话")
        }
        ForEach(members, id: \.0.id) { event, y in
            if grouped && highlighted != event.id {
                Circle().fill(palette.inspector).stroke(event.failedDelivery ? palette.danger : ink, lineWidth: 1.2)
                    .frame(width: 6, height: 6).position(x: rail, y: y)
                    .allowsHitTesting(false)
            } else { marker(event, x: rail, y: y) }
        }
    }

    @ViewBuilder private func contact(_ edge: Edge, start: CGFloat, row: CGRect) -> some View {
        let x = laneX(edge.lane)
        let endpoint = edge.end.flatMap(anchor)
        let complete = endpoint != nil
        let bottom = endpoint ?? (row.maxY - 9)
        let h = max(31, bottom - start)
        let incoming = edge.style == .inbound
        let failed = edge.style == .failed
        let offset = min(62, max(28, (h - 23) * 0.49))
        let pivot = complete ? start + offset : incoming ? start + 2 : row.maxY - dot / 2 - 9
        let from = CGPoint(x: base, y: start)
        let to = CGPoint(x: base, y: bottom)
        let targetY = failed ? pivot - dot * 0.90 : incoming ? start : pivot
        let line = Path { path in
            if incoming {
                path.move(to: CGPoint(x: x, y: start))
            } else {
                path.move(to: from)
                let elbow = targetY - (failed ? 0 : min(13, (targetY - start) * 0.34))
                let d = max(4, elbow - start) * 0.5
                path.addCurve(to: CGPoint(x: x, y: elbow),
                              control1: CGPoint(x: base, y: start + d),
                              control2: CGPoint(x: x, y: elbow - d))
                path.addLine(to: CGPoint(x: x, y: targetY))
            }
            if complete || incoming {
                let length = max(15, min(bottom - pivot - dot / 2 - (incoming ? 8 : 30), 43))
                path.addLine(to: CGPoint(x: x, y: bottom - length))
                path.addCurve(to: to, control1: CGPoint(x: x, y: bottom - length * 0.47),
                              control2: CGPoint(x: base, y: bottom - length * 0.55))
            }
        }
        let color = accent(edge)
        let emphasized = highlighted == edge.start || (edge.end != nil && highlighted == edge.end)
        let animated = flight == edge.start || (edge.end != nil && flight == edge.end)
        line.stroke(color, style: StrokeStyle(lineWidth: emphasized ? 2.15 : 1.45, lineCap: .round, lineJoin: .round,
                                              dash: edge.style == .pending || (edge.style == .roundTrip && !complete) ? [3.5, 3] : []))
            .allowsHitTesting(false)
        if incoming {
            Circle().fill(color).frame(width: 8, height: 8).position(to).allowsHitTesting(false)
        } else {
            Circle().fill(palette.inspector).stroke(color, lineWidth: 1.5).frame(width: 8.5, height: 8.5)
                .position(from).allowsHitTesting(false)
        }
        if failed {
            Image(systemName: "xmark.circle.fill").font(.system(size: 15, weight: .bold))
                .symbolRenderingMode(.palette).foregroundStyle(.white, palette.danger)
                .background(palette.inspector, in: Circle()).position(x: x, y: targetY)
                .accessibilityLabel("未送达")
        } else if !incoming {
            arrow(x: x, y: pivot - dot * 0.67, color: color)
        }
        if complete || incoming {
            if bottom - pivot > 86 || incoming {
                arrow(x: x, y: incoming ? pivot + dot * 0.8 : bottom - 42, color: color)
            }
        }
        Button { locate(edge.start) } label: {
            Group {
                if emphasized || animated {
                    AgentAvatar(client: edge.client, diameter: dot + 4, active: true)
                } else {
                    ClientGlyph(client: edge.client, size: dot * 0.75).foregroundStyle(palette.signal(edge.client))
                        .frame(width: dot, height: dot)
                        .background(palette.conversation, in: Circle())
                        .overlay(Circle().strokeBorder(palette.line, lineWidth: 0.85))
                }
            }
            .opacity(failed ? 0.54 : 1).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .position(x: x, y: pivot)
        .accessibilityLabel("查看 \(edge.client.label) 交接").help(edge.client.label)
        if let label = edge.label, complete {
            Button { if let end = edge.end { locate(end) } } label: {
                Text(label)
                    .font(.system(size: 10.6 * min(1.13, scale), weight: .medium))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.77)
                    .foregroundStyle(palette.returnLine)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(palette.inspector, in: Capsule())
                    .background(palette.returnLine.opacity(0.09), in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.returnLine.opacity(0.78), lineWidth: 1))
                    .frame(maxWidth: min(width - 6, max(50, stride + 22)))
            }
            .buttonStyle(.plain).help("查看回信 · \(label)")
            .position(x: min(width - 31, x), y: min(bottom - 17, pivot + dot * 0.5 + 13))
        }
        if animated && !reduceMotion {
            FlyingLetter(path: line, color: color).id(flight).allowsHitTesting(false)
        }
    }

    private func arrow(x: CGFloat, y: CGFloat, color: Color) -> some View {
        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(color).position(x: x, y: y).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// SwiftUI interpolates travelled distance, not the end coordinates. The plane follows
/// the tangent of the same cubic path used to draw the message exchange.
struct FlyingLetter: View {
    let path: Path
    let color: Color
    @State private var progress: CGFloat = 0
    var body: some View {
        Image(systemName: "paperplane.fill")
            .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            .shadow(color: color, radius: 1.2).shadow(color: .black.opacity(0.35), radius: 2)
            .modifier(FlightPosition(path: path, progress: progress))
            .onAppear { withAnimation(.easeInOut(duration: 0.86)) { progress = 1 } }
            .accessibilityHidden(true)
    }
}

nonisolated private struct FlightPosition: AnimatableModifier {
    let path: Path
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = max(0.002, min(progress, 1))
        let current = path.trimmedPath(from: 0, to: p).currentPoint ?? .zero
        let previous = path.trimmedPath(from: 0, to: max(0.001, p - 0.01)).currentPoint ?? current
        let angle = atan2(current.y - previous.y, current.x - previous.x)
        return content.rotationEffect(.radians(angle + .pi / 4))
            .position(current)
            .opacity(min(1, max(0, min(progress, 1 - progress) * 10)))
    }
}
