// The application: one window, its menus, keys and quitting.
import AppKit
import SwiftUI
import MeltCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var monitor: Any?
    private var ready = false
    private var pending: URL?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // started from a terminal nobody brings it forward; an app bundle leaves that to the system
        if Bundle.main.bundleIdentifier == nil { NSApp.activate(ignoringOtherApps: true) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
            self?.model.key(e) == true ? nil : e
        }
        DispatchQueue.main.async { [self] in
            model.offerRecovery()
            ready = true
            if let pending { model.open(pending); self.pending = nil }
            // somebody new, with nothing of their own open yet
            if !UserDefaults.standard.bool(forKey: Tour.practiced) && model.url == nil && !model.isEdited { model.startTour() }
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let u = urls.first else { return }
        if ready { model.open(u) } else { pending = u }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !model.confirmDiscard() { return .terminateCancel }
        model.clearRecovery()
        return .terminateNow
    }
}

extension AppModel {
    /// Single-key shortcuts. Returns true when the key was used.
    func key(_ e: NSEvent) -> Bool {
        guard let window, e.window === window, window.attachedSheet == nil else { return false }
        if e.keyCode == 49 && e.type == .keyUp { viewport?.spaceHeld = false; NSCursor.arrow.set(); return false }
        // typing belongs to the text field
        if e.type != .keyDown || window.firstResponder is NSText { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if mods == .command {
            if e.charactersIgnoringModifiers?.lowercased() == "a" { selectAll(); return true }
            return false
        }
        if !mods.isEmpty { return false }
        let far: Float = e.modifierFlags.contains(.shift) ? 10 : 1
        switch e.keyCode {
        case 49: viewport?.spaceHeld = true; NSCursor.openHand.set()
        case 51, 117: delete()
        case 53: if viewport?.cancelDrag() == true { break } else if tour.running { endTour() } else { editor.select([]) }
        case 123: nudge(-far, 0)
        case 124: nudge(far, 0)
        case 125: nudge(0, -far)
        case 126: nudge(0, far)
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "f": frame()
            case "h": hide()
            case "+", "=", ";": zoom(0.8)
            case "-": zoom(1.25)
            case "0": showAll()
            case let k?: if let t = GizmoTool(rawValue: k) { tool = t } else { return false }
            default: return false
            }
        }
        return true
    }
}

/// Hands a command to the text field being typed in, if there is one.
private func textTakes(_ action: String) -> Bool {
    guard let t = NSApp.keyWindow?.firstResponder as? NSText else { return false }
    if action == "undo" { t.undoManager?.undo() } else { t.undoManager?.redo() }
    return true
}

struct Melt3DApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some SwiftUI.Scene {
        Window(Str.appName, id: "main") {
            ContentView(model: delegate.model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            let model = delegate.model
            CommandGroup(replacing: .newItem) {
                Button(Str.new) { model.newDocument() }.keyboardShortcut("n")
                Button(Str.open + "…") { model.openDocument() }.keyboardShortcut("o")
                Button(Str.library + "…") { model.showLibrary = true }
            }
            CommandGroup(replacing: .saveItem) {
                Button(Str.close) { NSApp.terminate(nil) }.keyboardShortcut("w")
                Button(Str.save) { model.save() }.keyboardShortcut("s")
                Button(Str.saveAs) { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Menu(Str.export) {
                    ForEach(ExportFormat.allCases, id: \.self) { f in
                        Button(f.rawValue.uppercased() + "…") { model.export(f) }
                    }
                }
                Button(Str.export + " STL…") { model.export(.stl) }.keyboardShortcut("e")
            }
            CommandGroup(replacing: .undoRedo) {
                Button(Str.undo) { if !textTakes("undo") { model.undo() } }.keyboardShortcut("z")
                Button(Str.redo) { if !textTakes("redo") { model.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandMenu(Str.shapeMenu) {
                Button(Str.duplicate) { model.duplicate() }.keyboardShortcut("d")
                Button(Str.delete) { model.delete() }
                Button(Str.hide + "  (H)") { model.hide() }
                Button(Str.toFloor) { model.toFloor() }
                Button(Str.frame + "  (F)") { model.frame() }
                Divider()
                Button(Str.selectAll) { model.selectAll() }
                Divider()
                Picker(Str.handles, selection: Binding(get: { model.tool }, set: { model.tool = $0 })) {
                    ForEach(GizmoTool.allCases, id: \.self) { t in Text(Str.tool(t) + "  (\(t.rawValue.uppercased()))").tag(t) }
                }
            }
            CommandGroup(replacing: .help) {
                Button(Str.tutorial) { model.startTour() }
                Button(Str.help) { model.showHelp = true }
                Menu(Str.languageMenu) { ForEach(Language.allCases) { l in Button(l.name) { model.setLanguage(l) } } }
            }
        }
    }
}

/// Finds the window behind the SwiftUI views.
struct WindowReader: NSViewRepresentable {
    let model: AppModel
    final class Probe: NSView {
        var found: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() { if let window { found?(window) } }
    }
    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.found = { [model] w in
            model.window = w
            // one window: closing it quits, after asking about unsaved work
            let close = w.standardWindowButton(.closeButton)
            close?.target = NSApp
            close?.action = #selector(NSApplication.terminate(_:))
        }
        return v
    }
    func updateNSView(_ v: Probe, context: Context) {
        v.window?.isDocumentEdited = model.isEdited
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var wide = true

    var body: some View {
        ZStack {
            Viewport(model: model).ignoresSafeArea()
            HStack(alignment: .top) {
                Sidebar(model: model)
                Spacer(minLength: 0)
                // always there, only out of sight: making it anew for every selection takes a visible moment
                let away = model.editor.selection.isEmpty
                Inspector(model: model)
                    .offset(x: away ? 40 : 0).opacity(away ? 0 : 1)
                    .disabled(away).allowsHitTesting(!away).accessibilityHidden(away)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 8)
            .padding(.bottom, Layout.bar + 10)
            .padding(Layout.margin)
            .animation(.snappy(duration: 0.22), value: model.editor.selection.isEmpty)
            VStack(spacing: 10) {
                Spacer(minLength: 0)
                if let file = model.exported {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(.sRGB, red: 0.45, green: 0.86, blue: 0.55))
                        Text(Str.wrote(file.lastPathComponent)).font(Theme.text(13)).foregroundStyle(Theme.onInk).lineLimit(1)
                        Button(Str.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                            .buttonStyle(.plain).font(Theme.text(13)).foregroundStyle(Color(.sRGB, red: 1, green: 0.72, blue: 0.30))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Theme.ink.opacity(0.92), in: Capsule())
                    .transition(.opacity)
                } else if let hint {
                    Text(hint)
                        .font(Theme.text(13)).foregroundStyle(Theme.onInk)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Theme.ink.opacity(0.88), in: Capsule())
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                MeltBar(model: model)
            }
            .padding(Layout.margin)
            .animation(.easeOut(duration: 0.3), value: hint)
            .animation(.easeOut(duration: 0.3), value: model.exported)
            ViewButtons(model: model)
                .padding(Layout.margin).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            if model.exporting {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(Str.exporting).font(Theme.text(13)).foregroundStyle(Theme.ink)
                }
                .padding(.horizontal, 20).padding(.vertical, 14).card(18)
            }
            TourView(model: model, tour: model.tour).ignoresSafeArea()
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > 1080 } action: { wide = $0 }
        .background(WindowReader(model: model))
        .navigationTitle(model.title)
        .toolbar { toolbar }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .sheet(isPresented: $model.showLibrary) { LibraryView(model: model) }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first(where: { $0.pathExtension.lowercased() == "meltcad" }) else { return false }
            // finish the drop before an alert can appear
            DispatchQueue.main.async { model.open(u) }
            return true
        }
    }

    private var hint: String? {
        if model.tour.running { return nil }
        if model.editor.allShapes.isEmpty { return Str.hintEmpty }
        // a hole that touches nothing looks like nothing happened
        let chosen = model.editor.selectedShapes
        if chosen.count == 1, chosen[0].op == .Subtract {
            let box = ShapeGeometry.bounds(chosen[0])
            let touches = model.editor.allShapes.contains { s in
                let b = ShapeGeometry.bounds(s)
                return s.op != .Subtract && all(b.lo .< box.hi) && all(box.lo .< b.hi)
            }
            if !touches { return Str.hintCut }
        }
        return nil
    }

    private func tool(_ title: String, _ symbol: String, label: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if label { Label(title, systemImage: symbol).labelStyle(.titleAndIcon) } else { Label(title, systemImage: symbol).labelStyle(.iconOnly) }
        }
        .help(title)
    }

    /// In the order of the work: files, a start, the result; then help.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            tool(Str.undo, "arrow.uturn.backward") { model.undo() }.disabled(!model.editor.canUndo)
            tool(Str.redo, "arrow.uturn.forward") { model.redo() }.disabled(!model.editor.canRedo)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            tool(Str.new, "plus") { model.newDocument() }
            tool(Str.open, "folder") { model.openDocument() }
            tool(Str.save, "square.and.arrow.down") { model.save() }
        }
        ToolbarItem(placement: .primaryAction) {
            tool(Str.library, "teddybear", label: wide) { model.showLibrary = true }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ForEach(ExportFormat.allCases, id: \.self) { f in
                    Button(Str.format(f)) { model.export(f) }
                }
            } label: {
                Label(Str.export, systemImage: "cube.transparent").labelStyle(.titleAndIcon)
            }
            .help(Str.export)
        }
        ToolbarItem(placement: .primaryAction) {
            tool(Str.tutorial, "graduationcap", label: wide) { model.startTour() }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker(Str.languageMenu, selection: Binding(get: { Str.language }, set: { model.setLanguage($0) })) {
                    ForEach(Language.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                if wide { Label(Str.language.name, systemImage: "globe").labelStyle(.titleAndIcon) } else { Label(Str.languageMenu, systemImage: "globe").labelStyle(.iconOnly) }
            }
            .help(Str.languageMenu)
        }
        ToolbarItem(placement: .primaryAction) {
            tool(Str.help, "computermouse") { model.showHelp.toggle() }
                .popover(isPresented: $model.showHelp) { HelpView() }
        }
    }
}

/// Zoom and "show everything", for hands that do not know the gestures yet.
private struct ViewButtons: View {
    let model: AppModel
    var body: some View {
        HStack(spacing: 1) {
            IconButton(symbol: "minus.magnifyingglass", title: Str.zoomOut) { model.zoom(1.25) }
            IconButton(symbol: "plus.magnifyingglass", title: Str.zoomIn) { model.zoom(0.8) }
            IconButton(symbol: "arrow.up.left.and.arrow.down.right", title: Str.showAll) { model.showAll() }
        }
        .padding(4)
        .card(14)
    }
}

/// How much of the view the panels cover: the camera frames things in what is left.
enum Layout {
    static let margin: CGFloat = 12
    static let bar: CGFloat = 92
    static func free(_ size: CGSize, inspector: Bool, top: CGFloat) -> CGRect {
        let left: CGFloat = 214 + margin * 2, right: CGFloat = inspector ? 252 + margin * 2 : margin * 2
        return CGRect(x: left, y: top + margin, width: max(size.width - left - right, 200), height: max(size.height - top - bar - margin * 4, 200))
    }
}

struct HelpView: View {
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
            ForEach(Str.gestures, id: \.0) { g in
                GridRow {
                    Text(g.0).font(Theme.text(12)).foregroundStyle(Theme.ink)
                    Text(g.1).font(Theme.text(12)).foregroundStyle(Theme.soft)
                }
            }
        }
        .padding(20)
    }
}
