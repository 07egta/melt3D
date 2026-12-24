// Right side, only while something is selected. Controls that would do nothing are left out.
import SwiftUI
import AppKit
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
    @State private var locked = false

    /// What was shown last stays while the card slides away.
    private final class Memory { var shapes = [Editor.sample] }
    @State private var memory = Memory()
    private var shapes: [Shape] {
        let now = model.editor.selectedShapes
        if !now.isEmpty { memory.shapes = now }
        return memory.shapes
    }
    private func set(_ body: (inout Shape) -> Void) { model.editor.updateSelected(body) }

    var body: some View {
        FitScroll { content }
        .frame(width: 252)
        .card()
    }

    @ViewBuilder
    private var content: some View {
        if let s = shapes.first {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 6) {
                    ShapePicture(kind: s.kind, color: s.material.color).frame(width: 34, height: 34)
                    Text(shapes.count == 1 ? Str.shown(s) : Str.selected(shapes.count)).font(Theme.title(15)).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 0)
                    IconButton(symbol: "plus.square.on.square", title: Str.duplicate) { model.duplicate() }
                    IconButton(symbol: "trash", title: Str.delete) { model.delete() }
                }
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

    private func roundLimit(_ s: Shape) -> Float {
        let h = ShapeGeometry.half(s)
        return max(min(h.x, h.y, h.z).rounded(), 2)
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
                Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                Text(title).font(Theme.text())
            }
            .foregroundStyle(on ? Theme.onInk : Theme.ink)
            .frame(maxWidth: .infinity).frame(height: 28)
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
                    Circle().fill(swift(c)).frame(width: 25, height: 25)
                        .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 1))
                        .overlay(Circle().strokeBorder(Theme.ink, lineWidth: on ? 2 : 0).padding(-4))
                        .frame(width: 34, height: 33)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(Str.color) \(i + 1)")
            }
            // the system colour well, dressed as one more swatch
            ZStack {
                Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)).frame(width: 25, height: 25)
                Circle().fill(.white).frame(width: 11, height: 11)
                ColorPicker("", selection: Binding(get: { swift(s.material.color) }, set: { color in
                    guard let n = NSColor(color).usingColorSpace(.sRGB) else { return }
                    let v = V3(Float(n.redComponent), Float(n.greenComponent), Float(n.blueComponent))
                    if len(v - s.material.color) > 0.002 { model.coalesce { set { $0.material.color = v } } }
                }), supportsOpacity: false)
                .labelsHidden()
                .opacity(0.02)
                .frame(width: 34, height: 33).clipped()
            }
            .frame(width: 34, height: 33)
            .help(Str.otherColor)
        }
    }

    /// Every shape has a width, a depth and a height; what else a kind has comes after.
    @ViewBuilder
    private func sizes(_ s: Shape) -> some View {
        HStack {
            Text(Str.scale).font(Theme.title(13)).foregroundStyle(Theme.ink)
            Spacer()
            Button { locked.toggle() } label: {
                Image(systemName: locked ? "lock.fill" : "lock.open").font(.system(size: 11, weight: .semibold)).foregroundStyle(locked ? Theme.heat : Theme.soft).frame(width: 28, height: 22)
            }
            .buttonStyle(SoftButton(radius: 7, on: locked))
            .help(Str.keepShape).accessibilityLabel(Str.keepShape)
        }
        .padding(.bottom, -5)
        let now = ShapeGeometry.half(s) * 2
        ForEach(0..<3, id: \.self) { i in
            ValueSlider(model: model, title: Str.extent(i), value: now[i], range: 1...max(100, (now[i] / 100).rounded(.up) * 100), step: 0.5, unit: "mm") { v in
                set { sh in resize(&sh, i, v) }
            }
        }
        ForEach(0..<3, id: \.self) { i in
            let name = s.kind.sizeLabels[i]
            if name == "Minor radius" || name == "Wall" {
                ValueSlider(model: model, title: Str.dimension(name), value: s.size[i], range: 0.5...max(30, s.size[i].rounded(.up)), step: 0.5, unit: "mm") { v in set { $0.size[i] = max(v, 0.1) } }
            }
        }
        ForEach(0..<4, id: \.self) { i in param(s, i) }
    }
    private func resize(_ s: inout Shape, _ i: Int, _ v: Float) {
        let old = ShapeGeometry.half(s)[i] * 2
        if old < 0.001 { return }
        let f = max(v, 0.2) / old, before = ShapeGeometry.bounds(s).lo.z
        if locked { s = ShapeGeometry.scaled(s, by: f) } else { var k = V3(repeating: 1); k[i] = f; s = ShapeGeometry.stretched(s, k) }
        // what stands on something keeps standing on it
        s.pos.z += before - ShapeGeometry.bounds(s).lo.z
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
            .toggleStyle(.switch).controlSize(.small).tint(Theme.heat)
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
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.soft).rotationEffect(.degrees(showMore ? 180 : 0))
            }
            .padding(.horizontal, 8).frame(height: 28)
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
