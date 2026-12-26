import AppKit
import Foundation

@main
@MainActor
enum CapsuleChecks {
    static var checks = 0
    static func expect(_ condition: Bool, _ label: String) {
        precondition(condition, label)
        checks += 1
    }

    static func main() {
        let suite = "local.nightye.wuyu.dock-tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let old = StageBarMetrics(horizontalHeight: 40, horizontalWidth: 1920,
                                  verticalWidth: 86, verticalHeight: 1050, uiScale: 1)
        let view = CGRect(x: 0, y: 0, width: 1920, height: 1044)
        let right = CapsuleGeometry.saved(edge: .right, visible: view, fallback: old, defaults: d)
        expect(right.width == 86 && right.height == 430, "prior screenshot geometry")
        let narrower = CapsuleGeometry.resized(start: right, mask: .left, dx: 24, dy: 114, edge: .right, visible: view)
        expect(narrower.width == 62 && narrower.height == 430 && narrower.maxX == right.maxX, "width independent")
        let shorter = CapsuleGeometry.resized(start: right, mask: .bottom, dx: -80, dy: 120, edge: .right, visible: view)
        expect(shorter.width == 86 && shorter.height == 310 && shorter.maxY == right.maxY, "length independent")
        let both = CapsuleGeometry.resized(start: right, mask: [.top, .left], dx: -26, dy: 147, edge: .right, visible: view)
        expect(both.width == 112 && both.height == 577 && both.maxX == right.maxX && both.minY == right.minY, "corner")
        CapsuleGeometry.persist(both, edge: .right, visible: view, defaults: d)
        expect(CapsuleGeometry.saved(edge: .right, visible: view, fallback: old, defaults: d) == both, "restore size and anchor")
        let top = CapsuleGeometry.saved(edge: .top, visible: view, fallback: old, defaults: d)
        expect(top.height == 42 && top.width == 210, "orientation does not share saved length")
        CapsuleGeometry.reset(vertical: true, defaults: d)
        expect(CapsuleGeometry.saved(edge: .right, visible: view, fallback: old, defaults: d) == right, "reset")
        let screens = [view, CGRect(x: -1512, y: -20, width: 1512, height: 945),
                       CGRect(x: 1920, y: 80, width: 1024, height: 590)]
        let handles: [ResizeEdgeMask] = [.top, .bottom, .left, .right, [.top,.left], [.top,.right], [.bottom,.left], [.bottom,.right]]
        for edge in StageBarEdge.allCases {
            for screen in screens {
                CapsuleGeometry.reset(vertical: edge.isVertical, defaults: d)
                let start = CapsuleGeometry.saved(edge: edge, visible: screen, fallback: old, defaults: d)
                for mask in handles {
                    for delta in [-4000.0,-31,0,31,4000] {
                        let rect = CapsuleGeometry.resized(start: start, mask: mask, dx: delta, dy: delta,
                                                          edge: edge, visible: screen)
                        expect(screen.insetBy(dx: 6, dy: 6).contains(rect), "screen clipping \(edge) \(mask) \(rect)")
                        CapsuleGeometry.persist(rect, edge: edge, visible: screen, defaults: d)
                        let back = CapsuleGeometry.saved(edge: edge, visible: screen, fallback: old, defaults: d)
                        expect(back == rect, "round trip \(rect) \(back)")
                        let anchor = BoardAnchor(edge: edge, screen: screen, dock: rect)
                        for h: CGFloat in [83, 340, 600] {
                            let card = anchor.frame(width: h == 83 ? 332 : 392, height: h)
                            expect(screen.contains(card) && !card.intersects(rect) && card.height > 0, "board inside \(edge)")
                            expect(card.width >= 332, "board width independent of capsule")
                        }
                        let geo = CapsuleGeometry(size: rect.size, vertical: edge.isVertical)
                        expect(geo.icon > 23 && geo.icon <= geo.pitch && geo.icon <= geo.thickness - 12, "content fits")
                        for index in 0..<6 {
                            let control = geo.point(index)
                            expect(CapsuleGeometry.hit(control, bounds: CGRect(origin: .zero, size: rect.size), vertical: edge.isVertical).isEmpty,
                                   "control clipped by resize overlay")
                        }
                    }
                }
            }
            let pointer: CGPoint = switch edge {
            case .left: CGPoint(x: view.minX + 1,y: view.midY)
            case .right: CGPoint(x: view.maxX - 1,y: view.midY)
            case .top: CGPoint(x: view.midX,y: view.maxY - 1)
            case .bottom: CGPoint(x: view.midX,y: view.minY + 1)
            }
            var controller = DockReveal()
            let frame = CapsuleGeometry.saved(edge: edge, visible: view, fallback: old, defaults: d)
            func event(_ t: Double, _ p: CGPoint, _ shown: Bool, busy: Bool = false) -> DockReveal.Update {
                controller.update(time: t, visible: view, edge: edge, frame: frame, mouse: p, shown: shown, busy: busy)
            }
            expect(event(0, pointer, false) == .none, "avoid immediate flash")
            expect(event(0.08, pointer, false) == .show, "reveal on edge \(edge)")
            let center = CGPoint(x: frame.midX, y: frame.midY), away = CGPoint(x: view.midX, y: view.midY)
            let hud = BoardAnchor(edge: edge, screen: view, dock: frame).frame(height: 500)
            let to = CGPoint(x: hud.midX, y: hud.midY)
            var transition = BoardDeparture()
            for step in 0...100 {
                let f = CGFloat(step) / 100
                let moved = CGPoint(x: (1-f)*center.x + f*to.x, y: (1-f)*center.y + f*to.y)
                expect(!transition.shouldClose(moved, at: Double(step), dock: frame, panel: hud, held: false), "safe gap")
            }
            expect(!transition.shouldClose(.zero, at: 101, dock: frame, panel: hud, held: false), "close grace")
            expect(!transition.shouldClose(.zero, at: 102, dock: frame, panel: hud, held: true), "hold pinned")
            expect(!transition.shouldClose(.zero, at: 104, dock: frame, panel: hud, held: false), "unpin grace")
            expect(transition.shouldClose(.zero, at: 104.4, dock: frame, panel: hud, held: false), "close on departure")
            let floating = BoardAnchor(edge: edge, screen: view, dock: nil).frame(height: 83)
            expect(view.contains(floating), "alerts work with collapsed dock")
            expect(event(0.6, center, true) == .none, "stay over panel")
            expect(event(0.7, away, true) == .none, "hold on departure")
            expect(event(1.3, away, true, busy: true) == .none, "no hiding during menu or drag")
            expect(event(1.45, away, true) == .none, "resume delay")
            expect(event(1.9, away, true) == .hide, "hide after departure")
            expect(event(3.0, away, false) == .none, "idle away from edge")
        }
        print("PASS · \(checks) dock resizing, frame, activation and state assertions")
    }
}
