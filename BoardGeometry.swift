import Foundation

/// AppKit global coordinates. The available frame excludes Dock, menu bar and
/// notch. On a second screen the origin is frequently negative.
struct BoardAnchor {
    let edge: StageBarEdge
    let screen: CGRect
    let dock: CGRect?

    func frame(width: CGFloat = 392, height: CGFloat) -> CGRect {
        let margin: CGFloat = 10
        var region = screen.insetBy(dx: margin, dy: margin)
        if let dock {
            switch edge {
            case .left:
                let start = dock.maxX + margin
                region.size.width = max(1, region.maxX - start)
                region.origin.x = start
            case .right: region.size.width = max(1, dock.minX - margin - region.minX)
            case .top: region.size.height = max(1, dock.minY - margin - region.minY)
            case .bottom:
                let start = dock.maxY + margin
                region.size.height = max(1, region.maxY - start)
                region.origin.y = start
            }
        }
        let w = min(width, region.width), h = min(height, region.height)
        let anchor = dock ?? screen
        var x = (anchor.midX - w/2).rounded(), y = (anchor.midY - h/2).rounded()
        switch edge {
        case .left: x = region.minX
        case .right: x = region.maxX - w
        case .top: y = region.maxY - h
        case .bottom: y = region.minY
        }
        return CGRect(x: min(region.maxX - w, max(region.minX, x)),
                      y: min(region.maxY - h, max(region.minY, y)), width: w, height: h)
    }
}

struct BoardDeparture {
    private var since: TimeInterval?

    /// The 10pt gap is part of the hover surface, without an invisible overlay
    /// intercepting clicks. A short grace period also allows diagonal movement.
    mutating func shouldClose(_ point: CGPoint, at time: TimeInterval, dock: CGRect?, panel: CGRect, held: Bool) -> Bool {
        if held || panel.insetBy(dx: -8, dy: -8).contains(point) ||
            dock?.insetBy(dx: -9, dy: -9).contains(point) == true {
            since = nil
            return false
        }
        guard let since else { self.since = time; return false }
        return time - since > 0.38
    }
}
