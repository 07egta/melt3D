// The bar at the bottom: how things melt together, and how much.
import SwiftUI
import MeltCore

struct MeltBar: View {
    @ObservedObject var model: AppModel
    /// Only the one slider, and the ways of melting in a menu.
    var compact = false
    @ObservedObject private var art = ShapeArt.shared

    private func binding(_ value: Float, _ limit: Float, _ set: @escaping (inout MeltCore.Scene, Float) -> Void) -> Binding<Double> {
        Binding(get: { Double(min(value, limit)) }, set: { v in model.editor.perform { set(&$0, Float(v)) } })
    }
    private func editing(_ on: Bool) { if on { model.settle(); model.editor.beginGesture() } else { model.editor.endGesture() } }
    private func number(_ value: Float, _ limit: Float, _ set: @escaping (inout MeltCore.Scene, Float) -> Void) -> some View {
        NumberField(value: Binding(get: { Double((value * 100).rounded() / 100) },
                                   set: { v in
                                       let x = min(max(Float(v), 0), limit)
                                       if abs(x - value) > 0.005 { model.settle(); model.editor.perform { set(&$0, x) } }
                                   }))
    }

    var body: some View {
        if compact { small } else { whole }
    }

    private func amount(_ melt: Melt) -> some View {
        MeltSlider(value: binding(melt.amount, 3) { $0.melt.amount = $1 }, range: 0...3, title: Str.melt, editing: editing)
            .background(TourSpot(tour: model.tour, spot: .melt))
    }
    private var small: some View {
        let melt = model.editor.scene.melt
        return HStack(spacing: 10) {
            Menu {
                Picker(Str.melt, selection: Binding(get: { melt.mode }, set: { m in model.settle(); model.editor.perform { $0.melt.mode = m } })) {
                    ForEach(BlendMode.allCases, id: \.self) { Text(name($0)).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                picture(melt.mode).frame(width: 64, height: 46)
            }
            .accessibilityLabel(name(melt.mode))
            Text(Str.melt).font(Theme.title(15)).foregroundStyle(Theme.ink).fixedSize()
            amount(melt)
        }
        .padding(.leading, 8).padding(.trailing, 14).frame(height: Layout.bar - 26)
        .card(24)
    }
    private var whole: some View {
        let melt = model.editor.scene.melt
        return HStack(spacing: 14) {
            HStack(spacing: 3) { ForEach(BlendMode.allCases, id: \.self) { style($0, melt.mode == $0) } }
            Rectangle().fill(Theme.track).frame(width: 1, height: pt(54))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 0) {
                GridRow {
                    Text(Str.melt).font(Theme.title(16)).foregroundStyle(Theme.ink).fixedSize()
                    amount(melt)
                    number(melt.amount, 10) { $0.melt.amount = $1 }
                }
                GridRow {
                    Text(Str.drip).font(Theme.text()).foregroundStyle(Theme.soft).fixedSize()
                    SlimSlider(value: binding(melt.drip, 20) { $0.melt.drip = $1 }, range: 0...20, title: Str.drip, editing: editing)
                        .padding(.horizontal, 7)
                    number(melt.drip, 40) { $0.melt.drip = $1 }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: Device.touch ? 700 : 620)
        .card(24)
    }

    private func name(_ mode: BlendMode) -> String { mode == .Smooth ? Str.smooth : mode == .Round ? Str.roundBlend : Str.gooey }
    @ViewBuilder
    private func picture(_ mode: BlendMode) -> some View {
        if let i = art.image(mode) { Image(platform: i).resizable().interpolation(.high).aspectRatio(contentMode: .fit) } else { Color.clear }
    }

    private func style(_ mode: BlendMode, _ on: Bool) -> some View {
        Button {
            model.settle()
            model.editor.perform { $0.melt.mode = mode }
        } label: {
            VStack(spacing: 0) {
                picture(mode).frame(width: pt(60), height: pt(40))
                Text(name(mode)).font(Theme.text(10.5)).foregroundStyle(on ? Theme.ink : Theme.soft).lineLimit(1).fixedSize()
            }
            .frame(width: pt(68), height: pt(62))
        }
        .buttonStyle(SoftButton(radius: 13, on: on))
        .accessibilityLabel(name(mode))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
