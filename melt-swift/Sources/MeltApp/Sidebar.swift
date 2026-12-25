// Left side: pictures of shapes to click or drag into the view, and the list of what is there.
import SwiftUI
import MeltCore

private let firstKinds: [Kind] = [.Sphere, .Box, .Cylinder, .Torus, .Cone, .Capsule, .Star, .Hemi, .Pyramid]
private let moreKinds: [Kind] = firstKinds + Kind.addable.filter { !firstKinds.contains($0) }

struct Sidebar: View {
    @ObservedObject var model: AppModel
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 2) {
                HStack {
                    Text(Str.addShape).font(Theme.title()).foregroundStyle(Theme.ink)
                    Spacer()
                    Button { withAnimation(.snappy(duration: 0.25)) { showAll.toggle() } } label: {
                        HStack(spacing: 3) {
                            Text(showAll ? Str.less : Str.more).font(Theme.text(11.5))
                            Image(systemName: "chevron.down").font(Theme.symbol(9, .bold)).rotationEffect(.degrees(showAll ? 180 : 0))
                        }
                        .foregroundStyle(Theme.soft).padding(.horizontal, 7).padding(.vertical, 4)
                    }
                    .buttonStyle(SoftButton(radius: 8))
                }
                .padding(.leading, 8).padding(.trailing, 2).padding(.bottom, 2)
                if showAll { ScrollView { tiles(moreKinds, scrolls: .vertical) }.frame(maxHeight: pt(330)) } else { tiles(firstKinds) }
            }
            .padding(8)
            .card()
            if !model.editor.allShapes.isEmpty { ShapeList(model: model).card() }
        }
        .frame(width: Layout.side)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func tiles(_ kinds: [Kind], scrolls: Axis? = nil) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(pt(64)), spacing: 3), count: 3), spacing: 2) {
            ForEach(kinds, id: \.self) { ShapeTile(model: model, kind: $0, name: Str.kind($0), scrolls: scrolls) }
        }
    }
}

/// The shapes in one line, down the side or along the bottom, where there is no room for the sidebar.
struct ShapeStrip: View {
    @ObservedObject var model: AppModel
    let upright: Bool
    @State private var listed = false

    var body: some View {
        let line = upright ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        line {
            // what is hidden can only be shown again from the list
            IconButton(symbol: "square.3.layers.3d", title: Str.shapes, on: listed) { listed = true }
                .disabled(model.editor.allShapes.isEmpty)
                .popover(isPresented: $listed) { ShapeList(model: model).frame(width: Layout.side + 20).frame(maxHeight: 460).presentationCompactAdaptation(.popover) }
            ScrollView(upright ? .vertical : .horizontal) {
                line { ForEach(moreKinds, id: \.self) { ShapeTile(model: model, kind: $0, name: Str.kind($0), scrolls: upright ? .vertical : .horizontal) } }
            }
            .scrollIndicators(.hidden)
        }
        .padding(upright ? .vertical : .horizontal, 6)
        .frame(width: upright ? Layout.strip : nil, height: upright ? nil : Layout.strip)
        .card()
    }
}

/// What is there, by name: to pick, hide, rename and put in order.
struct ShapeList: View {
    @ObservedObject var model: AppModel
    @State private var renaming: UUID?
    @State private var draft = ""
    @FocusState private var renameFocus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Str.shapes).font(Theme.title()).foregroundStyle(Theme.ink).padding(.leading, 8).padding(.top, 3)
            FitScroll { rows }
        }
        .padding(8)
    }
    private var rows: some View {
        VStack(alignment: .leading, spacing: 1) {
            let groups = model.editor.scene.groups
            ForEach(groups) { g in
                if (groups.count > 1 || !g.visible) && !g.shapes.isEmpty { header(g) }
                ForEach(g.shapes) { row($0).opacity(g.visible ? 1 : 0.45) }
            }
        }
    }

    private func eye(_ on: Bool, _ toggle: @escaping () -> Void) -> some View {
        Button { model.settle(); toggle() } label: {
            Image(systemName: on ? "eye" : "eye.slash").font(Theme.symbol(11.5, .medium))
                .foregroundStyle(on ? Theme.soft.opacity(0.7) : Theme.ink).frame(width: Device.touch ? 44 : 26, height: Device.touch ? 38 : 22)
        }
        .buttonStyle(SoftButton(radius: 7))
        .help(Str.hide)
        .accessibilityLabel(Str.hide)
    }

    /// The name of a group: a click takes all of it.
    private func header(_ g: MeltCore.Group) -> some View {
        HStack(spacing: 6) {
            Text(Str.shown(g)).font(Theme.text(11.5)).foregroundStyle(Theme.soft).lineLimit(1)
            Spacer(minLength: 0)
            eye(g.visible) { model.editor.toggleGroup(g.id) }
        }
        .padding(.leading, 8).padding(.trailing, 3).padding(.top, 5)
        .contentShape(Rectangle())
        .onTapGesture { model.endTyping(); model.editor.selectGroup(g.id) }
    }

    private func row(_ s: Shape) -> some View {
        let on = model.editor.selection.contains(s.id)
        return HStack(spacing: 7) {
            ShapePicture(kind: s.kind, color: s.material.color).frame(width: pt(26), height: pt(26))
            if renaming == s.id {
                TextField("", text: $draft)
                    .textFieldStyle(.plain).font(Theme.text())
                    .focused($renameFocus)
                    .onSubmit { rename(s.id) }
                    .onEscape { renaming = nil }
                    .onChange(of: renameFocus) { _, focused in if !focused { rename(s.id) } }
            } else {
                Text(Str.shown(s)).font(Theme.text()).foregroundStyle(Theme.ink).lineLimit(1)
                if s.op == .Subtract { Image(systemName: "scissors").font(Theme.symbol(10, .semibold)).foregroundStyle(Theme.heat).help(Str.cut) }
            }
            Spacer(minLength: 0)
            eye(s.visible) { model.editor.update([s.id]) { $0.visible.toggle() } }
        }
        .opacity(s.visible ? 1 : 0.5)
        .padding(.leading, 6).padding(.trailing, 3).padding(.vertical, 2)
        .background(on ? Theme.picked : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            if renaming != s.id { model.endTyping() }
            model.editor.click(s.id, extend: model.addsToSelection, part: true)
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            draft = Str.shown(s)
            renaming = s.id
            DispatchQueue.main.async { renameFocus = true }
        })
        .draggable(s.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let text = items.first, let id = UUID(uuidString: text) else { return false }
            model.editor.reorder(id, before: s.id)
            return true
        }
    }

    private func rename(_ id: UUID) {
        guard renaming == id else { return }
        renaming = nil
        let name = draft.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { model.editor.update([id]) { $0.name = name } }
    }
}

/// Click to add a shape, or pull it out of the tile and drop it where it belongs.
struct ShapeTile: View {
    let model: AppModel
    let kind: Kind
    /// Handed in, so that a new language redraws the tile.
    let name: String
    var scrolls: Axis?
    @State private var over = false
    @State private var pulling = false
    @GestureState private var held = false

    var body: some View {
        VStack(spacing: 0) {
            ShapePicture(kind: kind, color: Editor.tileColor(kind))
                .frame(width: pt(50), height: pt(46))
                .scaleEffect(over ? 1.10 : 1)
                .offset(y: over ? -2 : 0)
            Text(name).font(Theme.text(10.5)).foregroundStyle(over ? Theme.ink : Theme.soft).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(width: pt(64), height: pt(66))
        .background { if kind == .Sphere { TourSpot(tour: model.tour, spot: .tile) } }
        .background(over ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .contentShape(Rectangle())
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: over)
        .onHover { over = $0 }
        #if os(iOS)
        .overlay { TileTouch(model: model, kind: kind, scrolls: scrolls) }
        #else
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($held) { _, on, _ in on = true }
            .onChanged { g in
                if !pulling && hypot(g.translation.width, g.translation.height) < 6 { return }
                pulling = true
                model.pull(kind, to: g.location)
            }
            .onEnded { g in
                if pulling { model.endPull(keep: !model.isOverPanel(g.location)) } else { model.add(kind) }
                pulling = false
            })
        // the system took the pointer away
        .onChange(of: held) { _, on in if !on && pulling { model.endPull(keep: false); pulling = false } }
        #endif
        .help(Str.tileHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.add(kind) }
    }
}
