#if os(iOS)
// The 3D view under fingers, a pencil, or a trackpad and keyboard at the iPad.
import SwiftUI
import UIKit
import MeltCore

final class ViewportView: SceneView, UIEditMenuInteractionDelegate {
    private(set) lazy var fingers = Fingers(self)
    private lazy var menus = UIEditMenuInteraction(delegate: self)
    /// The numbers that Fingers knows the touches by.
    private var numbers: [ObjectIdentifier: Int] = [:]
    private var count = 0
    private let words = UILabel()
    private var lastScroll = CGPoint.zero, lastPinch: CGFloat = 1

    override init(model: AppModel, renderer: Renderer) {
        super.init(model: model, renderer: renderer)
        isMultipleTouchEnabled = true
        let digits = UIFont.monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        words.font = digits.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 17) } ?? digits
        words.textAlignment = .center
        words.textColor = .white
        words.backgroundColor = UIColor(red: 0.12, green: 0.11, blue: 0.16, alpha: 0.92)
        words.layer.cornerRadius = 11
        words.layer.masksToBounds = true
        words.isHidden = true
        addSubview(words)
        addInteraction(menus)
        fingers.onHold = { [weak self] p in self?.showMenu(at: p) }
        fingers.adds = { [weak model] in model?.several ?? false }
        for (what, kind) in [(#selector(scroll), UIScrollTypeMask.continuous), (#selector(wheel), .discrete)] {
            let g = UIPanGestureRecognizer(target: self, action: what)
            g.allowedScrollTypesMask = kind
            // only the trackpad and the wheel: touches come to the view itself
            g.allowedTouchTypes = []
            addGestureRecognizer(g)
        }
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch))
        pinch.allowedTouchTypes = []
        addGestureRecognizer(pinch)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: ViewportView, _: UITraitCollection) in v.redraw() }
        isAccessibilityElement = true
        accessibilityLabel = Str.appName
    }
    required init(coder: NSCoder) { fatalError() }

    override var isDark: Bool { traitCollection.userInterfaceStyle == .dark }
    private var width: CGFloat = 0
    /// Turned, or given another part of the screen: what was in sight stays in sight.
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width == width { return }
        let first = width == 0
        width = bounds.width
        if !first && !isPulling { DispatchQueue.main.async { [weak self] in self?.frameShapes(everything: true) } }
    }

    override var label: String? { words.isHidden ? nil : words.text }
    override func say(_ text: String, at p: CGPoint) {
        words.isHidden = text.isEmpty
        if text.isEmpty { return }
        words.text = text
        let s = words.sizeThatFits(bounds.size), size = CGSize(width: s.width + 22, height: s.height + 10)
        // above the finger, where the hand does not cover it
        let x = min(max(p.x - size.width / 2, 6), bounds.width - size.width - 6), y = p.y - 62 - size.height
        words.frame = CGRect(origin: CGPoint(x: x, y: y > safeAreaInsets.top ? y : p.y + 62), size: size)
    }

    // MARK: touches

    private func points(_ touches: Set<UITouch>) -> [Int: CGPoint] {
        Dictionary(uniqueKeysWithValues: touches.compactMap { t in numbers[ObjectIdentifier(t)].map { ($0, t.location(in: self)) } })
    }
    override func touchesBegan(_ touches: Set<UITouch>, with e: UIEvent?) {
        if e?.buttonMask.contains(.secondary) == true, let t = touches.first { showMenu(at: t.location(in: self)); return }
        for t in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            count += 1
            numbers[ObjectIdentifier(t)] = count
            fingers.down(count, t.location(in: self), fine: t.type != .direct, taps: t.tapCount)
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with e: UIEvent?) { fingers.move(points(touches)) }
    override func touchesEnded(_ touches: Set<UITouch>, with e: UIEvent?) {
        for t in touches { if let n = numbers.removeValue(forKey: ObjectIdentifier(t)) { fingers.up(n) } }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with e: UIEvent?) { numbers = [:]; fingers.cancel() }

    // MARK: a trackpad or a mouse

    @objc private func scroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        if g.state == .began { lastScroll = .zero }
        let dx = Float(t.x - lastScroll.x), dy = Float(t.y - lastScroll.y)
        lastScroll = t
        if isPulling || g.state == .ended || g.state == .cancelled { return }
        moveCamera { g.modifierFlags.contains(.shift) ? $0.pan(dx: dx, dy: dy, size: bounds.size) : $0.orbit(dx: dx, dy: dy) }
    }
    @objc private func wheel(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        if g.state == .began { lastScroll = .zero }
        let dy = Float(t.y - lastScroll.y)
        lastScroll = t
        if isPulling || dy == 0 { return }
        moveCamera { $0.zoom(pow(0.9, max(min(dy / 10, 5), -5)), toward: g.location(in: self), size: bounds.size) }
    }
    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        if g.state == .began { lastPinch = 1 }
        let f = Float(lastPinch / max(g.scale, 0.01))
        lastPinch = max(g.scale, 0.01)
        if isPulling || !f.isFinite { return }
        moveCamera { $0.zoom(f, toward: g.location(in: self), size: bounds.size) }
    }
    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        if g.state == .began || g.state == .changed { if !isDragging { point(at: g.location(in: self), covered: false) } } else { pointerLeft() }
    }

    // MARK: keys

    override var canBecomeFirstResponder: Bool { true }
    override func pressesBegan(_ presses: Set<UIPress>, with e: UIPressesEvent?) {
        let used = presses.contains { p in
            guard let k = p.key, k.modifierFlags.isDisjoint(with: [.command, .alternate]) else { return false }
            let control = k.modifierFlags.contains(.control), far = k.modifierFlags.contains(.shift)
            let key: Key
            switch k.keyCode {
            case .keyboardLeftArrow: key = .left
            case .keyboardRightArrow: key = .right
            case .keyboardUpArrow: key = .up
            case .keyboardDownArrow: key = .down
            case .keyboardDeleteOrBackspace, .keyboardDeleteForward: key = .delete
            case .keyboardHome: key = .home
            case .keyboardEscape: key = .escape
            default: key = .letter(k.charactersIgnoringModifiers.lowercased())
            }
            return model.press(key, control: control, far: far)
        }
        if !used { super.pressesBegan(presses, with: e) }
    }

    // MARK: the menu of a shape

    private var offered: [Entry] = []
    private func showMenu(at p: CGPoint) {
        model.settle()
        dimPointer()
        offered = entries(at: p)
        menus.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: p))
    }
    func editMenuInteraction(_ i: UIEditMenuInteraction, menuFor c: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        UIMenu(children: offered.map { e in
            UIAction(title: e.title, image: UIImage(systemName: e.symbol), attributes: e.isLast ? .destructive : []) { _ in e.run() }
        })
    }
}

struct Viewport: UIViewRepresentable {
    let model: AppModel
    func makeUIView(context: Context) -> UIView {
        guard let renderer = model.renderer else { let l = UILabel(); l.text = "Metal is not available"; return l }
        let v = ViewportView(model: model, renderer: renderer)
        model.attach(v)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { v.setNeedsDisplay() }
}

extension AppModel {
    /// Finishes any number being typed, so it lands on the shape it was typed for.
    func endTyping() {
        viewport?.window?.endEditing(true)
        viewport?.becomeFirstResponder()
    }
    var addsToSelection: Bool { several }
}
#endif
