#if os(macOS)
// The 3D view under a mouse or a trackpad.
import AppKit
import SwiftUI
import MeltCore

final class ViewportView: SceneView {
    private var rightStart: CGPoint?
    private var lastPoint = CGPoint.zero
    private let words = NSTextField(labelWithString: "")

    override init(model: AppModel, renderer: Renderer) {
        super.init(model: model, renderer: renderer)
        let digits = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        words.font = digits.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 12.5) } ?? digits
        words.alignment = .center
        words.textColor = .white
        words.wantsLayer = true
        words.layer?.backgroundColor = NSColor(srgbRed: 0.12, green: 0.11, blue: 0.16, alpha: 0.92).cgColor
        words.layer?.cornerRadius = 8
        words.isHidden = true
        addSubview(words)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); redraw() }

    override func show(_ hand: Hand) {
        switch hand {
        case .arrow: NSCursor.arrow.set()
        case .pointing: NSCursor.pointingHand.set()
        case .open: NSCursor.openHand.set()
        case .closed: NSCursor.closedHand.set()
        }
    }
    override var label: String? { words.isHidden ? nil : words.stringValue }
    override func say(_ text: String, at p: CGPoint) {
        words.isHidden = text.isEmpty
        if text.isEmpty { return }
        words.stringValue = text
        words.sizeToFit()
        words.setFrameSize(NSSize(width: words.frame.width + 14, height: words.frame.height + 4))
        // below the pointer, so that the handles, which go up and to the right, stay in sight
        let x = min(p.x + 12, bounds.width - words.frame.width - 4), low = bounds.height - p.y - 22 - words.frame.height
        words.setFrameOrigin(NSPoint(x: x, y: low > 4 ? low : bounds.height - p.y + 14))
    }

    // MARK: the left button

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }
    private func modifiers(_ e: NSEvent) -> DragModifiers {
        DragModifiers(shift: e.modifierFlags.contains(.shift), snap: !e.modifierFlags.isDisjoint(with: [.control, .command]))
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        model.settle()
        finishPress()
        let p = point(e)
        if spaceHeld { beginPan(p); return }
        let part = part(at: p)
        // Control + click is the other right click, but on a handle it means whole steps
        if part == nil && e.modifierFlags.contains(.control) { showMenu(at: p) } else { beginPress(p, part: part) }
    }
    override func mouseDragged(with e: NSEvent) { movePress(point(e), modifiers(e)) }
    override func mouseUp(with e: NSEvent) {
        endPress(extend: !e.modifierFlags.isDisjoint(with: [.shift, .command]), clicks: e.clickCount)
        mouseMoved(with: e)
    }

    // MARK: the other buttons

    override func rightMouseDown(with e: NSEvent) { lastPoint = point(e); rightStart = lastPoint }
    override func rightMouseUp(with e: NSEvent) {
        if let p = rightStart { showMenu(at: p) }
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

    // a panel in front of the view takes the pointer
    override func mouseMoved(with e: NSEvent) { point(at: point(e), covered: window?.contentView?.hitTest(e.locationInWindow) !== self) }
    override func mouseExited(with e: NSEvent) { pointerLeft() }

    override func scrollWheel(with e: NSEvent) {
        // a drag keeps the camera it started with
        if isPulling { return }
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
        if isPulling { return }
        let p = point(e)
        moveCamera { $0.zoom(1 / max(1 + Float(e.magnification), 0.2), toward: p, size: bounds.size) }
    }

    // MARK: the menu of a shape

    private final class Item: NSMenuItem {
        private let run: () -> Void
        init(_ e: Entry) {
            run = e.run
            super.init(title: e.title, action: #selector(go), keyEquivalent: "")
            target = self
            image = NSImage(systemSymbolName: e.symbol, accessibilityDescription: nil)
        }
        required init(coder: NSCoder) { fatalError() }
        @objc private func go() { run() }
    }
    func menu(at p: CGPoint) -> NSMenu {
        let m = NSMenu()
        for e in entries(at: p) {
            if e.isLast { m.addItem(.separator()) }
            m.addItem(Item(e))
        }
        return m
    }
    private func showMenu(at p: CGPoint) {
        if spaceHeld { return }
        model.settle()
        dimPointer()
        menu(at: p).popUp(positioning: nil, at: NSPoint(x: p.x, y: bounds.height - p.y), in: self)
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

extension AppModel {
    /// Finishes any number being typed, so it lands on the shape it was typed for.
    func endTyping() { window?.makeFirstResponder(viewport) }
    /// Is a key held that adds to the selection?
    var addsToSelection: Bool { !NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) }
}
#endif
