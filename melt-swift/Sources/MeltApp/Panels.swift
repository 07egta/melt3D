// Small panels, the help, and how much room the panels take.
import SwiftUI
import MeltCore
import simd

/// How much of the view the panels cover: the camera frames things in what is left.
enum Layout {
    static let margin: CGFloat = 12
    static let bar: CGFloat = pt(92)
    /// The shapes in three columns with the list below, and the panel of the selection.
    static let side: CGFloat = pt(214), inspector: CGFloat = pt(252)
    /// The shapes in one line.
    static let strip: CGFloat = pt(82)

    /// A Mac window is never narrow. An iPad may be held upright or share its screen.
    enum Room { case wide, narrow, compact }
    static func room(_ width: CGFloat) -> Room { !Device.touch || width >= 1100 ? .wide : width >= 700 ? .narrow : .compact }
    /// How tall the panel of the selection may get at the bottom of a compact view.
    static func drawer(_ height: CGFloat) -> CGFloat { (height * 0.36).rounded() }

    static func free(_ size: CGSize, inspector open: Bool, top: CGFloat, bottom: CGFloat = 0) -> CGRect {
        let room = room(size.width)
        if room == .compact {
            let low = bottom + bar + (open ? drawer(size.height) : strip) + margin * 3
            return CGRect(x: margin, y: top + margin, width: max(size.width - margin * 2, 200), height: max(size.height - top - low - margin, 160))
        }
        let left = (room == .wide ? side : strip) + margin * 2, right = open ? inspector + margin * 2 : margin * 2
        return CGRect(x: left, y: top + margin, width: max(size.width - left - right, 200), height: max(size.height - top - bottom - bar - margin * 4, 200))
    }
    /// Is this on the panel that shapes are pulled out of?
    static func overTiles(_ p: CGPoint, _ size: CGSize, bottom: CGFloat) -> Bool {
        switch room(size.width) {
        case .wide: return p.x < margin + side
        case .narrow: return p.x < margin + strip
        case .compact: return p.y > size.height - bottom - bar - strip - margin * 2
        }
    }
}

extension AppModel {
    /// A word of advice at the bottom, when there is something to say.
    var hint: String? {
        if tour.running { return nil }
        if editor.allShapes.isEmpty { return Str.hintEmpty }
        // a hole that touches nothing looks like nothing happened
        let chosen = editor.selectedShapes
        if chosen.count == 1, chosen[0].op == .Subtract {
            let box = ShapeGeometry.bounds(chosen[0])
            let touches = editor.allShapes.contains { s in
                let b = ShapeGeometry.bounds(s)
                return s.op != .Subtract && all(b.lo .< box.hi) && all(box.lo .< b.hi)
            }
            if !touches { return Str.hintCut }
        }
        return nil
    }
}

struct HintPill: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.text(13)).foregroundStyle(Theme.onInk).multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(Theme.ink.opacity(0.88), in: Capsule())
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

struct Exporting: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(Str.exporting).font(Theme.text(13)).foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 20).padding(.vertical, 14).card(18)
    }
}

/// Zoom, "show everything" and the fixed sides, for hands that do not know the gestures yet.
struct ViewButtons: View {
    @ObservedObject var model: AppModel
    var upright = false
    var body: some View {
        let line = upright ? AnyLayout(VStackLayout(spacing: 1)) : AnyLayout(HStackLayout(spacing: 1))
        line {
            if Device.touch {
                // everybody pinches, but there is no Shift key for a second shape
                IconButton(symbol: "checklist", title: Str.several, on: model.several) { model.several.toggle() }
            } else {
                IconButton(symbol: "minus.magnifyingglass", title: Str.zoomOut) { model.zoom(1.25) }
                IconButton(symbol: "plus.magnifyingglass", title: Str.zoomIn) { model.zoom(0.8) }
            }
            IconButton(symbol: "arrow.up.left.and.arrow.down.right", title: Str.showAll) { model.showAll() }
            Menu {
                ForEach(Camera.Side.allCases, id: \.self) { s in Button(Str.side(s)) { model.look(from: s) } }
            } label: {
                IconButton.face("cube")
            }
            .menuStyle(.button).buttonStyle(SoftButton(radius: 8)).menuIndicator(.hidden).fixedSize()
            .help(Str.viewFrom)
            .accessibilityLabel(Str.viewFrom)
        }
        .padding(4)
        .card(14)
    }
}

struct HelpView: View {
    var body: some View {
        if Device.touch {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { ForEach(Str.touches, id: \.title) { part($0) } }
                    .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(minWidth: 320, idealWidth: 440, maxHeight: 640)
        } else {
            let parts = Str.gestures
            HStack(alignment: .top, spacing: 34) {
                part(parts[0]).fixedSize()
                VStack(alignment: .leading, spacing: 20) { ForEach(parts.dropFirst(), id: \.title) { part($0).fixedSize() } }
            }
            .padding(24)
        }
    }
    private func part(_ p: (title: String, rows: [(String, String)])) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(p.title).font(Theme.title(14)).foregroundStyle(Theme.ink)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                ForEach(p.rows, id: \.0) { r in
                    GridRow {
                        // key symbols look right only in the system's own letters
                        Text(r.0).font(r.0.allSatisfy { !$0.isLetter || $0.isASCII } ? .system(size: Theme.letters(12), weight: .medium, design: .rounded) : Theme.text(12)).foregroundStyle(Theme.ink)
                        Text(r.1).font(Theme.text(12)).foregroundStyle(Theme.soft)
                    }
                }
            }
        }
    }
}
