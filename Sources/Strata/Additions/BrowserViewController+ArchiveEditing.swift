import AppKit
import StrataFiles
import StrataModel
import StrataQueue
import StrataSupport

/// Changing an archive that is open as a folder: adding, deleting, renaming and making things in it (see
/// `ArchiveUpdate`). Each change is a job in the Transfers list.
extension BrowserViewController {
    /// Whether the folder shown (and everything selected) is in an archive that can be changed.
    var isInEditableArchive: Bool {
        guard !isShowingResults, let folder = targetDirectory,
              let (_, top) = ArchiveUpdate.editable(folder, copies: services.copies) else { return false }
        let inside = top.lexicallyStandardized.path + "/"
        return selectedURLs.allSatisfy { $0.lexicallyStandardized.path.hasPrefix(inside) }
    }

    /// Copies `urls` into the archive's `folder`. After Cut (or Move to Other Pane) the originals go to the Trash, once
    /// the archive holds them.
    func addToArchive(_ urls: [URL], into folder: URL, move: Bool) {
        // Things already in this folder of the archive stay as they are.
        let items = urls.filter { $0.deletingLastPathComponent().lexicallyStandardized != folder.lexicallyStandardized }
        guard !items.isEmpty else { return }
        let canPresent = currentPresentation()
        fetches.afterFetching(items, whileCurrent: canPresent) { [weak self] in
            Task {
                let taken = await OwnThread.run {
                    items.map(\.lastPathComponent).filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
                }
                guard let self, canPresent() else { return }
                let add = { [weak self] in
                    guard let self else { return }
                    let originals = move ? items.filter { !self.isReadOnlyCopy($0) } : []
                    self.updateArchive(.add(items, into: folder), at: folder, selecting: items.map { folder.appending(path: $0.lastPathComponent) }) { [weak self] in
                        if !originals.isEmpty { self?.localCommands.trash(originals) }
                    }
                }
                guard let first = taken.first else { return add() }
                let alert = NSAlert()
                alert.messageText = taken.count == 1 ? forkText("“\(first)” is already in the archive. Replace it?")
                    : forkText("\(taken.count) of these items are already in the archive. Replace them?")
                alert.informativeText = forkText("Replacing can’t be undone.")
                alert.addButton(withTitle: forkText("Replace"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                self.ask(alert) { add() }
            }
        }
    }

    func deleteFromArchive(_ urls: [URL]) {
        guard let first = urls.first, let (archive, _) = ArchiveUpdate.editable(first, copies: services.copies) else { return }
        let alert = NSAlert()
        alert.messageText = urls.count == 1 ? forkText("Delete “\(first.lastPathComponent)” from “\(archive.lastPathComponent)”?")
            : forkText("Delete \(urls.count) items from “\(archive.lastPathComponent)”?")
        alert.informativeText = forkText("An archive has no Trash: this can’t be undone.")
        alert.addButton(withTitle: String(localized: "Delete")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        ask(alert) { [weak self] in self?.updateArchive(.remove(urls), at: first.deletingLastPathComponent()) }
    }

    func renameInArchive(_ url: URL, to name: String) {
        updateArchive(.rename(url, to: name), at: url, selecting: [url.deletingLastPathComponent().appending(path: name)])
    }

    /// Asks for the name first: the archive is packed once, not again after a rename.
    func makeInArchive(folder isFolder: Bool) {
        guard let folder = targetDirectory else { return }
        let alert = NSAlert()
        alert.messageText = isFolder ? forkText("New folder in the archive") : forkText("New file in the archive")
        alert.addButton(withTitle: forkText("Create"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = isFolder ? String(localized: "untitled folder", comment: "Name of a new folder, as Finder names it")
            : FileOps.newFileName(extension: preferences.newFileExtension)
        field.setAccessibilityLabel(forkText("Name"))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        ask(alert) { [weak self] in
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !name.isEmpty else { return }
            let item = folder.appending(path: name)
            updateArchive(isFolder ? .makeFolder(item) : .makeFile(item), at: folder, selecting: [item])
        }
    }

    /// Makes `change` in the archive around `place`. What it made is selected if the pane still shows the folder.
    private func updateArchive(_ change: ArchiveUpdate.Change, at place: URL, selecting made: [URL] = [], done: @escaping () -> Void = {}) {
        guard let (archive, top) = ArchiveUpdate.editable(place, copies: services.copies) else { return }
        let revision = navigationRevision
        ArchiveEdits.update(ArchiveUpdate(archive: archive, top: top, change: change), on: services.transfers) { [weak self] error in
            if error == nil { done() }
            guard let self, navigationRevision == revision else { return }
            if let error { return presentFileError(error) }
            if made.isEmpty { refresh() } else { selectWhenShown(made) }
        }
    }

    /// Runs `action` when the first button of `alert` is chosen.
    private func ask(_ alert: NSAlert, _ action: @escaping () -> Void) {
        guard let window = commandWindow, window.attachedSheet == nil else { return }
        services.windows.sheet(alert, window) { response in
            if response == .alertFirstButtonReturn { action() }
        }
    }
}

extension PaneCommandState {
    var isInEditableArchive: Bool { false }
}

extension PaneCommandAvailability {
    /// In an archive that can be changed: making, pasting, renaming one item and deleting. Nil leaves the command to the
    /// rules for a read-only copy.
    static func inArchive(_ action: Selector, _ pane: some PaneCommandState) -> Answer? {
        let selected = pane.selectedEntries
        switch action {
        case #selector(BrowserViewController.newFolder(_:)), #selector(BrowserViewController.newFile(_:)):
            return Answer(isEnabled: pane.showsEditableFolder)
        case #selector(BrowserViewController.paste(_:)), #selector(BrowserViewController.pasteAndMove(_:)):
            return Answer(isEnabled: pane.showsEditableFolder && pane.clipboardHasFiles)
        case #selector(BrowserViewController.renameSelection(_:)):
            return Answer(isEnabled: pane.showsEditableFolder && selected.count == 1, title: pane.renameTitle)
        case #selector(BrowserViewController.moveToTrash(_:)):
            return Answer(isEnabled: !selected.isEmpty,
                          title: String(localized: "Delete…", comment: "Menu command: delete for good (on a server, which has no Trash)"))
        case #selector(BrowserViewController.deleteImmediately(_:)):
            return Answer(isEnabled: !selected.isEmpty)
        default: return nil
        }
    }
}
