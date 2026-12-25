#if os(iOS)
// The iPad app: one window that lays itself out for any size, held upright, lying, or sharing the screen.
import SwiftUI
import UIKit
import MeltCore

@main
enum EntryPoint {
    static func main() {
        Str.language.tellSystem()
        MeltPadApp.main()
    }
}

struct MeltPadApp: App {
    @StateObject private var model = AppModel(persistent: PadLook.folder == nil)
    @SwiftUI.Environment(\.scenePhase) private var phase

    var body: some SwiftUI.Scene {
        WindowGroup {
            SwiftUI.Group {
                // a rehearsal puts the view into the window itself, in several sizes
                if PadLook.folder == nil { PadView(model: model) } else { Color.gray }
            }
            // a file may be what starts the app: first comes what was left, which asks before it gives way
            .onOpenURL { start(); model.open($0) }
            .task { start() }
        }
        .onChange(of: phase) { _, now in if now != .active { model.keep() } }
        .commands { MenuBar(model: model, menus: model.menus) }
    }
    private func start() {
        if model.lookedBack { return }
        if PadLook.folder != nil { model.lookedBack = true; PadLook.start(model); return }
        // somebody new, with nothing of their own yet
        if !model.resume() && !UserDefaults.standard.bool(forKey: Tour.practiced) { model.startTour() }
    }
}

struct PadView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var tour: Tour
    init(model: AppModel) { self.model = model; tour = model.tour }
    @State private var size = CGSize(width: 1180, height: 820)

    var body: some View {
        let room = Layout.room(size.width)
        NavigationStack {
            ZStack {
                Viewport(model: model).ignoresSafeArea()
                if room == .compact { compact } else { panels(room == .wide) }
                if model.exporting { Exporting() }
                TourView(model: model, tour: model.tour).ignoresSafeArea()
            }
            // between the buttons of a very narrow window only "…" would be left of it
            .navigationTitle(size.width < 500 ? "" : model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { toolbar(room) }
        }
        .tint(Theme.ink)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        // a number is tapped to put another one in its place, as a click does on a Mac
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { n in
            guard let field = n.object as? UITextField, field.keyboardType == .numbersAndPunctuation else { return }
            DispatchQueue.main.async { field.selectAll(nil) }
        }
        .sheet(isPresented: $model.showLibrary) { LibraryView(model: model).modifier(PageSheet()) }
    }

    private var chosen: Bool { !model.editor.selection.isEmpty }
    @ViewBuilder private var hint: some View { if let h = model.hint { HintPill(text: h) } }

    /// The shapes on the left, the panel of the selection on the right, the melt bar below.
    private func panels(_ wide: Bool) -> some View {
        let aboveBar = Layout.bar + 10
        return ZStack {
            HStack(alignment: .top) {
                SwiftUI.Group { if wide { Sidebar(model: model) } else { ShapeStrip(model: model, upright: true) } }.padding(.bottom, aboveBar)
                Spacer(minLength: 0)
                // always there, only out of sight: making it anew for every selection takes a visible moment
                Inspector(model: model)
                    .offset(x: chosen ? 0 : 40).opacity(chosen ? 1 : 0)
                    .disabled(!chosen).allowsHitTesting(chosen).accessibilityHidden(!chosen)
                    // lying down the melt bar ends before it, and only the buttons are below
                    .padding(.bottom, wide ? 60 : aboveBar)
            }
            // over a keyboard there may be less room than they need: then they end below its edge, not above the screen
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .animation(.snappy(duration: 0.22), value: chosen)
            VStack(spacing: 10) {
                Spacer(minLength: 0)
                hint
                HStack(alignment: .bottom, spacing: 10) {
                    Spacer(minLength: 0)
                    MeltBar(model: model)
                    Spacer(minLength: 0)
                    ViewButtons(model: model)
                }
            }
            .animation(.easeOut(duration: 0.3), value: model.hint)
        }
        .padding(Layout.margin)
    }

    /// Everything at the bottom, in reach of the thumbs.
    private var compact: some View {
        VStack(spacing: Layout.margin) {
            ViewButtons(model: model, upright: true).frame(maxWidth: .infinity, alignment: .trailing)
            Spacer(minLength: 0)
            hint
            // the tutorial needs the room for its card and the handles
            if chosen && !tour.running {
                Inspector(model: model, wide: true).frame(maxHeight: Layout.drawer(size.height), alignment: .bottom).transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                ShapeStrip(model: model, upright: false)
            }
            MeltBar(model: model, compact: true)
        }
        .padding(Layout.margin)
        .animation(.snappy(duration: 0.22), value: chosen && !tour.running)
    }

    private func tool(_ title: String, _ symbol: String, label: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if label { Label(title, systemImage: symbol).labelStyle(.titleAndIcon) } else { Label(title, systemImage: symbol).labelStyle(.iconOnly) }
        }
    }

    /// Files on the left; on the right a start, the result, and everything else in one menu.
    @ToolbarContentBuilder
    private func toolbar(_ room: Layout.Room) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Menu {
                Button(Str.new, systemImage: "plus") { model.newDocument() }
                Button(Str.open + "…", systemImage: "folder") { model.openDocument() }
                Divider()
                Button(Str.save, systemImage: "square.and.arrow.down") { model.save() }
                Button(Str.saveAs, systemImage: "square.and.arrow.down.on.square") { model.saveAs() }
            } label: { Label(Str.file, systemImage: "folder") }
            tool(Str.undo, "arrow.uturn.backward") { model.undo() }.disabled(!model.editor.canUndo)
            tool(Str.redo, "arrow.uturn.forward") { model.redo() }.disabled(!model.editor.canRedo)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            tool(Str.library, "teddybear", label: room == .wide) { model.showLibrary = true }
            Menu {
                ForEach(ExportFormat.allCases, id: \.self) { f in Button(Str.format(f)) { model.export(f) } }
            } label: {
                if room == .compact { Label(Str.export, systemImage: "cube.transparent") } else { Label(Str.export, systemImage: "cube.transparent").labelStyle(.titleAndIcon) }
            }
            Menu {
                Button(Str.tutorial, systemImage: "graduationcap") { model.startTour() }
                Button(Str.help, systemImage: "hand.draw") { model.showHelp = true }
                Picker(selection: Binding(get: { Str.language }, set: { model.setLanguage($0) })) {
                    ForEach(Language.allCases) { Text($0.name).tag($0) }
                } label: { Label(Str.languageMenu, systemImage: "globe") }
                .pickerStyle(.menu)
            } label: { Label(Str.more, systemImage: "ellipsis.circle") }
            .popover(isPresented: $model.showHelp) { HelpView() }
        }
    }
}

/// As large as the system allows for a sheet with pictures.
private struct PageSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.presentationSizing(.page) } else { content }
    }
}
#endif
