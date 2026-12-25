// The 3D view: drawing on demand, and everything the pointer, trackpad and keys do in it.
import AppKit
import SwiftUI
import MetalKit
import MeltCore
import simd

final class ViewportView: MTKView, MTKViewDelegate {
    private unowned let model: AppModel
    let renderer: Renderer
    private(set) var camera = Camera()
    private var animation: Timer?
    /// Where the camera is gliding to, while it is.
    private var goal: Camera?
    private var hover: GizmoPart?
    private(set) var hovered: Set<UUID> = []
    /// "Drag to move" is shown until it has been done.
    private var movedOnce = false
    private var rightStart: CGPoint?
    private let dragLabel = NSTextField(labelWithString: "")
    var spaceHeld = false

    private enum Press {
        case none
        /// Pressed, not yet moved 3 points.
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
        let digits = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        dragLabel.font = digits.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 12.5) } ?? digits
        dragLabel.alignment = .center
        dragLabel.textColor = .white
        dragLabel.wantsLayer = true
        dragLabel.layer?.backgroundColor = NSColor(srgbRed: 0.12, green: 0.11, blue: 0.16, alpha: 0.92).cgColor
        dragLabel.layer?.cornerRadius = 8
        dragLabel.isHidden = true
        addSubview(dragLabel)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: drawing

    func redraw() { needsDisplay = true }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { redraw() }
    func draw(in view: MTKView) {
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable, let cmd = renderer.queue.makeCommandBuffer() else { return }
        let editor = model.editor
        var active = hover
        if case .drag(let s) = press { active = s.part }
        let env = shownEnv, overlay = OverlayBuilder.build(editor: editor, camera: camera, size: bounds.size, env: env, active: active)
        renderer.encode(Frame(camera: camera, size: bounds.size, env: env, overlay: overlay, selection: editor.selection, hovered: hovered), into: cmd, pass: pass)
        cmd.present(drawable)
        cmd.commit()
    }

    /// The app's own backdrop goes dark with the Mac; one that a file brings stays as it is.
    var shownEnv: MeltCore.Environment {
        var env = model.editor.scene.env
        if effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua && len(env.backdrop - Editor.daylight) < 0.01 { env.backdrop = Editor.night }
        return env
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); redraw() }
    /// The scene, the handles or the view changed under a resting pointer: what it said there may no longer be true.
    func forgetPointer() {
        guard case .none = press else { return }
        dragLabel.isHidden = true
        if hover == nil && hovered.isEmpty { return }
        hover = nil; hovered = []
        NSCursor.arrow.set()
        redraw()
    }
    /// The words beside the pointer, while there are any.
    var label: String? { dragLabel.isHidden ? nil : dragLabel.stringValue }
    var isDragging: Bool { if case .none = press { return false } else { return true } }

    // MARK: camera

    /// Glides to a new view in a quarter of a second.
    func animate(to goal: Camera) {
        animation?.invalidate()
        forgetPointer()
        self.goal = goal
        let from = camera, start = Date()
        // the short way round
        let turn = (goal.yaw - from.yaw).remainder(dividingBy: 2 * .pi)
        animation = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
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
        RunLoop.main.add(animation!, forMode: .eventTracking)
    }
    /// The part of the view that no panel covers.
    var free: CGRect { Layout.free(bounds.size, inspector: !model.editor.selection.isEmpty, top: safeAreaInsets.top) }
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
    /// Room for the box and for the shape that will be added left of it, with its handles, below the tutorial's card.
    func lookAtPractice() {
        stop()
        camera = Camera()
        var box = ShapeGeometry.bounds(model.editor.allShapes)
        box.add(V3(-58, -20, 0)); box.add(V3(34, 20, 44))
        if bounds.width >= 10 { camera = camera.framing(box, size: bounds.size, free: Layout.free(bounds.size, inspector: true, top: max(safeAreaInsets.top + 200, TourView.bottom))) }
        redraw()
    }
    private func moveCamera(_ body: (inout Camera) -> Void) {
        stop()
        body(&camera)
        redraw()
        model.tour.look()
    }

    // MARK: pointer

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }
    private func modifiers(_ e: NSEvent) -> DragModifiers {
        DragModifiers(shift: e.modifierFlags.contains(.shift), snap: !e.modifierFlags.isDisjoint(with: [.control, .command]))
    }
    private func gizmo() -> Gizmo? { Gizmo(editor: model.editor, camera: camera, size: bounds.size) }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        model.settle()
        finishPress()
        let p = point(e)
        lastPoint = p
        if spaceHeld { press = .pan; NSCursor.closedHand.set(); return }
        let part = gizmo()?.hit(p)
        // Control + click is the other right click, but on a handle it means whole steps
        if part == nil && e.modifierFlags.contains(.control) { showMenu(at: p, e); return }
        if let part {
            press = .pending(at: p, hit: nil, part: part)
        } else {
            press = .pending(at: p, hit: model.editor.pick(camera.ray(p, size: bounds.size)), part: nil)
        }
    }

    override func mouseDragged(with e: NSEvent) {
        let p = point(e)
        let dx = Float(p.x - lastPoint.x), dy = Float(p.y - lastPoint.y)
        switch press {
        case .pending(let start, let hit, let part):
            if hypot(p.x - start.x, p.y - start.y) < 3 { return }
            var session: DragSession?
            if let part {
                session = DragSession(editor: model.editor, camera: camera, size: bounds.size, start: start, mode: .part(part, shift: e.modifierFlags.contains(.shift)))
            } else if let hit {
                if !model.editor.selection.contains(hit.id) { model.editor.select(model.editor.target(hit.id)) }
                session = DragSession(editor: model.editor, camera: camera, size: bounds.size, start: start, mode: .body(grab: hit.point, primary: hit.id))
            }
            if let session {
                press = .drag(session)
                model.calmPanels = true
                hovered = []
                if part == nil { movedOnce = true }
                NSCursor.closedHand.set()
                update(session, p, e)
            } else {
                // one finger on nothing slides the view, two fingers turn it
                press = .pan
                NSCursor.closedHand.set()
                moveCamera { $0.pan(dx: Float(p.x - start.x), dy: Float(p.y - start.y), size: bounds.size) }
            }
        case .drag(let session): update(session, p, e)
        case .pan: moveCamera { $0.pan(dx: dx, dy: dy, size: bounds.size) }
        case .none: break
        }
        lastPoint = p
    }

    private func update(_ session: DragSession, _ p: CGPoint, _ e: NSEvent) {
        session.update(p, modifiers(e))
        say(session.label, at: p)
        redraw()
    }
    /// A few words beside the pointer: what it does, or the measure while dragging.
    private func say(_ text: String, at p: CGPoint) {
        dragLabel.isHidden = text.isEmpty
        if text.isEmpty { return }
        dragLabel.stringValue = text
        dragLabel.sizeToFit()
        dragLabel.setFrameSize(NSSize(width: dragLabel.frame.width + 14, height: dragLabel.frame.height + 4))
        // below the pointer, so that the handles, which go up and to the right, stay in sight
        let x = min(p.x + 12, bounds.width - dragLabel.frame.width - 4), low = bounds.height - p.y - 22 - dragLabel.frame.height
        dragLabel.setFrameOrigin(NSPoint(x: x, y: low > 4 ? low : bounds.height - p.y + 14))
    }

    override func mouseUp(with e: NSEvent) {
        if case .pending(let at, var hit, let part) = press {
            // a click on a handle does nothing; a double click still means the part below it
            if part != nil && e.clickCount == 2 { hit = model.editor.pick(camera.ray(at, size: bounds.size)) }
            let extend = !e.modifierFlags.intersection([.shift, .command]).isEmpty
            if part == nil || hit != nil { model.editor.click(hit?.id, extend: extend, part: e.clickCount == 2) }
        }
        finishPress()
        mouseMoved(with: e)
    }
    private func finishPress() {
        if case .drag(let s) = press { s.end() }
        press = .none
        if model.calmPanels { model.calmPanels = false }
        dragLabel.isHidden = true
    }
    /// Esc during a drag puts everything back.
    func cancelDrag() -> Bool {
        guard case .drag(let s) = press else { return false }
        s.cancel()
        press = .none
        model.calmPanels = false
        dragLabel.isHidden = true
        return true
    }

    override func rightMouseDown(with e: NSEvent) { lastPoint = point(e); rightStart = lastPoint }
    override func rightMouseUp(with e: NSEvent) {
        if let p = rightStart { showMenu(at: p, e) }
        rightStart = nil
    }
    override func rightMouseDragged(with e: NSEvent) {
        let p = point(e)
        if let s = rightStart, hypot(p.x - s.x, p.y - s.y) < 4 { return }
        rightStart = nil
        moveCamera { $0.orbit(dx: Float(p.x - lastPoint.x), dy: Float(p.y - lastPoint.y)) }
        lastPoint = p
    }
    override func otherMouseDown(with e: NSEvent) { lastPoint = point(e) }
    override func otherMouseDragged(with e: NSEvent) {
        let p = point(e)
        moveCamera { $0.pan(dx: Float(p.x - lastPoint.x), dy: Float(p.y - lastPoint.y), size: bounds.size) }
        lastPoint = p
    }

    override func mouseMoved(with e: NSEvent) {
        let p = point(e)
        let part = gizmo()?.hit(p)
        // a panel in front of the view takes the pointer
        let covered = window?.contentView?.hitTest(e.locationInWindow) !== self
        let under = part != nil || spaceHeld || covered ? nil : model.editor.pick(camera.ray(p, size: bounds.size))?.id
        let ids = under.map { model.editor.target($0) } ?? []
        if part != hover || ids != hovered { hover = part; hovered = ids; redraw() }
        if covered { say("", at: p); return }
        if part != nil { NSCursor.pointingHand.set() } else if spaceHeld || under != nil { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
        switch part {
        case .axis(let i): say(model.editor.tool == .size ? Str.grabStretch(i) : i == 2 ? Str.grabHeight : Str.grabAxis, at: p)
        case .plane(let i): say(i == 2 ? Str.grabFloor : Str.grabPlane, at: p)
        case .face(let k): say(Str.grabStretch(k / 2), at: p)
        case .arc: say(Str.grabTurn, at: p)
        case .middle: say(model.editor.tool == .move ? Str.grabMove : Str.grabSize, at: p)
        case nil: say(under != nil && !movedOnce ? Str.grabMove : "", at: p)
        }
    }
    override func mouseExited(with e: NSEvent) {
        if hover != nil || !hovered.isEmpty { hover = nil; hovered = []; redraw() }
        if case .none = press { dragLabel.isHidden = true }
        NSCursor.arrow.set()
    }

    // MARK: the menu of a shape

    private final class Item: NSMenuItem {
        private let run: () -> Void
        init(_ title: String, _ symbol: String, _ run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(go), keyEquivalent: "")
            target = self
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        required init(coder: NSCoder) { fatalError() }
        @objc private func go() { run() }
    }
    /// What a right click offers: for the shape under the pointer, else for the view.
    func menu(at p: CGPoint) -> NSMenu {
        let m = NSMenu(), e = model.editor, model = model
        guard let hit = e.pick(camera.ray(p, size: bounds.size)) else {
            m.addItem(Item(Str.showAll, "arrow.up.left.and.arrow.down.right") { model.showAll() })
            m.addItem(Item(Str.selectAll, "checkmark.circle") { model.selectAll() })
            if model.board.data(forType: AppModel.clip) != nil { m.addItem(Item(Str.paste, "doc.on.clipboard") { model.paste() }) }
            return m
        }
        if !e.selection.contains(hit.id) { e.select(e.target(hit.id)) }
        let cuts = e.selectedShapes.allSatisfy { $0.op == .Subtract }
        m.addItem(Item(Str.copy, "doc.on.doc") { model.copy() })
        m.addItem(Item(Str.duplicate, "plus.square.on.square") { model.duplicate() })
        m.addItem(Item(Str.mirror, "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.mirror() })
        m.addItem(Item(cuts ? Str.add : Str.cut, cuts ? "plus" : "scissors") { model.settle(); e.updateSelected { $0.op = cuts ? .Add : .Subtract } })
        m.addItem(Item(Str.toFloor, "arrow.down.to.line") { model.toFloor() })
        m.addItem(Item(Str.frame, "viewfinder") { model.frame() })
        m.addItem(.separator())
        m.addItem(Item(Str.delete, "trash") { model.delete() })
        return m
    }
    private func showMenu(at p: CGPoint, _ e: NSEvent) {
        if spaceHeld { return }
        model.settle()
        hovered = []; dragLabel.isHidden = true
        menu(at: p).popUp(positioning: nil, at: NSPoint(x: p.x, y: bounds.height - p.y), in: self)
    }

    override func scrollWheel(with e: NSEvent) {
        // a drag keeps the camera it started with
        if case .drag = press { return }
        let dx = Float(e.scrollingDeltaX), dy = Float(e.scrollingDeltaY)
        let shift = e.modifierFlags.contains(.shift)
        if e.hasPreciseScrollingDeltas {
            moveCamera { shift ? $0.pan(dx: dx, dy: dy, size: bounds.size) : $0.orbit(dx: dx, dy: dy) }
        } else if shift {
            moveCamera { $0.pan(dx: dx * 12, dy: dy * 12, size: bounds.size) }
        } else {
            let p = point(e)
            moveCamera { $0.zoom(pow(0.9, max(min(dy, 5), -5)), toward: p, size: bounds.size) }
        }
    }
    override func magnify(with e: NSEvent) {
        if case .drag = press { return }
        let p = point(e)
        moveCamera { $0.zoom(1 / max(1 + Float(e.magnification), 0.2), toward: p, size: bounds.size) }
    }
}

struct Viewport: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> NSView {
        guard let renderer = model.renderer else { return NSTextField(labelWithString: "Metal is not available") }
        let v = ViewportView(model: model, renderer: renderer)
        model.attach(v)
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) { nsView.needsDisplay = true }
}
