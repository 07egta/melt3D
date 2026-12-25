// The open document: the editor plus files, autosave, export and the link to the 3D view.
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MeltCore
import simd

let meltType = UTType(filenameExtension: "meltcad") ?? .json

/// What the menu bar shows. It is told only when something in it changes, not at every step of a drag.
final class MenuState: ObservableObject {
    struct Shown: Equatable { var language = Str.language, tool = GizmoTool.all, chosen = false, shapes = true, recent: [URL] = [] }
    @Published fileprivate(set) var shown = Shown()
}

final class AppModel: ObservableObject {
    let menus = MenuState()
    let editor: Editor
    let preview = Preview()
    let renderer = Renderer()
    weak var viewport: ViewportView?
    weak var window: NSWindow?

    @Published private(set) var url: URL?
    @Published var showLibrary = false
    @Published var showHelp = false
    let tour = Tour()
    /// The document put aside while the tutorial uses the window.
    private var shelf: (work: Editor.Shelf, url: URL?, saved: MeltCore.Scene)?
    @Published var exporting = false
    /// The file just written, offered for a few seconds.
    @Published var exported: URL?

    private var savedScene: MeltCore.Scene
    private var submitted: MeltCore.Scene?
    private var shownGeneration = 0
    private var autosaveTimer: Timer?
    private var coalesceTimer: Timer?
    private var autosaved: MeltCore.Scene?
    private let persistent: Bool
    private let autosaveQueue = DispatchQueue(label: "melt.autosave")

    static let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Melt3D-Swift")
    private var recoveryURL: URL { AppModel.supportDir.appendingPathComponent("recovery.meltcad") }

    init(scene: MeltCore.Scene = Editor.welcomeScene(), persistent: Bool = true) {
        editor = Editor(scene)
        savedScene = scene
        self.persistent = persistent
        editor.onChange = { [weak self] in self?.changed() }
        preview.onMesh = { [weak self] mesh in
            DispatchQueue.main.async { self?.show(mesh) }
        }
        changed()
    }

    var isEdited: Bool { editor.scene != savedScene }
    var name: String { url?.deletingPathExtension().lastPathComponent ?? Str.untitled }
    var title: String { isEdited ? "\(name) — \(Str.edited)" : name }

    /// While something is dragged in the 3D view the panels follow at a calmer pace, so the view stays quick.
    var calmPanels = false { didSet { if oldValue && !calmPanels { objectWillChange.send() } } }
    private var lastPanels = Date.distantPast

    private func changed() {
        if !calmPanels || Date().timeIntervalSince(lastPanels) > 0.12 {
            lastPanels = Date()
            objectWillChange.send()
        }
        if submitted != editor.scene {
            // nothing to protect yet at launch, and an earlier recovery file must survive
            let isFirst = submitted == nil
            submitted = editor.scene
            preview.submit(editor.scene)
            if persistent && !isFirst { scheduleAutosave() }
        }
        window?.isDocumentEdited = isEdited
        window?.representedURL = url
        viewport?.forgetPointer()
        viewport?.redraw()
        updateMenus()
        tour.look()
    }
    private var recent: [URL] = []
    func readRecent() {
        if persistent { recent = NSDocumentController.shared.recentDocumentURLs }
        updateMenus()
    }
    private func updateMenus() {
        let now = MenuState.Shown(language: Str.language, tool: editor.tool, chosen: !editor.selection.isEmpty, shapes: editor.scene.groups.contains { !$0.shapes.isEmpty }, recent: recent)
        if now != menus.shown { menus.shown = now }
    }
    private func remember(_ file: URL) {
        if persistent { NSDocumentController.shared.noteNewRecentDocumentURL(file) }
        readRecent()
    }
    private func show(_ mesh: PreviewMesh) {
        if mesh.generation < shownGeneration { return }
        shownGeneration = mesh.generation
        renderer?.setMesh(mesh)
        viewport?.redraw()
    }
    /// Which handles the selection shows. Not while one of them is being pulled.
    var tool: GizmoTool {
        get { editor.tool }
        set { if viewport?.isDragging != true { editor.tool = newValue; viewport?.forgetPointer(); viewport?.redraw(); updateMenus() } }
    }
    func attach(_ v: ViewportView) {
        viewport = v
        DispatchQueue.main.async { [weak v] in
            v?.frameShapes(animated: false)
            v?.window?.makeFirstResponder(v)
        }
    }

    /// Finishes any number being typed, so it lands on the shape it was typed for.
    func endTyping() { window?.makeFirstResponder(viewport) }

    func setLanguage(_ l: Language) {
        Str.language = l
        // the words beside the pointer would stay in the old language
        viewport?.forgetPointer()
        if persistent { UserDefaults.standard.set(l.rawValue, forKey: Language.key) }
        updateMenus()
        objectWillChange.send()
        tour.objectWillChange.send()
    }

    // MARK: the tutorial

    /// Is there work of the user's own behind the tutorial?
    var tourHidesWork: Bool { shelf.map { $0.url != nil || $0.work.scene != $0.saved } ?? false }
    func startTour() {
        settle()
        if tour.running { tour.begin(self); return }
        autosave()
        shelf = (editor.shelve(), url, savedScene)
        let scene = Editor.practiceScene()
        savedScene = scene; url = nil
        editor.load(scene)
        tool = .all
        viewport?.lookAtPractice()
        tour.begin(self)
        objectWillChange.send()
    }
    /// Gives the user's own work back, or keeps what was made when there was none.
    func endTour() {
        guard tour.running else { return }
        settle()
        let keep = !tourHidesWork && isEdited
        tour.end()
        if persistent { UserDefaults.standard.set(true, forKey: Tour.practiced) }
        if let s = shelf, !keep {
            url = s.url; savedScene = s.saved
            shelf = nil
            editor.unshelve(s.work)
            viewport?.frameShapes(animated: false)
        }
        shelf = nil
        if persistent { scheduleAutosave() }
        objectWillChange.send()
    }

    /// Groups a stream of changes without a clear end (the colour wheel) into one undo step.
    func coalesce(_ body: () -> Void) {
        coalesceTimer?.invalidate()
        editor.beginGesture()
        body()
        coalesceTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in self?.editor.endGesture() }
    }
    /// Ends any stream of changes before a command acts on the model.
    func settle() {
        if coalesceTimer?.isValid == true { coalesceTimer?.invalidate(); editor.endGesture() }
    }

    // MARK: commands

    var camera: Camera { viewport?.camera ?? Camera() }
    func add(_ kind: Kind) {
        settle()
        if tour.running {
            // apart from the box, so that there is something to bring together
            editor.select([])
            editor.add(kind, target: V3(-32, 0, 0), right: camera.right)
        } else {
            editor.add(kind, target: camera.target, right: camera.right)
            revealSelection()
        }
    }
    func insert(_ group: MeltCore.Group) { endTour(); settle(); editor.insert(group, target: camera.target); revealSelection() }
    /// Moves the view only when the new thing would be off screen or tiny.
    private func revealSelection() {
        guard let v = viewport else { return }
        let box = ShapeGeometry.bounds(editor.selectedShapes)
        // clear of the edges, the inspector on the right and the melt bar below
        let corners = (0..<8).map { i in V3(i & 1 == 0 ? box.lo.x : box.hi.x, i & 2 == 0 ? box.lo.y : box.hi.y, i & 4 == 0 ? box.lo.z : box.hi.z) }
        if !box.isEmpty, corners.allSatisfy({ v.camera.project($0, size: v.bounds.size).map(v.free.contains) ?? false }) { return }
        var all = ShapeGeometry.bounds(editor.allShapes.filter(\.visible))
        all.add(box)
        v.animate(to: v.camera.framing(all, size: v.bounds.size, free: v.free))
    }
    /// A shape pulled out of its tile: it appears under the pointer and follows it. One undo step.
    private var pulled: (id: UUID, height: Float)?
    func pull(_ kind: Kind, to p: CGPoint) {
        guard let v = viewport else { return }
        if pulled == nil {
            if isOverPanel(p) { return }
            settle()
            editor.beginGesture()
            guard let id = editor.add(kind, target: camera.target, right: camera.right), let s = editor.shape(id) else { editor.endGesture(); return }
            pulled = (id, s.pos.z)
        }
        guard let (id, height) = pulled else { return }
        let ray = v.camera.ray(p, size: v.bounds.size)
        guard let at = intersect(ray, planeThrough: V3(0, 0, height), normal: V3(0, 0, 1)), len(at - v.camera.target) < v.camera.distance * 4 else { return }
        editor.update([id]) { $0.pos = V3(at.x.rounded(), at.y.rounded(), height) }
    }
    /// `keep` is false when it was let go over a panel: then nothing was added.
    func endPull(keep: Bool = true) {
        if pulled != nil { if keep { editor.endGesture() } else { editor.cancelGesture() } }
        pulled = nil
    }
    func isOverPanel(_ p: CGPoint) -> Bool { p.x < Layout.margin + 214 }
    func undo() {
        if viewport?.cancelDrag() == true { return }
        settle(); editor.undo()
    }
    func redo() { settle(); editor.redo() }
    func delete() { settle(); editor.delete() }
    func duplicate() { settle(); editor.duplicate(right: camera.right) }
    func mirror() { settle(); editor.mirror(right: camera.right); if !editor.selection.isEmpty { revealSelection() } }

    /// Where copied shapes go. Tests have one of their own, so they leave the user's alone.
    lazy var board: NSPasteboard = persistent ? .general : NSPasteboard(name: .init("melt3d.test.\(ProcessInfo.processInfo.processIdentifier)"))
    static let clip = NSPasteboard.PasteboardType("app.melt3d.shapes")
    /// Which clipping was pasted last and how often, so that every copy lands beside the one before.
    private var pasted = (clip: -1, times: 0)
    func copy() {
        settle()
        guard let d = editor.clipping() else { return }
        board.clearContents()
        board.setData(d, forType: AppModel.clip)
        pasted = (board.changeCount, 0)
    }
    func cut() {
        if editor.selection.isEmpty { return }
        copy()
        editor.delete()
        // what was taken out goes back where it was
        pasted.times = -1
    }
    func paste() {
        settle()
        guard let d = board.data(forType: AppModel.clip) else { return }
        if pasted.clip != board.changeCount { pasted = (board.changeCount, 0) }
        let n = pasted.times + 1
        if editor.paste(d, offset: mainAxis(camera.right) * 10 * Float(n)) { pasted.times = n; revealSelection() }
    }
    func toFloor() { settle(); editor.toFloor() }
    func hide() { settle(); editor.toggleHidden() }
    func selectAll() { editor.selectAll() }
    func frame() { viewport?.frameShapes() }
    func showAll() { viewport?.frameShapes(everything: true) }
    func zoom(_ factor: Float) { viewport?.zoom(factor) }
    func look(from side: Camera.Side) { viewport?.turn(to: side) }
    /// Arrow keys, as seen from the camera: (1, 0) is right, (0, 1) is away.
    func nudge(_ x: Float, _ y: Float) {
        settle()
        let right = mainAxis(camera.right)
        let away = V3(-right.y, right.x, 0)
        editor.nudge(right * x + away * y)
    }

    // MARK: files

    /// Asks what to do with unsaved work. False means stay.
    func confirmDiscard() -> Bool {
        settle()
        endTour()
        if !isEdited { return true }
        let a = NSAlert()
        a.messageText = Str.saveChanges(name)
        a.informativeText = Str.saveChangesInfo
        a.addButton(withTitle: Str.save)
        a.addButton(withTitle: Str.cancel)
        a.addButton(withTitle: Str.dontSave)
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
    func alert(_ title: String, _ info: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.runModal()
    }
    private func replace(_ scene: MeltCore.Scene, url: URL?) {
        savedScene = scene
        self.url = url
        editor.load(scene)
        clearRecovery()
        viewport?.frameShapes(animated: false)
    }
    func newDocument() {
        if confirmDiscard() { replace(Editor.emptyScene(), url: nil) }
    }
    /// New without the question about unsaved work.
    func newForTest() { replace(Editor.emptyScene(), url: nil) }
    func openDocument() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [meltType]
        if p.runModal() == .OK, let u = p.url { open(u) }
    }
    func open(_ file: URL) {
        do {
            let scene = try MeltCore.Scene(data: Data(contentsOf: file))
            if !confirmDiscard() { return }
            replace(scene, url: file)
            remember(file)
        } catch {
            alert(Str.cannotOpen, "\(file.lastPathComponent)\n\(error.localizedDescription)")
        }
    }
    @discardableResult
    func save() -> Bool {
        endTour()
        guard let url else { return saveAs() }
        return write(to: url)
    }
    @discardableResult
    func saveAs() -> Bool {
        endTour()
        let p = NSSavePanel()
        p.allowedContentTypes = [meltType]
        p.nameFieldStringValue = name + ".meltcad"
        return p.runModal() == .OK && p.url != nil && write(to: p.url!)
    }
    func write(to file: URL) -> Bool {
        settle()
        do {
            try editor.scene.fileData().write(to: file, options: .atomic)
            url = file
            savedScene = editor.scene
            clearRecovery()
            changed()
            remember(file)
            return true
        } catch {
            alert(Str.cannotSave, error.localizedDescription)
            return false
        }
    }

    // MARK: autosave

    private func scheduleAutosave() {
        if autosaveTimer?.isValid == true { return }
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.autosave() }
    }
    private func autosave() {
        // practice is not work: the file keeps what was put aside
        if !persistent || tour.running { return }
        let scene = editor.scene
        if !isEdited { clearRecovery(); return }
        if autosaved == scene { return }
        autosaved = scene
        let file = recoveryURL
        autosaveQueue.async {
            try? FileManager.default.createDirectory(at: AppModel.supportDir, withIntermediateDirectories: true)
            try? scene.fileData().write(to: file, options: .atomic)
        }
    }
    func clearRecovery() {
        guard persistent else { return }
        autosaveTimer?.invalidate()
        autosaved = nil
        let file = recoveryURL
        autosaveQueue.sync { try? FileManager.default.removeItem(at: file) }
    }
    /// A recovery file left behind means the last run did not end properly.
    func offerRecovery() {
        guard persistent, let data = try? Data(contentsOf: recoveryURL), let scene = try? MeltCore.Scene(data: data) else { return }
        let a = NSAlert()
        a.messageText = Str.recoverTitle
        a.informativeText = Str.recoverInfo
        a.addButton(withTitle: Str.recover)
        a.addButton(withTitle: Str.discard)
        if a.runModal() == .alertFirstButtonReturn {
            editor.load(scene)
            viewport?.frameShapes(animated: false)
        } else {
            clearRecovery()
        }
    }

    // MARK: export

    func export(_ format: ExportFormat) {
        // one at a time
        if exporting { return }
        settle()
        endTour()
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .data]
        p.nameFieldStringValue = "\(name).\(format.fileExtension)"
        guard p.runModal() == .OK, let file = p.url else { return }
        let scene = editor.scene, modelName = name
        exporting = true; exported = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var problem: String?, gaps = false
            do {
                let b = try SceneMesher.bounds(scene)
                let field = Field(scene)
                let cell = max((b.hi - b.lo).max() / 300, 0.15)
                let threads = ProcessInfo.processInfo.activeProcessorCount
                let (mesh, stats) = try SceneMesher.closedMesh(scene, field: field, cell: cell, threads: threads)
                gaps = !stats.complete
                if mesh.triangles.isEmpty { problem = Str.emptyExport } else {
                    try Exporter.data(mesh, format: format, name: modelName).write(to: file, options: .atomic)
                }
            } catch {
                problem = error.localizedDescription
            }
            DispatchQueue.main.async {
                self?.exporting = false
                if let problem { self?.alert(Str.cannotExport, problem); return }
                if gaps { self?.alert(Str.gapsTitle, Str.gapsInfo) }
                self?.exported = file
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if self?.exported == file { self?.exported = nil } }
            }
        }
    }
}
