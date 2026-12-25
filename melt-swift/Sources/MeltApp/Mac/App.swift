#if os(macOS)
// The application: one window, its menus, keys and quitting.
import AppKit
import SwiftUI
import MeltCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// A test that looks at the running app. It starts without the user's files and settings, and out of sight.
    static var rehearsal: ((AppDelegate) -> Void)?
    let model = AppModel(persistent: AppDelegate.rehearsal == nil)
    private var monitor: Any?
    private var ready = false
    private var pending: URL?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let look = AppDelegate.rehearsal { look(self); return }
        NSApp.setActivationPolicy(.regular)
        model.readRecent()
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
        let mods = e.modifierFlags.intersection([.command, .control, .option]), far = e.modifierFlags.contains(.shift)
        if !mods.isEmpty && mods != .control { return false }
        let control = mods == .control
        switch e.keyCode {
        case 49 where !control: viewport?.spaceHeld = true; NSCursor.openHand.set(); return true
        case 51, 117: return press(.delete, control: control, far: far)
        case 115: return press(.home, control: control, far: far)
        case 53: return press(.escape, control: control, far: far)
        case 123: return press(.left, control: control, far: far)
        case 124: return press(.right, control: control, far: far)
        case 125: return press(.down, control: control, far: far)
        case 126: return press(.up, control: control, far: far)
        default: return press(.letter(e.charactersIgnoringModifiers?.lowercased() ?? ""), control: control, far: far)
        }
    }
}

/// Editing commands belong to the text being typed, or to the sheet or dialog in front; otherwise to the shapes.
func edit(_ model: AppModel, _ text: String, _ shapes: () -> Void) {
    if NSApp.modalWindow == nil, model.window?.attachedSheet == nil, !(NSApp.keyWindow?.firstResponder is NSText) { shapes(); return }
    if let t = NSApp.keyWindow?.firstResponder as? NSText, let u = t.undoManager, text == "undo:" || text == "redo:" {
        if text == "undo:" { u.undo() } else { u.redo() }
        return
    }
    NSApp.sendAction(Selector((text)), to: nil, from: nil)
}

struct Melt3DApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some SwiftUI.Scene {
        Window(Str.appName, id: "main") {
            ContentView(model: delegate.model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1200, height: 800)
        .commands { MenuBar(model: delegate.model, menus: delegate.model.menus) }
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
                } else if let hint = model.hint {
                    HintPill(text: hint)
                }
                // beside the buttons on the right, also in a small window
                MeltBar(model: model).frame(maxWidth: wide ? 620 : 596)
            }
            .padding(Layout.margin)
            .animation(.easeOut(duration: 0.3), value: model.hint)
            .animation(.easeOut(duration: 0.3), value: model.exported)
            ViewButtons(model: model)
                .padding(Layout.margin).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            if model.exporting { Exporting() }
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
#endif
