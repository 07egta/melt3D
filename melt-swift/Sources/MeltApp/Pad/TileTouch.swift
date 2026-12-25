#if os(iOS)
// A finger on a tile of a list that also scrolls. Along the list it scrolls, away from it the shape comes out.
import SwiftUI
import UIKit
import MeltCore

struct TileTouch: UIViewRepresentable {
    let model: AppModel
    let kind: Kind
    /// The way the list moves, if it does.
    let scrolls: Axis?

    func makeUIView(context: Context) -> TileTouchView { TileTouchView(model: model, kind: kind) }
    func updateUIView(_ v: TileTouchView, context: Context) { v.kind = kind; v.scrolls = scrolls }
}

final class TileTouchView: UIView, UIGestureRecognizerDelegate {
    private let model: AppModel
    var kind: Kind
    var scrolls: Axis?
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(pulled))

    init(model: AppModel, kind: Kind) {
        self.model = model; self.kind = kind
        super.init(frame: .zero)
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Is a finger that went this far on its way out of the list?
    static func leaves(_ way: CGPoint, scrolls: Axis?) -> Bool {
        switch scrolls {
        case .vertical: return abs(way.x) > abs(way.y)
        case .horizontal: return abs(way.y) > abs(way.x)
        case nil: return true
        }
    }
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        g !== pan || TileTouchView.leaves(pan.translation(in: self), scrolls: scrolls)
    }
    /// The list waits until it is clear which of the two is meant.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        g === pan && other is UIPanGestureRecognizer && other.view is UIScrollView
    }

    @objc private func tapped() { model.add(kind) }
    @objc private func pulled(_ g: UIPanGestureRecognizer) {
        guard let v = model.viewport else { return }
        let p = g.location(in: v)
        switch g.state {
        case .began, .changed: model.pull(kind, to: p)
        case .ended: model.endPull(keep: !model.isOverPanel(p))
        default: model.endPull(keep: false)
        }
    }
}
#endif
