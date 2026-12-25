// Right side, only while something is selected. Controls that would do nothing are left out.
import SwiftUI
import MeltCore
import simd

/// A name, a number that can be typed, and a slider below. One slide is one undo step.
struct ValueSlider: View {
    let model: AppModel
    let title: String
    let value: Float
    let range: ClosedRange<Float>
    var step: Float = 0
    var unit = ""
    let set: (Float) -> Void

    private var binding: Binding<Double> {
        Binding(get: { Double(min(max(value, range.lowerBound), range.upperBound)) },
                set: { v in
                    var x = Float(v)
                    if step > 0 { x = (x / step).rounded() * step }
                    if x != value { set(x) }
                })
    }
    private var typed: Binding<Double> {
        // typed numbers may go beyond the slider, within what a file accepts
        Binding(get: { Double((value * 100).rounded() / 100) },
                set: { v in
                    let x = min(max(Float(v), min(range.lowerBound, 0)), 2000)
                    if abs(x - value) > 0.005 { model.settle(); set(x) }
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(title).font(Theme.text()).foregroundStyle(Theme.soft).lineLimit(1)
                Spacer(minLength: 4)
                NumberField(value: typed)
                if !unit.isEmpty { Text(unit).font(Theme.digits(10.5)).foregroundStyle(Theme.soft) }
            }
            SlimSlider(value: binding, range: Double(range.lowerBound)...Double(range.upperBound), title: title) { on in
                if on { model.settle(); model.editor.beginGesture() } else { model.editor.endGesture() }
            }
        }
    }
}

struct Inspector: View {
    @ObservedObject var model: AppModel
    @State private var showMore = false

    /// What was shown last stays while the card slides away.
    private final class Memory { var shapes = [Editor.sample] }
    @State private var memory = Memory()
    private var shapes: [Shape] {
        let now = model.editor.selectedShapes
        if !now.isEmpty { memory.shapes = now }
        return memory.shapes
    }
    private func set(_ body: (inout Shape) -> Void) { model.editor.updateSelected(body) }

    /// Set where it lies at the bottom and may be as wide as there is room.
    var wide = false

    var body: some View {
        FitScroll { content }
        .frame(minWidth: wide ? 0 : Layout.inspector, maxWidth: wide ? 480 : Layout.inspector)
        .card()
    }

    @ViewBuilder
    private var content: some View {
        if let s = shapes.first {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 6) {
                    ShapePicture(kind: s.kind, color: s.material.color).frame(width: 34, height: 34)
                    Text(title(s)).font(Theme.title(15)).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    IconButton(symbol: "plus.square.on.square", title: Str.duplicate) { model.duplicate() }
                    IconButton(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", title: Str.mirror) { model.mirror() }
                    IconButton(symbol: "trash", title: Str.delete) { model.delete() }
                }
                if Device.touch { handles }
                opSwitch
                colors(s)
                Rectangle().fill(Theme.track).frame(height: 1).padding(.vertical, 1)
                if shapes.count == 1 { sizes(s) }
                ValueSlider(model: model, title: Str.meltThis, value: s.blend, range: 0...30, unit: "mm") { v in set { $0.blend = v } }
                if shapes.allSatisfy({ $0.kind.canRound }) {
                    ValueSlider(model: model, title: Str.roundEdges, value: s.round, range: 0...roundLimit(s), unit: "mm") { v in set { $0.round = v } }
                }
                more(s)
            }
            .padding(14)
        }
    }

    private func title(_ s: Shape) -> String {
        if shapes.count == 1 { return Str.shown(s) }
        return model.editor.chosenModel.map { Str.shown($0) } ?? Str.selected(shapes.count)
    }
    private func roundLimit(_ s: Shape) -> Float {
        let h = ShapeGeometry.half(s)
        return max(min(h.x, h.y, h.z).rounded(), 2)
    }

    /// Which handles are shown: on the Mac that is a key.
    private var handles: some View {
        HStack(spacing: 2) {
            ForEach([GizmoTool.all, .move, .turn, .size], id: \.self) { t in
                let on = model.tool == t
                Button { model.tool = t } label: {
                    Image(systemName: t == .all ? "move.3d" : t == .move ? "arrow.up.and.down.and.arrow.left.and.right" : t == .turn ? "rotate.3d" : "scale.3d")
                        .font(Theme.symbol(13.5, .medium)).foregroundStyle(on ? Theme.onInk : Theme.ink)
                        .frame(maxWidth: .infinity).frame(height: pt(28))
                        .background(on ? Theme.ink : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Str.handles + ": " + Str.tool(t))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var opSwitch: some View {
        HStack(spacing: 2) {
            opButton(Str.add, "plus", .Add)
            opButton(Str.cut, "scissors", .Subtract)
        }
        .padding(3)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    private func opButton(_ title: String, _ symbol: String, _ op: Op) -> some View {
        let on = shapes.allSatisfy { $0.op == op }
        return Button {
            model.settle()
            set { $0.op = op }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(Theme.symbol(11, .bold))
                Text(title).font(Theme.text())
            }
            .foregroundStyle(on ? Theme.onInk : Theme.ink)
            .frame(maxWidth: .infinity).frame(height: pt(28))
            .background(on ? Theme.ink : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func swift(_ c: V3) -> Color { Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z)) }

    private func colors(_ s: Shape) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 6), spacing: 7) {
            ForEach(Array(Editor.palette.enumerated()), id: \.offset) { i, c in
                let on = shapes.allSatisfy { len(c - $0.material.color) < 0.02 }
                Button {
                    model.settle()
                    set { $0.material.color = c }
                } label: {
                    Circle().fill(swift(c)).frame(width: pt(25), height: pt(25))
                        .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 1))
                        .overlay(Circle().strokeBorder(Theme.ink, lineWidth: on ? 2 : 0).padding(-4))
                        .frame(width: pt(34), height: pt(33))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(Str.color) \(i + 1)")
            }
            // the system colour well, dressed as one more swatch
            ZStack {
                Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)).frame(width: pt(25), height: pt(25))
                Circle().fill(.white).frame(width: pt(11), height: pt(11))
                ColorPicker("", selection: Binding(get: { swift(s.material.color) }, set: { color in
                    if let v = color.rgb, len(v - s.material.color) > 0.002 { model.coalesce { set { $0.material.color = v } } }
                }), supportsOpacity: false)
                .labelsHidden()
                .opacity(0.02)
                .frame(width: pt(34), height: pt(33)).clipped()
            }
            .frame(width: pt(34), height: pt(33))
            .help(Str.otherColor)
        }
    }

    /// What only some kinds have. Width, depth and height are pulled on the shape itself.
    @ViewBuilder
    private func sizes(_ s: Shape) -> some View {
        ForEach(0..<3, id: \.self) { i in
            let name = s.kind.sizeLabels[i]
            if name == "Minor radius" || name == "Wall" {
                ValueSlider(model: model, title: Str.dimension(name), value: s.size[i], range: 0.5...max(30, s.size[i].rounded(.up)), step: 0.5, unit: "mm") { v in set { $0.size[i] = max(v, 0.1) } }
            }
        }
        ForEach(0..<4, id: \.self) { i in param(s, i) }
    }

    @ViewBuilder
    private func param(_ s: Shape, _ i: Int) -> some View {
        let name = s.kind.paramLabels[i]
        if name.isEmpty {
            EmptyView()
        } else if name == "Closed" || name == "Flat ends" {
            Toggle(isOn: Binding(get: { s.params[i] > 0.5 }, set: { on in model.settle(); set { $0.params[i] = on ? 1 : 0 } })) {
                HStack { Text(Str.dimension(name)).font(Theme.text()).foregroundStyle(Theme.soft); Spacer() }
            }
            .toggleStyle(.switch).controlSize(Device.touch ? .regular : .small).tint(Theme.heat)
        } else {
            let (range, step): (ClosedRange<Float>, Float) =
                name == "Sides" || name == "Points" ? (3...12, 1) : name == "Inner ratio" ? (0.1...0.9, 0.01)
                : name == "Angle" ? (10...360, 1) : name == "Smoothness" ? (0...1, 0.01) : (0.25...3, 0.05)
            ValueSlider(model: model, title: Str.dimension(name), value: s.params[i], range: range, step: step) { v in set { $0.params[i] = v } }
        }
    }

    @ViewBuilder
    private func more(_ s: Shape) -> some View {
        Button { showMore.toggle() } label: {
            HStack {
                Text(Str.details).font(Theme.text()).foregroundStyle(Theme.ink)
                Spacer()
                Image(systemName: "chevron.down").font(Theme.symbol(10, .bold)).foregroundStyle(Theme.soft).rotationEffect(.degrees(showMore ? 180 : 0))
            }
            .padding(.horizontal, 8).frame(height: Device.touch ? 42 : 28)
        }
        .buttonStyle(SoftButton(radius: 9))
        .padding(.horizontal, -8)
        if showMore {
            ValueSlider(model: model, title: Str.gloss, value: 1 - s.material.roughness, range: 0...1) { v in set { $0.material.roughness = min(max(1 - v, 0), 1) } }
            if shapes.allSatisfy({ ![.Mesh, .Tube].contains($0.kind) }) {
                ValueSlider(model: model, title: Str.hollow, value: s.shell, range: 0...10, step: 0.1, unit: "mm") { v in set { $0.shell = v } }
            }
            if shapes.count == 1 {
                triple(Str.position + " (mm)", s.pos) { i, v in set { $0.pos[i] = v } }
                triple(Str.turn + " (°)", s.rot) { i, v in set { $0.rot[i] = v } }
            }
        }
    }
    private func triple(_ title: String, _ value: V3, _ write: @escaping (Int, Float) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.text()).foregroundStyle(Theme.soft)
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { i in
                    HStack(spacing: 0) {
                        Text(["X", "Y", "Z"][i]).font(Theme.digits(11)).foregroundStyle([Color(.sRGB, red: 0.94, green: 0.27, blue: 0.33), Color(.sRGB, red: 0.22, green: 0.70, blue: 0.38), Color(.sRGB, red: 0.22, green: 0.47, blue: 0.98)][i])
                        NumberField(value: Binding(get: { Double((value[i] * 100).rounded() / 100) },
                                                   set: { v in if abs(Float(v) - value[i]) > 0.005 { model.settle(); write(i, Float(v)) } }), width: 54)
                    }
                    .padding(.leading, 7)
                    .background(Theme.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }
}
