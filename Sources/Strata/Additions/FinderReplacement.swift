import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Strata Files in Finder's place. macOS has no switch for that, so it takes several: other apps' "Show in Finder"
/// (`FileViewer`), folders other apps open, the windows Finder itself opens (from the Dock, the desktop, a disk that was
/// plugged in), opening at login, and, if you want it, keeping Finder quit.
///
/// What stays Finder's: its icon in the Dock, the desktop (gone while Finder is quit) and AirDrop.
final class FinderReplacement {
    static let shared = FinderReplacement()
    private nonisolated static let finderID = "com.apple.finder"
    private static let finderURL = URL(filePath: "/System/Library/CoreServices/Finder.app", directoryHint: .isDirectory)
    private static let takesWindowsKey = "takesFinderWindows"
    private static let quitsFinderKey = "keepsFinderQuit"
    private static let previousFolderAppKey = "previousFolderApp"

    private let defaults = UserDefaults.standard
    private var observers: [NSObjectProtocol] = []
    private var watch: Timer?
    /// Finder windows that couldn't be taken over (AirDrop): left alone until they close.
    private var refused: Set<Int> = []
    private var asking = false
    /// When Finder was last told to quit. macOS starting it again right after means it can't be kept quit.
    private var quitAt = Date.distantPast
    /// Finder may show windows until then: you asked for one with Show in Finder.
    private var allowedUntil = Date.distantPast

    // MARK: - Folders other apps open

    static var opensFolders: Bool {
        NSWorkspace.shared.urlForApplication(toOpen: UTType.folder).flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier
    }

    static func setOpensFolders(_ on: Bool) async throws {
        let defaults = UserDefaults.standard
        let current = NSWorkspace.shared.urlForApplication(toOpen: UTType.folder)
        var app = Bundle.main.bundleURL
        if on {
            // Another file manager may open folders now: it's the one to go back to, not Finder.
            if !opensFolders { defaults.set(current?.path, forKey: previousFolderAppKey) }
        } else {
            guard opensFolders else { return }
            let previous = defaults.string(forKey: previousFolderAppKey).map { URL(filePath: $0) }
            app = previous.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? finderURL
        }
        // macOS asks whether to use the app or keep the one there is, and answers here once you've chosen.
        try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: .folder)
    }

    // MARK: - Opening at login

    static var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    static func setOpensAtLogin(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    // MARK: - Finder's own windows

    var takesWindows: Bool { defaults.bool(forKey: Self.takesWindowsKey) }
    var quitsFinder: Bool { defaults.bool(forKey: Self.quitsFinderKey) }

    /// Reads (and closes) Finder's windows once, so macOS asks for permission while you're looking at the setting.
    func setTakesWindows(_ on: Bool) async throws {
        if on { _ = try await Self.closeWindows() }
        defaults.set(on, forKey: Self.takesWindowsKey)
        apply()
    }

    /// Quits Finder and makes sure it stays that way: some Macs start it again at once.
    func setQuitsFinder(_ on: Bool) async throws {
        guard on else {
            defaults.set(false, forKey: Self.quitsFinderKey)
            apply()
            return startFinder()
        }
        let running = finder
        quitFinder()
        try await Task.sleep(for: .seconds(4))
        guard finder == nil || running == nil else { throw ComesBack() }
        defaults.set(true, forKey: Self.quitsFinderKey)
        apply()
    }

    struct ComesBack: LocalizedError {
        var errorDescription: String? { forkText("macOS starts Finder again by itself on this Mac, so it can’t be kept quit.") }
        var recoverySuggestion: String? { forkText("Taking over its windows works all the same.") }
    }

    private func quitFinder() {
        guard let finder else { return }
        quitAt = Date()
        finder.terminate()
    }

    /// Called at launch and when a setting changes.
    func apply() {
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach(center.removeObserver)
        observers = []
        stopWatching()
        guard takesWindows || quitsFinder else { return }
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor (FinderReplacement) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.finderID else { return }
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { $0.finderLaunched() }
        observe(NSWorkspace.didActivateApplicationNotification) { $0.startWatching() }
        observe(NSWorkspace.didDeactivateApplicationNotification) { $0.stopWatching() }
        if quitsFinder { quitFinder() }
    }

    /// Finder comes back when Strata Files quits: the desktop shouldn't be left without anyone to show it.
    func applicationWillTerminate() {
        if quitsFinder { startFinder() }
    }

    /// Before Show in Finder: the window it opens is Finder's to keep.
    func letFinderShow() { allowedUntil = Date(timeIntervalSinceNow: 5) }

    private var finder: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: Self.finderID).first }

    private func startFinder() {
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-g", "-b", Self.finderID]
        try? open.run()
    }

    /// Someone clicked Finder in the Dock (or an app started it) while it's kept quit: show a window here instead.
    private func finderLaunched() {
        guard quitsFinder, Date() > allowedUntil else { return }
        // Started again right after it quit, not by you: never fight macOS over it.
        guard Date().timeIntervalSince(quitAt) > 5 else {
            defaults.set(false, forKey: Self.quitsFinderKey)
            return apply()
        }
        quitFinder()
        NSApp.activate()
        _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
    }

    /// A folder opened from the desktop doesn't activate Finder again: its windows are watched while it's in front.
    /// Looking at the list of windows on screen needs no permission and costs next to nothing.
    private func startWatching() {
        guard takesWindows, watch == nil else { return }
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
        look()
    }

    private func stopWatching() {
        watch?.invalidate()
        watch = nil
    }

    private func look() {
        guard !asking, Date() > allowedUntil else { return }
        let windows = Self.finderWindows()
        refused.formIntersection(windows)
        guard !windows.subtracting(refused).isEmpty else { return }
        asking = true
        Task {
            defer { asking = false }
            guard let folders = try? await Self.closeWindows() else {
                // Permission was taken back: leave Finder be until it's asked for again in Settings.
                refused.formUnion(windows)
                return
            }
            refused.formUnion(Self.finderWindows())
            show(folders)
        }
    }

    private func show(_ folders: [String]) {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        for path in folders {
            if path == Self.recents {
                if let recents = URL(string: "stratafiles://recents") { app.application(NSApp, open: [recents]) }
            } else {
                app.showFolder(URL(filePath: path, directoryHint: .isDirectory))
            }
        }
    }

    /// The numbers of Finder's ordinary windows on screen. The desktop is a Finder window too, on a level of its own.
    private static func finderWindows() -> Set<Int> {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: finderID).first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]]
        else { return [] }
        return Set(list.compactMap { window in
            guard window[kCGWindowOwnerPID] as? pid_t == finder.processIdentifier, window[kCGWindowLayer] as? Int == 0 else { return nil }
            return window[kCGWindowNumber] as? Int
        })
    }

    struct Refused: LocalizedError {
        var errorDescription: String? { forkText("macOS doesn’t let Strata Files control Finder.") }
        var recoverySuggestion: String? {
            forkText("Turn on Finder under Strata Files in System Settings ▸ Privacy & Security ▸ Automation, then try again.")
        }
    }

    /// Finder's Recents window shows no folder: it's a saved search inside Finder, and goes by that search's name.
    private static let recents = finderURL.appending(path: "Contents/Resources/MyLibraries/myDocuments.cannedSearch").path

    /// Closes Finder's folder windows and returns the folders they showed: `/` for the computer, `recents` for Recents. A
    /// window that shows anything else (AirDrop, the network) stays open.
    private static func closeWindows() async throws -> [String] {
        let script = """
            on run {recentsName, recentsPath}
            if application id "com.apple.finder" is not running then return ""
            set shown to {}
            tell application id "com.apple.finder"
                repeat with position from (count of Finder windows) to 1 by -1
                    set folderPath to ""
                    try
                        set folderPath to POSIX path of (target of Finder window position as alias)
                    on error
                        try
                            if target of Finder window position is computer container then set folderPath to "/"
                        end try
                        if folderPath is "" and name of Finder window position is recentsName then set folderPath to recentsPath
                    end try
                    if folderPath contains "myDocuments.cannedSearch" then set folderPath to recentsPath
                    if folderPath is not "" then
                        set end of shown to folderPath
                        close Finder window position
                    end if
                end repeat
            end tell
            set AppleScript's text item delimiters to character id 30
            return shown as text
            end run
            """
        let recents = recents
        let output = await OwnThread.run { () -> String? in
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(filePath: "/usr/bin/osascript")
            process.arguments = ["-e", script, FileManager.default.displayName(atPath: recents), recents]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        }
        guard let output else { throw Refused() }
        // osascript ends its output with a line break of its own.
        return output.dropLast(output.hasSuffix("\n") ? 1 : 0).split(separator: "\u{1E}").map(String.init)
    }
}

/// Settings ▸ General ▸ Instead of Finder.
struct FinderReplacementSection: View {
    @Binding var isFileViewer: Bool
    @State private var opensFolders = FinderReplacement.opensFolders
    @State private var takesWindows = FinderReplacement.shared.takesWindows
    @State private var opensAtLogin = FinderReplacement.opensAtLogin
    @State private var quitsFinder = FinderReplacement.shared.quitsFinder
    @State private var working = false

    private var replaces: Bool { isFileViewer && opensFolders && takesWindows && opensAtLogin }

    var body: some View {
        Section(forkText("Instead of Finder")) {
            toggle(forkText("Replace Finder with Strata Files"),
                   forkText("Turns on “Reveal in Finder” above and everything below except keeping Finder quit. Finder’s icon stays in the Dock: macOS doesn’t let it be removed."),
                   replaces) { on in
                isFileViewer = on
                FileViewer.setStrata(on)
                try await FinderReplacement.setOpensFolders(on)
                try FinderReplacement.setOpensAtLogin(on)
                try await FinderReplacement.shared.setTakesWindows(on)
            }
            toggle(forkText("Open folders from other apps"),
                   forkText("Folders opened by other apps, the Dock or the open command open here."), opensFolders) { on in
                try await FinderReplacement.setOpensFolders(on)
            }
            toggle(forkText("Take over Finder windows"),
                   forkText("Click Finder in the Dock or open a folder on the desktop, and it opens here; the Finder window closes. macOS asks once whether Strata Files may control Finder. AirDrop stays in Finder."), takesWindows) { on in
                try await FinderReplacement.shared.setTakesWindows(on)
            }
            toggle(forkText("Open at login"), nil, opensAtLogin) { on in
                try FinderReplacement.setOpensAtLogin(on)
            }
            toggle(forkText("Keep Finder quit"),
                   forkText("Finder draws the icons on the desktop, so they’re hidden while it’s quit. It comes back when you turn this off or quit Strata Files."), quitsFinder) { on in
                try await FinderReplacement.shared.setQuitsFinder(on)
            }
        }
        .disabled(working)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in read() }
    }

    private func toggle(_ title: String, _ caption: String?, _ value: Bool, _ set: @escaping @MainActor (Bool) async throws -> Void) -> some View {
        Toggle(isOn: Binding(get: { value }, set: { on in
            working = true
            Task {
                do { try await set(on) } catch { NSAlert(error: error).runModal() }
                read()
                working = false
            }
        })) {
            Text(verbatim: title)
            if let caption { Text(verbatim: caption) }
        }
    }

    /// What's true now: macOS can refuse a change, and each can be made elsewhere.
    private func read() {
        isFileViewer = FileViewer.isStrata
        opensFolders = FinderReplacement.opensFolders
        takesWindows = FinderReplacement.shared.takesWindows
        opensAtLogin = FinderReplacement.opensAtLogin
        quitsFinder = FinderReplacement.shared.quitsFinder
    }
}
