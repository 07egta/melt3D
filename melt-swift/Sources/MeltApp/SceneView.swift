// The 3D view: drawing on demand, the camera, and what a press, a pull and a release do in it. What makes a press,
// a mouse or a finger, is the business of ViewportView (Mac/ViewportMac.swift, Pad/ViewportPad.swift).
import SwiftUI
import MetalKit
import MeltCore
import simd

class SceneView: MTKView, MTKViewDelegate {
    unowned let model: AppModel
    let renderer: Renderer
    private(set) var camera = Camera()
    private var animation: Timer?
    /// Where the camera is gliding to, while it is.
    private var goal: Camera?
    private(set) var hover: GizmoPart?
    private(set) var hovered: Set<UUID> = []
    /// "Drag to move" is shown until it has been done.
    private var movedOnce = false
    /// The space key: the pointer slides the view wherever it is.
    var spaceHeld = false

    private enum Press {
        case none
        /// Pressed, not yet moved.
        case pending(at: CGPoint, hit: (id: UUID, point: V3)?, part: GizmoPart?)
        case drag(DragSession)
        case pan
    }
    private var press = Press.none
    private var lastPoint = CGPoint.zero

    init(model: AppModel, renderer: Renderer) {
        self.model = model
        self.renderer = renderer
        super.init(frame: .zero, device: renderer.device)
        colorPixelFormat = Renderer.color
        depthStencilPixelFormat = Renderer.depth
        sampleCount = Renderer.samples
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self
    }
    required init(coder: NSCoder) { fatalError() }

    // MARK: what a device does in its own way

    enum Hand { case arrow, pointing, open, closed }
    /// The shape of the pointer, where there is one.
    func show(_ hand: Hand) {}
    /// A few words beside the pointer or the finger: what it does, or the measure while dragging. "" takes them away.
    func say(_ text: String, at p: CGPoint) {}
    /// The words that are shown now.
    var label: String? { nil }
    var isDark: Bool { false }

    // MARK: drawing

    func redraw() {
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay()
        #endif
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { redraw() }
    func draw(in view: MTKView) {
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable, let cmd = renderer.queue.makeCommandBuffer() else { drawLater(); return }
        missed = 0
        renderer.encode(picture, into: cmd, pass: pass)
        cmd.present(drawable)
        cmd.commit()
    }
    private var missed = 0
    /// A busy device may have no picture to draw into. Nothing else would ask again, and the old one would stay.
    private func drawLater() {
        guard window != nil, drawableSize.width > 0, missed < 40 else { return }
        missed += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.redraw() }
    }
    /// What the view shows now.
    var picture: Frame {
        let editor = model.editor, env = shownEnv
        let overlay = OverlayBuilder.build(editor: editor, camera: camera, size: bounds.size, env: env, active: active)
        return Frame(camera: camera, size: bounds.size, env: env, overlay: overlay, selection: editor.selection, hovered: hovered)
    }
    /// The handle that is held, else the one under the pointer.
    private var active: GizmoPart? {
        switch press {
        case .drag(let s): return s.part
        // a finger sees what it holds before it moves
        case .pending(_, _, let part) where Device.touch: return part
        default: return hover
        }
    }

    /// The app's own backdrop goes dark with the system; one that a file brings stays as it is.
    var shownEnv: MeltCore.Environment {
        var env = model.editor.scene.env
        if isDark && len(env.backdrop - Editor.daylight) < 0.01 { env.backdrop = Editor.night }
        return env
    }
    /// The scene, the handles or the view changed under a resting pointer: what it said there may no longer be true.
    func forgetPointer() {
        guard case .none = press else { return }
        say("", at: .zero)
        if hover == nil && hovered.isEmpty { return }
        hover = nil; hovered = []
        show(.arrow)
        redraw()
    }
    var isDragging: Bool { if case .none = press { return false } else { return true } }
    /// Is a shape or a handle being pulled, so that the camera has to stay?
    var isPulling: Bool { if case .drag = press { return true } else { return false } }
    /// Is something pressed that has not moved yet?
    var isWaiting: Bool { if case .pending = press { return true } else { return false } }

    // MARK: camera

    /// Glides to a new view in a quarter of a second.
    func animate(to goal: Camera) {
        animation?.invalidate()
        forgetPointer()
        self.goal = goal
        let from = camera, start = Date()
        // the short way round
        let turn = (goal.yaw - from.yaw).remainder(dividingBy: 2 * .pi)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let t = Float(min(Date().timeIntervalSince(start) / 0.25, 1))
            let k = t * t * (3 - 2 * t)
            self.camera.target = from.target + (goal.target - from.target) * k
            self.camera.distance = from.distance + (goal.distance - from.distance) * k
            self.camera.yaw = from.yaw + turn * k
            self.camera.pitch = from.pitch + (goal.pitch - from.pitch) * k
            self.redraw()
            if t >= 1 { timer.invalidate(); self.goal = nil }
        }
        animation = timer
        // also while something is held
        RunLoop.main.add(timer, forMode: .common)
    }
    /// The part of the view that no panel covers.
    var free: CGRect {
        // under fingers the view does not make way when something is chosen, so the panel has its room from the start
        Layout.free(bounds.size, inspector: Device.touch || !model.editor.selection.isEmpty, top: safeAreaInsets.top, bottom: safeAreaInsets.bottom)
    }
    /// The same during the tutorial, below its card.
    var practiceRoom: CGRect {
        Layout.free(bounds.size, inspector: Layout.room(bounds.width) != .compact, top: max(safeAreaInsets.top + 200, TourView.bottom(bounds.width)), bottom: safeAreaInsets.bottom)
    }
    /// Looks at the selection, or everything.
    func frameShapes(animated: Bool = true, everything: Bool = false) {
        let chosen = everything ? [] : model.editor.selectedShapes
        let box = ShapeGeometry.bounds(chosen.isEmpty ? model.editor.allShapes.filter(\.visible) : chosen)
        if bounds.width < 10 { return }
        var goal = camera.framing(box, size: bounds.size, free: free)
        if !chosen.isEmpty { goal = camera.framing(box, size: bounds.size, free: free.insetBy(dx: free.width * 0.08, dy: free.height * 0.08)) }
        if animated { animate(to: goal) } else { stop(); camera = goal; redraw() }
    }
    private func stop() { animation?.invalidate(); goal = nil; forgetPointer() }
    /// Turns the view to one of the fixed sides, without sliding or zooming it. The first one shows everything again.
    func turn(to side: Camera.Side) {
        var goal = self.goal ?? camera
        (goal.yaw, goal.pitch) = side.angles(goal.yaw)
        if side == .start { goal = goal.framing(ShapeGeometry.bounds(model.editor.allShapes.filter(\.visible)), size: bounds.size, free: free) }
        animate(to: goal)
    }
    /// The buttons and keys for people without a wheel or trackpad.
    func zoom(_ factor: Float) {
        // a second press goes on from where the first one leads
        var goal = self.goal ?? camera
        goal.zoom(factor, toward: CGPoint(x: free.midX, y: free.midY), size: bounds.size)
        animate(to: goal)
    }
    /// For a view that is new or has another size. The tutorial needs room for a shape that is not there yet.
    func fit(animated: Bool) {
        if model.tour.running { lookAtPractice() } else { frameShapes(animated: animated, everything: true) }
    }
    /// Room for the box and for the shape that will be added left of it, with its handles, below the tutorial's card.
    func lookAtPractice() {
        stop()
        camera = Camera()
        var box = ShapeGeometry.bounds(model.editor.allShapes)
        box.add(V3(-58, -20, 0)); box.add(V3(34, 20, 44))
        if bounds.width >= 10 {
            camera = camera.framing(box, size: bounds.size, free: practiceRoom)
        }
        redraw()
    }
    func moveCamera(_ body: (inout Camera) -> Void) {
        stop()
        body(&camera)
        redraw()
        model.tour.look()
    }

    // MARK: one press, from down to up

    /// The handle at a point. A finger reaches further than a pointer.
    func part(at p: CGPoint, reach: CGFloat = Gizmo.reach) -> GizmoPart? { Gizmo(editor: model.editor, camera: camera, size: bounds.size)?.hit(p, reach: reach) }
    func pick(_ p: CGPoint) -> (id: UUID, point: V3)? { model.editor.pick(camera.ray(p, size: bounds.size)) }

    func beginPress(_ p: CGPoint, part: GizmoPart?) {
        lastPoint = p
        press = .pending(at: p, hit: part == nil ? pick(p) : nil, part: part)
        if Device.touch && part != nil { redraw() }
    }
    func beginPan(_ p: CGPoint) { lastPoint = p; press = .pan; show(.closed) }

    /// `slack` is how far a press may wander before it is a pull.
    func movePress(_ p: CGPoint, _ mods: DragModifiers, slack: CGFloat = 3) {
        let dx = Float(p.x - lastPoint.x), dy = Float(p.y - lastPoint.y)
        switch press {
        case .pending(let start, let hit, let part):
            if hypot(p.x - start.x, p.y - start.y) < slack { return }
            var session: DragSession?
            if let part {
                session = DragSession(editor: model.editor, camera: camera, size: bounds.size, start: start, mode: .part(part, shift: mods.shift))
            } else if let hit {
                if !model.editor.selection.contains(hit.id) { model.editor.select(model.editor.target(hit.id)) }
                session = DragSession(editor: model.editor, camera: camera, size: bounds.size, start: start, mode: .body(grab: hit.point, primary: hit.id))
            }
            if let session {
                press = .drag(session)
                model.calmPanels = true
                hovered = []
                if part == nil { movedOnce = true }
                show(.closed)
                update(session, p, mods)
            } else {
                // on nothing it slides the view
                press = .pan
                show(.closed)
                moveCamera { $0.pan(dx: Float(p.x - start.x), dy: Float(p.y - start.y), size: bounds.size) }
            }
        case .drag(let session): update(session, p, mods)
        case .pan: moveCamera { $0.pan(dx: dx, dy: dy, size: bounds.size) }
        case .none: break
        }
        lastPoint = p
    }
    private func update(_ session: DragSession, _ p: CGPoint, _ mods: DragModifiers) {
        session.update(p, mods)
        say(session.label, at: p)
        redraw()
    }
    /// A press that did not move is a click.
    func endPress(extend: Bool, clicks: Int) {
        if case .pending(let at, var hit, let part) = press {
            // a click on a handle does nothing; a double click still means the part below it
            if part != nil && clicks == 2 { hit = pick(at) }
            if part == nil || hit != nil { model.editor.click(hit?.id, extend: extend, part: clicks == 2) }
        }
        finishPress()
    }
    /// Lets go of whatever is held, and keeps what it did.
    func finishPress() {
        if case .drag(let s) = press { s.end() }
        press = .none
        if model.calmPanels { model.calmPanels = false }
        say("", at: .zero)
        redraw()
    }
    /// Puts back what is being dragged.
    func cancelDrag() -> Bool {
        guard case .drag(let s) = press else { return false }
        s.cancel()
        finishPress()
        return true
    }

    /// The pointer rests here with nothing pressed.
    func point(at p: CGPoint, covered: Bool) {
        let part = part(at: p)
        let under = part != nil || spaceHeld || covered ? nil : pick(p)?.id
        let ids = under.map { model.editor.target($0) } ?? []
        if part != hover || ids != hovered { hover = part; hovered = ids; redraw() }
        if covered { say("", at: p); return }
        if part != nil { show(.pointing) } else if spaceHeld || under != nil { show(.open) } else { show(.arrow) }
        switch part {
        case .axis(let i): say(model.editor.tool == .size ? Str.grabStretch(i) : i == 2 ? Str.grabHeight : Str.grabAxis, at: p)
        case .plane(let i): say(i == 2 ? Str.grabFloor : Str.grabPlane, at: p)
        case .face(let k): say(Str.grabStretch(k / 2), at: p)
        case .arc: say(Str.grabTurn, at: p)
        case .middle: say(model.editor.tool == .move ? Str.grabMove : Str.grabSize, at: p)
        case nil: say(under != nil && !movedOnce ? Str.grabMove : "", at: p)
        }
    }
    func pointerLeft() {
        if hover != nil || !hovered.isEmpty { hover = nil; hovered = []; redraw() }
        if case .none = press { say("", at: .zero) }
        show(.arrow)
    }
    /// Nothing under the pointer is lit while a menu is open.
    func dimPointer() { hovered = []; say("", at: .zero) }

    // MARK: the menu of a shape

    struct Entry { let title: String, symbol: String, isLast: Bool, run: () -> Void }
    /// What a right click or a long touch offers: for the shape at that point, else for the view.
    func entries(at p: CGPoint) -> [Entry] {
        let e = model.editor, model = model
        func entry(_ title: String, _ symbol: String, last: Bool = false, _ run: @escaping () -> Void) -> Entry { Entry(title: title, symbol: symbol, isLast: last, run: run) }
        guard let hit = pick(p) else {
            return [entry(Str.showAll, "arrow.up.left.and.arrow.down.right") { model.showAll() },
                    entry(Str.selectAll, "checkmark.circle") { model.selectAll() }]
                + (model.board.isEmpty ? [] : [entry(Str.paste, "doc.on.clipboard") { model.paste() }])
        }
        if !e.selection.contains(hit.id) { e.select(e.target(hit.id)) }
        let cuts = e.selectedShapes.allSatisfy { $0.op == .Subtract }
        return [entry(Str.copy, "doc.on.doc") { model.copy() },
                entry(Str.duplicate, "plus.square.on.square") { model.duplicate() },
                entry(Str.mirror, "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.mirror() },
                entry(cuts ? Str.add : Str.cut, cuts ? "plus" : "scissors") { model.settle(); e.updateSelected { $0.op = cuts ? .Add : .Subtract } },
                entry(Str.toFloor, "arrow.down.to.line") { model.toFloor() },
                entry(Str.frame, "viewfinder") { model.frame() },
                // apart from the others
                entry(Str.delete, "trash", last: true) { model.delete() }]
    }
}
