import AppKit
import StrataFiles
import StrataModel
import StrataQueue
import StrataSupport

/// Files opened from an archive in another app. Such an app saves into the archive's copy, not the archive: when Strata
/// Files comes forward again and one of them has changed, it offers to save the change in the archive.
final class ArchiveEdits {
    static let shared = ArchiveEdits()

    /// A file as it was when it was opened, or when its change was last dealt with.
    private nonisolated struct Version: Equatable, Sendable {
        let inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private var files: [URL: Version] = [:]
    private var checking = false

    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(check), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    /// Called as files open in other apps: the ones in an archive that can be changed are watched.
    func opened(_ urls: [URL], copies: CopyProviders) {
        let inside = urls.filter { ArchiveUpdate.editable($0, copies: copies) != nil }
        guard !inside.isEmpty else { return }
        Task {
            let versions = await OwnThread.run { inside.compactMap { url in Version(url).map { (url, $0) } } }
            for (url, version) in versions where files[url] == nil { files[url] = version }
        }
    }

    @objc private func check() {
        guard !checking, !files.isEmpty else { return }
        checking = true
        Task {
            defer { checking = false }
            let known = files
            // A file that is gone went with its copy, or was deleted in the archive.
            let now = await OwnThread.run { known.keys.map { ($0, Version($0)) } }
            var changed: [URL] = []
            for (url, version) in now {
                guard let version else { files[url] = nil; continue }
                if version != known[url] { changed.append(url) }
            }
            let groups = Dictionary(grouping: changed) { ArchiveUpdate.editable($0)?.top }
            for (top, urls) in groups {
                guard let top, let first = urls.first, let (archive, _) = ArchiveUpdate.editable(first) else { continue }
                await offer(urls, in: archive, top: top)
            }
        }
    }

    private func offer(_ urls: [URL], in archive: URL, top: URL) async {
        let browsers = NSApp.orderedWindows.filter { $0.windowController is BrowserWindowController && $0.isVisible }
        guard let first = urls.first, let window = browsers.first(where: { $0.attachedSheet == nil }) else { return }
        let alert = NSAlert()
        alert.messageText = urls.count == 1 ? forkText("“\(first.lastPathComponent)” was changed. Save it in “\(archive.lastPathComponent)”?")
            : forkText("\(urls.count) files were changed. Save them in “\(archive.lastPathComponent)”?")
        alert.informativeText = forkText("The file was opened from the archive. If you don’t save it now, it’s saved with the next change you make in the archive.")
        alert.addButton(withTitle: forkText("Save in Archive"))
        alert.addButton(withTitle: forkText("Not Now"))
        let response = await alert.beginSheetModal(for: window)
        // Changes made up to here have been asked about.
        let versions = await OwnThread.run { urls.map { ($0, Version($0)) } }
        for (url, version) in versions { files[url] = version }
        guard response == .alertFirstButtonReturn,
              let transfers = (window.windowController as? BrowserWindowController)?.services.transfers else { return }
        Self.update(ArchiveUpdate(archive: archive, top: top, change: .keepEdits), on: transfers) { [weak window] error in
            guard let error, let window, window.attachedSheet == nil else { return }
            NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    /// Runs the change as a job. `done` hears of a failure, not of a job that was stopped.
    static func update(_ update: ArchiveUpdate, on transfers: TransferQueue, done: @escaping (Error?) -> Void) {
        let job = ArchiveJob(.update(update), undo: nil)
        job.onFinish = { job in
            switch job.state {
            case .finished: done(nil)
            case .failed: done(Archiver.Failure(message: job.errorMessage ?? forkText("The archive couldn’t be written.")))
            default: break
            }
        }
        transfers.add(job)
    }
}
