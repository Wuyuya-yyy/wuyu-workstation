import AppKit
import Foundation

struct ResizeEdgeMask: OptionSet, Equatable, Sendable {
    let rawValue: Int
    static let left = ResizeEdgeMask(rawValue: 1 << 0)
    static let right = ResizeEdgeMask(rawValue: 1 << 1)
    static let top = ResizeEdgeMask(rawValue: 1 << 2)
    static let bottom = ResizeEdgeMask(rawValue: 1 << 3)
}

/// All coordinates here are in points. The screen frame is in AppKit coordinates.
/// The slot positions are measured from the top (or left) in SwiftUI coordinates.
struct CapsuleGeometry: Sendable {
    let vertical: Bool
    let thickness: CGFloat
    let length: CGFloat
    let endCenter: CGFloat
    let pitch: CGFloat
    let icon: CGFloat

    static let widthKey = "workstation.hud.vertical.width"
    static let heightKey = "workstation.hud.horizontal.height"
    static let verticalLengthKey = "workstation.hud.vertical.length"
    static let horizontalLengthKey = "workstation.hud.horizontal.length"
    static let verticalPositionKey = "workstation.hud.vertical.anchor"
    static let horizontalPositionKey = "workstation.hud.horizontal.anchor"
    static let margin: CGFloat = 6
    static let slots = 6 // home, four clients and the action menu

    init(size: CGSize, vertical: Bool) {
        self.vertical = vertical
        thickness = max(1, vertical ? size.width : size.height)
        length = max(1, vertical ? size.height : size.width)
        endCenter = min(length * 0.155, max(28, thickness * 0.60))
        pitch = (length - 2 * endCenter) / CGFloat(Self.slots - 1)
        icon = max(1, min(thickness - 16, min(82, pitch * 0.84)))
    }

    func point(_ index: Int) -> CGPoint {
        let along = endCenter + pitch * CGFloat(index)
        return vertical ? CGPoint(x: thickness / 2, y: along) : CGPoint(x: along, y: thickness / 2)
    }

    static func breadthRange(_ vertical: Bool) -> ClosedRange<CGFloat> { vertical ? 46...134 : 42...112 }
    static func extentRange(_ vertical: Bool, visible: CGRect) -> ClosedRange<CGFloat> {
        let maximum = max(1, floor((vertical ? visible.height : visible.width) - 2 * margin))
        return min(204, maximum)...maximum
    }

    static func clamp(_ value: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat {
        min(range.upperBound, max(range.lowerBound, value))
    }

    static func saved(edge: StageBarEdge, visible: CGRect, fallback: StageBarMetrics, defaults: UserDefaults = .standard) -> CGRect {
        let vertical = edge.isVertical
        let raw = CGFloat(defaults.double(forKey: vertical ? widthKey : heightKey))
        let initial = vertical ? min(fallback.verticalWidth, 86) : max(42, fallback.horizontalHeight)
        let breadth = clamp(raw > 0 ? raw : initial, breadthRange(vertical))
        let stored = CGFloat(defaults.double(forKey: vertical ? verticalLengthKey : horizontalLengthKey))
        let extent = clamp(stored > 0 ? stored : breadth * 5, extentRange(vertical, visible: visible))
        let key = vertical ? verticalPositionKey : horizontalPositionKey
        let fraction = defaults.object(forKey: key) == nil ? 0.5 : clamp(CGFloat(defaults.double(forKey: key)), 0...1)
        let frame = visible.insetBy(dx: margin, dy: margin)
        if vertical {
            return CGRect(x: edge == .left ? frame.minX : frame.maxX - breadth,
                          y: (frame.minY + (frame.height - extent) * fraction).rounded(), width: breadth, height: extent)
        }
        return CGRect(x: (frame.minX + (frame.width - extent) * fraction).rounded(),
                      y: edge == .bottom ? frame.minY : frame.maxY - breadth, width: extent, height: breadth)
    }

    static func persist(_ frame: CGRect, edge: StageBarEdge, visible: CGRect, defaults: UserDefaults = .standard) {
        let vertical = edge.isVertical
        let usable = visible.insetBy(dx: margin, dy: margin)
        let thickness = clamp(vertical ? frame.width : frame.height, breadthRange(vertical))
        let length = clamp(vertical ? frame.height : frame.width, extentRange(vertical, visible: visible))
        let room = (vertical ? usable.height : usable.width) - length
        let delta = vertical ? frame.minY - usable.minY : frame.minX - usable.minX
        let fraction = room > 0 ? clamp(delta / room, 0...1) : 0.5
        defaults.set(Double(thickness.rounded()), forKey: vertical ? widthKey : heightKey)
        defaults.set(Double(length.rounded()), forKey: vertical ? verticalLengthKey : horizontalLengthKey)
        defaults.set(Double(fraction), forKey: vertical ? verticalPositionKey : horizontalPositionKey)
    }

    static func reset(vertical: Bool, defaults: UserDefaults = .standard) {
        let keys = vertical ? [widthKey, verticalLengthKey, verticalPositionKey] :
            [heightKey, horizontalLengthKey, horizontalPositionKey]
        for key in keys { defaults.removeObject(forKey: key) }
    }

    /// Inner and outer sides both respond. The rounded ends have a larger hit
    /// target, including the visible arcs at 45 degrees. Icon centers stay free.
    static func hit(_ point: CGPoint, bounds: CGRect, vertical: Bool) -> ResizeEdgeMask {
        guard bounds.contains(point) else { return [] }
        let thickness = min(bounds.width, bounds.height)
        let side = min(11, max(7, thickness * 0.115))
        let cap = min(15, max(10, thickness * 0.155))
        let x = min(point.x - bounds.minX, bounds.maxX - point.x)
        let y = min(point.y - bounds.minY, bounds.maxY - point.y)
        let horizontal: ResizeEdgeMask = point.x < bounds.midX ? .left : .right
        let upright: ResizeEdgeMask = point.y < bounds.midY ? .bottom : .top
        let corner = max(14, thickness * 0.24)
        if x <= corner && y <= corner { return [horizontal, upright] }
        if x <= (vertical ? side : cap) { return horizontal }
        if y <= (vertical ? cap : side) { return upright }
        return []
    }

    /// Anchor the opposite edge on the long axis. The short axis remains docked.
    static func resized(start: CGRect, mask: ResizeEdgeMask, dx: CGFloat, dy: CGFloat,
                        edge: StageBarEdge, visible: CGRect) -> CGRect {
        let frame = visible.insetBy(dx: margin, dy: margin)
        let vertical = edge.isVertical
        let widthLimits = vertical ? breadthRange(true) : extentRange(false, visible: visible)
        let heightLimits = vertical ? extentRange(true, visible: visible) : breadthRange(false)
        let widthDelta = mask.contains(.left) ? -dx : (mask.contains(.right) ? dx : 0)
        let heightDelta = mask.contains(.bottom) ? -dy : (mask.contains(.top) ? dy : 0)
        var width = clamp((start.width + widthDelta).rounded(), widthLimits)
        var height = clamp((start.height + heightDelta).rounded(), heightLimits)
        var x = mask.contains(.left) ? start.maxX - width : start.minX
        var y = mask.contains(.bottom) ? start.maxY - height : start.minY
        if vertical {
            x = edge == .right ? frame.maxX - width : frame.minX
            if mask.contains(.bottom) && y < frame.minY { height = start.maxY - frame.minY; y = frame.minY }
            if mask.contains(.top) { height = min(height, frame.maxY - y) }
        } else {
            y = edge == .top ? frame.maxY - height : frame.minY
            if mask.contains(.left) && x < frame.minX { width = start.maxX - frame.minX; x = frame.minX }
            if mask.contains(.right) { width = min(width, frame.maxX - x) }
        }
        width = clamp(width, widthLimits)
        height = clamp(height, heightLimits)
        return CGRect(x: min(frame.maxX - width, max(x, frame.minX)).rounded(),
                      y: min(frame.maxY - height, max(y, frame.minY)).rounded(),
                      width: width, height: height)
    }
}

/// Edge detection deliberately uses screen coordinates only. There is no global
/// keyboard/mouse hook, invisible click-through window or captured screen content.
struct DockReveal {
    enum Update { case none, show, hide }
    static let preferenceKey = "workstation.hud.autoHide"
    static func enabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: preferenceKey) as? Bool ?? true
    }

    private var entered: TimeInterval?
    private var departed: TimeInterval?
    private var heldUntil: TimeInterval = 0
    mutating func hold(until: TimeInterval) {
        entered = nil
        departed = nil
        heldUntil = until
    }

    static func nearEdge(_ pointer: CGPoint, edge: StageBarEdge, visible: CGRect) -> Bool {
        let zone: CGFloat = 5
        switch edge {
        case .left, .right:
            let x = edge == .left ? visible.minX : visible.maxX
            return abs(pointer.x - x) <= zone && pointer.y >= visible.minY + 10 && pointer.y <= visible.maxY - 10
        case .top, .bottom:
            let y = edge == .top ? visible.maxY : visible.minY
            return abs(pointer.y - y) <= zone && pointer.x >= visible.minX + 10 && pointer.x <= visible.maxX - 10
        }
    }

    mutating func update(time: TimeInterval, visible: CGRect, edge: StageBarEdge, frame: CGRect,
                         mouse: CGPoint, shown: Bool, busy: Bool) -> Update {
        if busy || time < heldUntil {
            entered = nil
            departed = nil
            return .none
        }
        let atEdge = Self.nearEdge(mouse, edge: edge, visible: visible)
        if !shown {
            departed = nil
            guard atEdge else { entered = nil; return .none }
            guard let since = entered else { entered = time; return .none }
            guard time - since >= 0.065 else { return .none }
            hold(until: time + 0.32)
            return .show
        }
        entered = nil
        if atEdge || frame.insetBy(dx: -13, dy: -13).contains(mouse) {
            departed = nil
            return .none
        }
        guard let since = departed else { departed = time; return .none }
        guard time - since >= 0.44 else { return .none }
        departed = nil
        return .hide
    }

    static func tucked(_ frame: CGRect, edge: StageBarEdge) -> CGRect {
        switch edge {
        case .left: frame.offsetBy(dx: -min(frame.width, 48), dy: 0)
        case .right: frame.offsetBy(dx: min(frame.width, 48), dy: 0)
        case .top: frame.offsetBy(dx: 0, dy: min(frame.height, 48))
        case .bottom: frame.offsetBy(dx: 0, dy: -min(frame.height, 48))
        }
    }
}
