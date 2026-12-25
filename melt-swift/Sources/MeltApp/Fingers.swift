// What fingers on the 3D view mean: one on a shape or a handle moves it, one on nothing slides the view, two turn it
// and zoom. A finger that stays still asks for the menu. No UIKit here, so the tests on a Mac can put fingers down too.
import Foundation
import CoreGraphics
import MeltCore

final class Fingers {
    /// A finger is held this long for the menu.
    static let patience: TimeInterval = 0.5
    /// How far from a handle a fingertip still means it.
    static let reach: CGFloat = 26

    private enum Now {
        case none
        case one(Int, slack: CGFloat, taps: Int)
        case two(Int, Int)
        /// Done, but not everything is off the glass yet: what is left does nothing.
        case over
    }
    private unowned let view: SceneView
    private var now = Now.none
    private var at: [Int: CGPoint] = [:]
    private var timer: Timer?

    // two fingers: where they were at the last step, and what they have been found to do
    private var middle = CGPoint.zero, spread: CGFloat = 0
    private var firstMiddle = CGPoint.zero, firstSpread: CGFloat = 0
    private var turns = false, zooms = false

    /// Opens the menu of what is below a finger that was held.
    var onHold: (CGPoint) -> Void = { _ in }
    /// Taps add to the selection.
    var adds: () -> Bool = { false }

    init(_ view: SceneView) { self.view = view }

    /// `fine` is a pencil or a pointer: it points as exactly as a mouse.
    func down(_ id: Int, _ p: CGPoint, fine: Bool = false, taps: Int = 1) {
        at[id] = p
        switch now {
        case .none:
            view.model.settle()
            view.model.endTyping()
            view.finishPress()
            view.beginPress(p, part: view.part(at: p, reach: fine ? Gizmo.reach : Fingers.reach))
            now = .one(id, slack: fine ? 3 : 8, taps: taps)
            timer = Timer.scheduledTimer(withTimeInterval: Fingers.patience, repeats: false) { [weak self] _ in self?.held() }
        case .one(let first, _, _):
            // a shape in the hand stays there, whatever else touches the glass
            if view.isPulling { return }
            timer?.invalidate()
            view.finishPress()
            now = .two(first, id)
            (middle, spread) = pair(first, id)
            (firstMiddle, firstSpread) = (middle, spread)
            turns = false; zooms = false
        case .two, .over: break
        }
    }

    func move(_ to: [Int: CGPoint]) {
        for (id, p) in to where at[id] != nil { at[id] = p }
        switch now {
        case .one(let id, let slack, _):
            guard let p = to[id] else { return }
            view.movePress(p, DragModifiers(), slack: slack)
            if !view.isWaiting { timer?.invalidate() }
        case .two(let a, let b): both(a, b)
        case .none, .over: break
        }
    }

    func up(_ id: Int) {
        at[id] = nil
        timer?.invalidate()
        switch now {
        case .one(id, _, let taps):
            view.endPress(extend: adds(), clicks: taps)
            now = .none
        case .two(let a, let b) where id == a || id == b: now = .over
        default: break
        }
        if at.isEmpty { now = .none }
    }

    /// The system took the fingers away, for a gesture of its own: nothing they did here was meant.
    func cancel() {
        timer?.invalidate()
        if !view.cancelDrag() { view.finishPress() }
        at = [:]
        now = .none
    }

    /// The finger has been still for a while.
    func held() {
        guard case .one(let id, _, _) = now, view.isWaiting, let p = at[id] else { return }
        view.finishPress()
        now = .over
        onHold(p)
    }

    private func pair(_ a: Int, _ b: Int) -> (CGPoint, CGFloat) {
        let p = at[a] ?? .zero, q = at[b] ?? .zero
        return (CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2), max(hypot(p.x - q.x, p.y - q.y), 20))
    }
    private func both(_ a: Int, _ b: Int) {
        let (m, s) = pair(a, b)
        // Two fingers never move quite together. What they clearly do begins at once; the other thing has to be
        // meant as well, or the view would shake a little closer with every turn.
        if !turns && hypot(m.x - firstMiddle.x, m.y - firstMiddle.y) > (zooms ? 26 : 7) { turns = true; middle = m }
        if !zooms && abs(s - firstSpread) > (turns ? 40 : 12) { zooms = true; spread = s }
        if turns { view.moveCamera { $0.orbit(dx: Float(m.x - middle.x), dy: Float(m.y - middle.y)) } }
        if zooms { view.moveCamera { $0.zoom(Float(spread / s), toward: m, size: view.bounds.size) } }
        middle = m; spread = s
    }
}
