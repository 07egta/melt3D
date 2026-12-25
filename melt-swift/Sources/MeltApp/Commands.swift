// What keys and menus do, on the Mac and with a keyboard at the iPad.
import SwiftUI
import MeltCore

enum Key: Equatable { case left, right, up, down, delete, home, escape, letter(String) }

extension AppModel {
    /// Single-key shortcuts. Returns true when the key was used. `far` is Shift.
    func press(_ key: Key, control: Bool, far: Bool) -> Bool {
        // the views on the number keys, as in the original: with Control from the other side
        switch key {
        case .letter("1"): look(from: control ? .back : .front); return true
        case .letter("3"): look(from: control ? .left : .right); return true
        default: if control { return false }
        }
        let step: Float = far ? 10 : 1
        switch key {
        case .delete: delete()
        case .home: look(from: .start)
        case .escape: if viewport?.cancelDrag() == true { break } else if tour.running { endTour() } else { editor.select([]) }
        case .left: nudge(-step, 0)
        case .right: nudge(step, 0)
        case .down: nudge(0, -step)
        case .up: nudge(0, step)
        case .letter("7"): look(from: .top)
        case .letter("f"): frame()
        case .letter("h"): hide()
        case .letter("+"), .letter("="), .letter(";"): zoom(0.8)
        case .letter("-"): zoom(1.25)
        case .letter("0"): showAll()
        case .letter(let k): if let t = GizmoTool(rawValue: k) { tool = t } else { return false }
        }
        return true
    }
}

struct MenuBar: Commands {
    let model: AppModel
    @ObservedObject var menus: MenuState

    var body: some Commands {
        let chosen = menus.shown.chosen
        CommandGroup(replacing: .newItem) {
            Button(Str.new) { model.newDocument() }.keyboardShortcut("n")
            Button(Str.open + "…") { model.openDocument() }.keyboardShortcut("o")
            #if os(macOS)
            Menu(Str.openRecent) {
                ForEach(menus.shown.recent, id: \.self) { u in Button(u.deletingPathExtension().lastPathComponent) { model.open(u) } }
                Divider()
                Button(Str.clearRecent) { model.clearRecent() }
            }
            .disabled(menus.shown.recent.isEmpty)
            #endif
            Button(Str.library + "…") { model.showLibrary = true }.keyboardShortcut("l")
        }
        CommandGroup(replacing: .saveItem) {
            #if os(macOS)
            Button(Str.close) { NSApp.terminate(nil) }.keyboardShortcut("w")
            #endif
            Button(Str.save) { model.save() }.keyboardShortcut("s")
            Button(Str.saveAs) { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
            Menu(Str.export) {
                ForEach(ExportFormat.allCases, id: \.self) { f in Button(Str.format(f) + "…") { model.export(f) } }
            }
            Button(Str.export + " STL…") { model.export(.stl) }.keyboardShortcut("e")
        }
        CommandGroup(replacing: .undoRedo) {
            Button(Str.undo) { edit(model, "undo:") { model.undo() } }.keyboardShortcut("z")
            Button(Str.redo) { edit(model, "redo:") { model.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        // these stay enabled: a text field may want them
        CommandGroup(replacing: .pasteboard) {
            Button(Str.takeOut) { edit(model, "cut:") { model.cut() } }.keyboardShortcut("x")
            Button(Str.copy) { edit(model, "copy:") { model.copy() } }.keyboardShortcut("c")
            Button(Str.paste) { edit(model, "paste:") { model.paste() } }.keyboardShortcut("v")
            Button(Str.selectAll) { edit(model, "selectAll:") { model.selectAll() } }.keyboardShortcut("a")
        }
        CommandMenu(Str.shapeMenu) {
            SwiftUI.Group {
                Button(Str.duplicate) { model.duplicate() }.keyboardShortcut("d")
                Button(Str.mirror) { model.mirror() }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button(Str.delete) { model.delete() }
                Button(Str.hide + "  (H)") { model.hide() }
                Button(Str.toFloor) { model.toFloor() }
            }
            .disabled(!chosen)
            Divider()
            Picker(Str.handles, selection: Binding(get: { menus.shown.tool }, set: { model.tool = $0 })) {
                ForEach(GizmoTool.allCases, id: \.self) { t in Text(Str.tool(t) + "  (\(t.rawValue.uppercased()))").tag(t) }
            }
        }
        CommandGroup(before: .toolbar) {
            Button(Str.showAll + "  (0)") { model.showAll() }.disabled(!menus.shown.shapes)
            Button(Str.frame + "  (F)") { model.frame() }.disabled(!chosen)
            Divider()
            ForEach(Camera.Side.allCases, id: \.self) { s in
                Button(Str.side(s) + (s == .front ? "  (1)" : s == .right ? "  (3)" : s == .top ? "  (7)" : "")) { model.look(from: s) }
            }
            Divider()
        }
        CommandGroup(replacing: .help) {
            Button(Str.tutorial) { model.startTour() }
            Button(Str.help) { model.showHelp = true }
            Menu(Str.languageMenu) { ForEach(Language.allCases) { l in Button(l.name) { model.setLanguage(l) } } }
        }
    }
}
