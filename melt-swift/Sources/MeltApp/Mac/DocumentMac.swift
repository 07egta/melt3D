#if os(macOS)
// Dialogs, the title bar, recent files and the clipboard, the Mac's way.
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MeltCore

enum Files {
    static func read(_ file: URL) throws -> Data { try Data(contentsOf: file) }
    static func write(_ data: Data, to file: URL) throws { try data.write(to: file, options: .atomic) }
}

/// Where copied shapes go. Tests have one of their own, so they leave the user's alone.
final class Clipboard {
    private let board: NSPasteboard
    private let own: Bool
    private let type = NSPasteboard.PasteboardType(AppModel.clip)
    init(shared: Bool) {
        own = !shared
        board = shared ? .general : NSPasteboard(name: .init("melt3d.test.\(ProcessInfo.processInfo.processIdentifier)"))
    }
    var data: Data? {
        get { board.data(forType: type) }
        set { board.clearContents(); if let newValue { board.setData(newValue, forType: type) } }
    }
    var isEmpty: Bool { board.availableType(from: [type]) == nil }
    /// Goes up with every copy, also those of other programs.
    var count: Int { board.changeCount }
    func release() { if own { board.releaseGlobally() } }
}

extension AppModel {
    func showInTitle() {
        window?.isDocumentEdited = isEdited
        window?.representedURL = url
    }
    func readRecent() { if persistent { recent = NSDocumentController.shared.recentDocumentURLs } }
    func clearRecent() { NSDocumentController.shared.clearRecentDocuments(nil); readRecent() }
    func remember(_ file: URL) {
        if persistent { NSDocumentController.shared.noteNewRecentDocumentURL(file) }
        readRecent()
    }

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
    /// Goes on once unsaved work is safe, or given up.
    func whenSafe(_ go: @escaping () -> Void) { if confirmDiscard() { go() } }

    func openDocument() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [meltType]
        if p.runModal() == .OK, let u = p.url { open(u) }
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

    func placeForExport(_ name: String) -> URL? {
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: (name as NSString).pathExtension) ?? .data]
        p.nameFieldStringValue = name
        return p.runModal() == .OK ? p.url : nil
    }
    /// Offers the written file for a few seconds.
    func handOver(_ file: URL) {
        exported = file
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in if self?.exported == file { self?.exported = nil } }
    }
}
#endif
