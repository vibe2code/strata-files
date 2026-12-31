import Darwin
import Foundation
import StrataArchives
import StrataModel
import StrataSupport

/// One change to an archive that is open as a folder: items added, deleted, renamed or made in it, or files another app
/// saved in its copy.
///
/// The change is made in the archive's copy first (see `ArchiveCache`), where the window shows it at once. Then the whole
/// copy is packed beside the archive, the new archive is read back, and only then does it replace the old one, in one
/// step. When anything goes wrong before that, the copy is put back as it was and the archive was never touched.
///
/// The packing tool reads only files Strata has already unpacked and checked: the archive itself is still parsed by
/// nobody but the sandboxed worker.
package nonisolated struct ArchiveUpdate: Sendable {
    package enum Change: Sendable {
        /// Copies items from elsewhere into a folder of the copy; one with the same name is replaced.
        case add([URL], into: URL)
        case remove([URL])
        case rename(URL, to: String)
        case makeFolder(URL)
        case makeFile(URL)
        /// The copy already holds the change: another app saved files in it.
        case keepEdits
    }

    package let archive: URL
    package let top: URL
    package let change: Change

    package init(archive: URL, top: URL, change: Change) {
        self.archive = archive
        self.top = top
        self.change = change
    }

    /// The archive and the top of its copy, when `url` is in the copy of an archive that can be changed: one on a disk,
    /// not inside another archive, a server or a container, in a format the system can write.
    package static func editable(_ url: URL, copies: CopyProviders = .live) -> (archive: URL, top: URL)? {
        guard let found = ArchiveCache.archive(containing: url), canWrite(found.archive),
              !ReadOnlyCopies.contains(found.archive, copies: copies), !Trash.isInTrash(found.archive) else { return nil }
        return found
    }

    /// Whether the system can write archives of this format. It has no writer for RAR, and rewriting an app package
    /// (JAR, APK, IPA) would break its signature.
    package static func canWrite(_ archive: URL) -> Bool { packing(archive.lastPathComponent) != nil }

    /// The packing tool's options for a file name.
    static func packing(_ name: String) -> [String]? {
        let name = name.lowercased()
        let formats: [([String], [String])] = [
            ([".tar.gz", ".tgz"], ["--format", "pax", "--gzip"]),
            ([".tar.bz2", ".tbz", ".tbz2"], ["--format", "pax", "--bzip2"]),
            ([".tar.xz", ".txz"], ["--format", "pax", "--xz"]),
            ([".tar.lzma"], ["--format", "pax", "--lzma"]),
            ([".tar", ".cbt"], ["--format", "pax"]),
            ([".zip", ".cbz"], ["--format", "zip"]),
            ([".7z", ".cb7"], ["--format", "7zip"]),
        ]
        return formats.first { suffixes, _ in suffixes.contains(where: name.hasSuffix) }?.1
    }

    // MARK: - Running

    /// Makes the change. `counted` hears how many entries the archive has, for the job's progress.
    package func run(control: Archiver.Control, counted: @escaping @Sendable (Int) -> Void) async throws {
        guard let options = Self.packing(archive.lastPathComponent) else {
            throw Archiver.Failure(message: forkText("Strata Files can’t change archives of this format."))
        }
        try control.checkCancellation()
        guard try await Self.onThread({ ArchiveCache.isCurrent(top, for: archive) }) else {
            throw Archiver.Failure(message: forkText("“\(archive.lastPathComponent)” changed on disk since it was opened. Open it again, then repeat the change."))
        }
        // What was left out when the archive was unpacked would be lost by packing the copy.
        let before = try await Self.list(archive)
        counted(before.count)
        let missing = await OwnThread.run { [top] in Self.firstMissing(of: before, in: top) }
        if let missing {
            throw Archiver.Failure(message: forkText("“\(missing)” in the archive can’t be kept when the archive is changed, so nothing was changed."))
        }
        try control.checkCancellation()
        let work = Work(self, options: options, control: control)
        do {
            try await Self.onThread { try work.changeAndPack() }
            // Reads the new archive back, the way it's read when it's opened.
            let after = try await Self.list(work.packed)
            guard after.count == work.entries else {
                throw Archiver.Failure(message: forkText("The new archive didn’t read back whole, so the old one was kept."))
            }
            try control.checkCancellation()
            try await Self.onThread { try work.replace() }
        } catch {
            await OwnThread.run { work.putBack() }
            throw error
        }
    }

    /// Every entry of `archive`, or an error when it can't be listed to the end.
    private static func list(_ archive: URL) async throws -> [ArchiveRecord] {
        let source = try await onThread { try FileReadSource(archive) }
        let listing = try await ArchiveReader.list(source, timeout: 120)
        switch listing.end {
        case .complete: return listing.records
        case .moreEntries: throw Archiver.Failure(message: forkText("This archive holds too many items to change here."))
        case .stopped(let error): throw error
        }
    }

    /// The first entry that has no file in the copy. A file's extra Mac details ("._name", "__MACOSX") are kept with the
    /// file itself.
    private static func firstMissing(of records: [ArchiveRecord], in top: URL) -> String? {
        for record in records where record.kind != 2 {
            guard let name = record.path.last, record.path.first != "__MACOSX", !name.hasPrefix("._") else { continue }
            if !exists(top.path + "/" + record.path.joined(separator: "/")) { return record.path.joined(separator: "/") }
        }
        return nil
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func onThread<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await OwnThread.run { Result { try work() } }.get()
    }

    // MARK: - The work

    /// The change under way: used by one thread at a time, in the order `run` calls it.
    private final class Work: @unchecked Sendable {
        private let update: ArchiveUpdate
        private let options: [String]
        private let control: Archiver.Control
        private var staging: URL?
        /// Where the copy's replaced and deleted items wait until the archive is written.
        private lazy var aside = update.top.deletingLastPathComponent().appending(path: "aside-\(UUID().uuidString)", directoryHint: .isDirectory)
        private var undo: [() -> Void] = []
        private(set) var entries = 0
        private(set) var packed: URL

        init(_ update: ArchiveUpdate, options: [String], control: Archiver.Control) {
            self.update = update
            self.options = options
            self.control = control
            packed = update.archive
        }

        func changeAndPack() throws {
            // Until the archive is written, a copy left by a crash counts as unfinished: it's unpacked again.
            ArchiveCache.beginUpdate(of: update.top)
            try change()
            try Self.composeNames(in: update.top.path)
            let folder = try Self.privateFolder(onDiskOf: update.archive)
            staging = folder
            packed = folder.appending(path: update.archive.lastPathComponent, directoryHint: .notDirectory)
            try pack()
        }

        /// The new archive takes the old one's place, with its name, permissions, tags and creation date.
        func replace() throws {
            guard ArchiveCache.isCurrent(update.top, for: update.archive) else {
                throw Archiver.Failure(message: forkText("“\(update.archive.lastPathComponent)” changed on disk since it was opened. Open it again, then repeat the change."))
            }
            try takeDetails()
            // `replaceItemAt` would leave the archive readable by its owner alone and drop its download mark.
            guard rename(packed.path, update.archive.path) == 0 else { throw Self.error() }
            ArchiveCache.finishUpdate(of: update.top, from: update.archive)
            undo = []
            clean()
        }

        /// Permissions, tags, the download mark, comments and the creation date come from the old archive.
        private func takeDetails() throws {
            let created = try FileManager.default.attributesOfItem(atPath: update.archive.path)[.creationDate]
            guard copyfile(update.archive.path, packed.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else { throw Self.error() }
            var attributes: [FileAttributeKey: Any] = [.modificationDate: Date()]
            attributes[.creationDate] = created
            try FileManager.default.setAttributes(attributes, ofItemAtPath: packed.path)
        }

        /// A new folder on the archive's own disk, so the finished archive can be moved into place in one step.
        private static func privateFolder(onDiskOf archive: URL) throws -> URL {
            let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            guard let disk = FileIdentity.read(archive.path)?.device, FileIdentity.read(temporary.path)?.device == disk else {
                return try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: archive, create: true)
            }
            let folder = temporary.appending(path: "strata-archive-\(UUID().uuidString)", directoryHint: .isDirectory)
            guard mkdir(folder.path, 0o700) == 0 else { throw error() }
            return folder
        }

        func putBack() {
            for step in undo.reversed() { step() }
            undo = []
            ArchiveCache.finishUpdate(of: update.top, from: update.archive)
            clean()
        }

        private func clean() {
            Archiver.removeTree(aside)
            if let staging { Archiver.removeTree(staging) }
            staging = nil
        }

        // MARK: The copy

        private func change() throws {
            switch update.change {
            case .add(let items, let folder): try add(items, to: folder)
            case .remove(let items): for item in items { try setAside(inside(item)) }
            case .rename(let item, let name):
                let item = try inside(item)
                let target = item.deletingLastPathComponent().appending(path: try Self.checked(name))
                // A change of case alone names the same file.
                guard !ArchiveUpdate.exists(target.path) || FileIdentity.read(target.path) == FileIdentity.read(item.path) else {
                    throw POSIXError(.EEXIST)
                }
                try move(item, to: target)
            case .makeFolder(let folder):
                let folder = try inside(folder)
                _ = try Self.checked(folder.lastPathComponent)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                undo.append { Archiver.removeTree(folder) }
            case .makeFile(let file):
                let file = try inside(file)
                _ = try Self.checked(file.lastPathComponent)
                let descriptor = open(file.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o644)
                guard descriptor >= 0 else { throw Self.error() }
                close(descriptor)
                undo.append { Archiver.removeTree(file) }
            case .keepEdits: break
            }
        }

        private func add(_ items: [URL], to folder: URL) throws {
            let folder = folder.lexicallyStandardized
            guard folder == update.top.lexicallyStandardized || (try? inside(folder)) != nil else { throw POSIXError(.EINVAL) }
            for item in items {
                try control.checkCancellation()
                let item = item.lexicallyStandardized
                // Never a folder into itself, nor an item onto itself.
                guard folder != item, !folder.path.hasPrefix(item.path + "/") else { throw POSIXError(.EINVAL) }
                let target = folder.appending(path: try Self.checked(item.lastPathComponent))
                if target.lexicallyStandardized == item { continue }
                if ArchiveUpdate.exists(target.path) { try setAside(target) }
                undo.append { Archiver.removeTree(target) }
                try FileManager.default.copyItem(at: item, to: target)
            }
        }

        private func setAside(_ item: URL) throws {
            if !ArchiveUpdate.exists(aside.path) {
                try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: false)
            }
            try move(item, to: aside.appending(path: UUID().uuidString))
        }

        private func move(_ item: URL, to target: URL) throws {
            guard rename(item.path, target.path) == 0 else { throw Self.error() }
            undo.append { _ = rename(target.path, item.path) }
        }

        /// `item`, made sure to be inside the copy (and not its top).
        private func inside(_ item: URL) throws -> URL {
            let item = item.lexicallyStandardized
            guard item.path.hasPrefix(update.top.lexicallyStandardized.path + "/") else { throw POSIXError(.EINVAL) }
            return item
        }

        private static func checked(_ name: String) throws -> String {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else {
                throw POSIXError(.EINVAL)
            }
            return name
        }

        private static func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        /// Unpacking on a Mac takes letters like “й” and “ё” apart into a letter and a mark. The Mac shows both spellings
        /// alike, but Windows and Linux don't, so an archive gets the usual one. Folders keep their dates.
        private static func composeNames(in folder: String) throws {
            var dates = stat()
            guard lstat(folder, &dates) == 0 else { throw error() }
            var changed = false
            for name in try Archiver.names(inFolderAt: folder) {
                let path = folder + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0 else { throw error() }
                if info.st_mode & S_IFMT == S_IFDIR {
                    try composeNames(in: path)
                } else if info.st_mode & S_IFMT == S_IFLNK {
                    let target = try FileManager.default.destinationOfSymbolicLink(atPath: path)
                    if let composed = usualSpelling(target) {
                        guard unlink(path) == 0, symlink(composed, path) == 0 else { throw error() }
                        changed = true
                    }
                }
                if let composed = usualSpelling(name) {
                    guard rename(path, folder + "/" + composed) == 0 else { throw error() }
                    changed = true
                }
            }
            guard changed else { return }
            let times = [dates.st_atimespec, dates.st_mtimespec]
            utimensat(AT_FDCWD, folder, times, AT_SYMLINK_NOFOLLOW)
        }

        /// The usual spelling of `text`, or nil when it already is one. Swift takes the two for equal: compare the bytes.
        private static func usualSpelling(_ text: String) -> String? {
            let composed = text.precomposedStringWithCanonicalMapping
            return composed.utf8.elementsEqual(text.utf8) ? nil : composed
        }

        // MARK: The new archive

        /// Packs the copy with the system's archive tool. It's told the names at the top in a file, separated by zeros,
        /// so no name can be taken for an option.
        private func pack() throws {
            try control.checkCancellation()
            guard let staging else { throw POSIXError(.EINVAL) }
            let names = staging.appending(path: "names")
            var list = Data()
            for name in try Archiver.names(inFolderAt: update.top.path).sorted() where name != ".DS_Store" {
                list.append(contentsOf: name.utf8)
                list.append(0)
            }
            try list.write(to: names)
            // Most archives come from a download, and unpacking marked every file with where it came from. Only details
            // the archive itself carried (a custom icon, a resource fork) belong in the new one.
            let details = ["--no-mac-metadata", "--no-xattrs", "--no-acls", "--no-fflags"]
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/bsdtar")
            process.arguments = ["-c", "-v", "-f", packed.path] + options + (Self.holdsMacDetails(update.top) ? [] : details)
                + ["-C", update.top.path, "--null", "-T", names.path]
            process.environment = ["LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
            let pipe = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            try process.run()
            // One large file can take minutes without a line of progress: Stop mustn't wait for the next one.
            let watch = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            watch.schedule(deadline: .now() + 0.3, repeating: 0.3)
            watch.setEventHandler { [control] in if control.isCancelled, process.isRunning { process.terminate() } }
            watch.resume()
            defer { watch.cancel() }
            var pending = Data(), complaint = "", count = 0
            while let chunk = try? pipe.fileHandleForReading.read(upToCount: 1 << 16), !chunk.isEmpty {
                pending.append(chunk)
                while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: pending[pending.startIndex..<end], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...end)
                    if line.hasPrefix("a ") { count += 1; control.advance(1) } else { complaint = line }
                }
            }
            process.waitUntilExit()
            try control.checkCancellation()
            guard process.terminationStatus == 0 else {
                throw Archiver.Failure(message: complaint.isEmpty ? forkText("The archive couldn’t be written.")
                    : complaint.replacingOccurrences(of: "bsdtar: ", with: ""))
            }
            entries = count
        }

        private static func holdsMacDetails(_ top: URL) -> Bool {
            guard let walker = FileManager.default.enumerator(at: top, includingPropertiesForKeys: nil) else { return false }
            while let item = walker.nextObject() as? URL {
                for name in ["com.apple.ResourceFork", "com.apple.FinderInfo"]
                where getxattr(item.path, name, nil, 0, 0, XATTR_NOFOLLOW) > 0 { return true }
            }
            return false
        }
    }
}
