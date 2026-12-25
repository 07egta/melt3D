#if os(iOS)
// Files, questions, sharing and the clipboard, the iPad's way. Nothing here waits for an answer: what comes after it
// is handed in.
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import MeltCore

enum Files {
    /// Files of other apps, iCloud and servers may only be touched between these two calls, and in turn with others.
    private static func within<T>(_ file: URL, writing: Bool, _ body: (URL) throws -> T) throws -> T {
        let open = file.startAccessingSecurityScopedResource()
        defer { if open { file.stopAccessingSecurityScopedResource() } }
        var problem: NSError?, result: Result<T, Error>?
        let c = NSFileCoordinator()
        if writing {
            c.coordinate(writingItemAt: file, options: .forReplacing, error: &problem) { u in result = Result { try body(u) } }
        } else {
            c.coordinate(readingItemAt: file, options: [], error: &problem) { u in result = Result { try body(u) } }
        }
        if let problem { throw problem }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
    static func read(_ file: URL) throws -> Data { try within(file, writing: false) { try Data(contentsOf: $0) } }
    static func write(_ data: Data, to file: URL) throws {
        try within(file, writing: true) { u in
            // some places do not let a second file stand beside the first for a moment
            do { try data.write(to: u, options: .atomic) } catch { try data.write(to: u) }
        }
    }
    /// A place of our own for a file on its way out.
    static func outbox(_ name: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("out")
        try? FileManager.default.removeItem(at: folder)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return nil }
        return folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
    }
}

final class Clipboard {
    /// Tests keep what they copy to themselves.
    private let shared: Bool
    private var kept: Data?, copies = 0
    init(shared: Bool) { self.shared = shared }
    var data: Data? {
        get { shared ? UIPasteboard.general.data(forPasteboardType: AppModel.clip) : kept }
        set {
            copies += 1
            if !shared { kept = newValue } else if let newValue { UIPasteboard.general.setData(newValue, forPasteboardType: AppModel.clip) } else { UIPasteboard.general.items = [] }
        }
    }
    var isEmpty: Bool { shared ? !UIPasteboard.general.contains(pasteboardTypes: [AppModel.clip]) : kept == nil }
    var count: Int { shared ? UIPasteboard.general.changeCount : copies }
    func release() { kept = nil }
}

/// Keeps the picker's answer until it comes.
private final class Picker: NSObject, UIDocumentPickerDelegate {
    private static var open: Picker?
    private let done: (URL?) -> Void
    init(_ p: UIDocumentPickerViewController, _ done: @escaping (URL?) -> Void) {
        self.done = done
        super.init()
        p.delegate = self
        Picker.open = self
    }
    func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { Picker.open = nil; done(urls.first) }
    func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) { Picker.open = nil; done(nil) }
}

extension AppModel {
    func showInTitle() {}
    /// The Files app keeps its own list of what was used lately; what counts here is the file that is open.
    func remember(_ file: URL) { keepLink() }

    private func present(_ c: UIViewController) {
        guard var top = viewport?.window?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(c, animated: true)
    }

    // MARK: questions

    func alert(_ title: String, _ info: String) {
        let a = UIAlertController(title: title, message: info, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: Str.close, style: .default))
        present(a)
    }
    /// Goes on once unsaved work is safe, or given up.
    func whenSafe(_ go: @escaping () -> Void) {
        settle()
        endTour()
        if !isEdited { go(); return }
        let a = UIAlertController(title: Str.saveChanges(name), message: Str.saveChangesInfo, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: Str.dontSave, style: .destructive) { _ in go() })
        a.addAction(UIAlertAction(title: Str.cancel, style: .cancel))
        let save = UIAlertAction(title: Str.save, style: .default) { [weak self] _ in self?.save { if $0 { go() } } }
        a.addAction(save)
        a.preferredAction = save
        present(a)
    }

    // MARK: files

    func openDocument() {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: [meltType])
        ask(p) { [weak self] u in if let u { self?.open(u) } }
    }
    private func ask(_ p: UIDocumentPickerViewController, _ done: @escaping (URL?) -> Void) {
        _ = Picker(p, done)
        present(p)
    }
    func save(then: @escaping (Bool) -> Void = { _ in }) {
        endTour()
        if let url { then(write(to: url)) } else { saveAs(then: then) }
    }
    func saveAs(then: @escaping (Bool) -> Void = { _ in }) {
        endTour()
        settle()
        let scene = editor.scene
        do {
            guard let file = Files.outbox(name + ".meltcad") else { throw CocoaError(.fileWriteUnknown) }
            try scene.fileData().write(to: file)
            ask(UIDocumentPickerViewController(forExporting: [file], asCopy: true)) { [weak self] placed in
                guard let self, let placed else { then(false); return }
                // the picker has put the file there: from now on this is the document
                url = placed
                savedScene = scene
                clearRecovery()
                changed()
                remember(placed)
                then(true)
            }
        } catch {
            alert(Str.cannotSave, error.localizedDescription)
            then(false)
        }
    }

    // MARK: going on where it was left

    private static let link = "openFile"
    static func forgetLink() { UserDefaults.standard.removeObject(forKey: link) }
    /// An app here is closed without a word, so it has to come back as it was.
    private func keepLink() {
        guard persistent else { return }
        UserDefaults.standard.set(url.flatMap { u in
            let open = u.startAccessingSecurityScopedResource()
            defer { if open { u.stopAccessingSecurityScopedResource() } }
            return try? u.bookmarkData()
        }, forKey: AppModel.link)
    }
    /// The app goes out of sight: everything has to be on disk now.
    func keep() {
        // the system also says "out of sight" while the app is only starting
        guard lookedBack else { return }
        settle()
        autosave()
        if !tour.running { keepLink() }
        flushAutosave()
    }
    /// The last document and what was not saved of it. True when there was something.
    func resume() -> Bool {
        lookedBack = true
        guard persistent else { return false }
        let left = try? MeltCore.Scene(data: Data(contentsOf: recoveryURL))
        var stale = false, file: URL?, saved: MeltCore.Scene?
        if let d = UserDefaults.standard.data(forKey: AppModel.link), let u = try? URL(resolvingBookmarkData: d, bookmarkDataIsStale: &stale), let data = try? Files.read(u) {
            saved = try? MeltCore.Scene(data: data)
            file = saved == nil ? nil : u
        }
        guard let scene = left ?? saved else { return false }
        if let saved { savedScene = saved }
        url = file
        editor.load(scene)
        viewport?.frameShapes(animated: false)
        return true
    }

    // MARK: export

    func placeForExport(_ name: String) -> URL? { Files.outbox(name) }
    /// AirDrop, the Files app, a slicer: whatever takes such a file.
    func handOver(_ file: URL) {
        let c = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        if let v = viewport {
            c.popoverPresentationController?.sourceView = v
            // below the Export button
            c.popoverPresentationController?.sourceRect = CGRect(x: v.bounds.width - 120, y: v.safeAreaInsets.top, width: 1, height: 1)
        }
        present(c)
    }
}

/// Editing commands belong to the text being typed, else to the shapes.
func edit(_ model: AppModel, _ text: String, _ shapes: () -> Void) {
    if model.viewport?.isFirstResponder != false || !UIApplication.shared.sendAction(Selector((text)), to: nil, from: nil, for: nil) { shapes() }
}
#endif
