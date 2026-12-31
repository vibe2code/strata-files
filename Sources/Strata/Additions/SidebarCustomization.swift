import AppKit

/// What you changed in the sidebar beyond upstream's own settings (which hide sections and disks, order sections and keep
/// the favorites): names, icons, the order of rows, any row hidden, and sections of your own.
nonisolated struct SidebarCustomization: Codable, Equatable {
    /// A section you made: a title and the folders in it.
    struct Group: Codable, Equatable {
        var id: String
        var title: String
        var folders: [String]
    }

    /// By `key(for:in:)`; a section's title is under its ID.
    var titles: [String: String] = [:]
    var symbols: [String: String] = [:]
    /// Rows hidden here: ones upstream has no way to hide.
    var hidden: Set<String> = []
    /// Section ID to its rows, in your order. Rows it doesn't name come after them.
    var order: [String: [String]] = [:]
    var groups: [Group] = []

    static let groupPrefix = "group:"

    static func isGroup(_ sectionID: String) -> Bool { sectionID.hasPrefix(groupPrefix) }

    mutating func removeGroup(_ id: String) {
        groups.removeAll { $0.id == id }
        titles[id] = nil
        order[id] = nil
        for key in titles.keys where key.hasPrefix(id + "|") { titles[key] = nil }
        for key in symbols.keys where key.hasPrefix(id + "|") { symbols[key] = nil }
        hidden = hidden.filter { !$0.hasPrefix(id + "|") }
    }
}

extension Prefs {
    private static let sidebarCustomizationKey = "sidebarCustomization"

    var sidebarCustomization: SidebarCustomization {
        get {
            defaults.data(forKey: Self.sidebarCustomizationKey)
                .flatMap { try? JSONDecoder().decode(SidebarCustomization.self, from: $0) } ?? SidebarCustomization()
        }
        set {
            guard newValue != sidebarCustomization else { return }
            if newValue == SidebarCustomization() {
                defaults.removeObject(forKey: Self.sidebarCustomizationKey)
            } else {
                defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.sidebarCustomizationKey)
            }
            // Every window's sidebar is built again, as when a row is hidden.
            notifications.post(name: .sidebarHiddenChanged, object: self)
        }
    }
}

extension SidebarItem {
    /// Names the row in its section, whatever it's called and wherever it stands.
    var rowKey: String {
        if let hideKey { return hideKey }
        if let tagName { return "tag:" + tagName }
        return switch target {
        case .folder(let url): Self.hideKey(forFolder: url)
        case .search(let search): "search:" + search.name
        case .workspace(let name): "workspace:" + name
        case .server(let id): "server:" + id
        case .share(let share): "share:" + share.address.string
        case .tags: Self.allTagsKey
        case .recents: Self.recentsKey
        case .duplicates: Self.duplicatesKey
        case .largeFiles: Self.largeFilesKey
        case .containers: Self.containersKey
        }
    }

    func key(in sectionID: String) -> String { sectionID + "|" + rowKey }
}

extension SidebarViewController {
    /// The sections as shown: `sections` with your changes, and the sections you made.
    func customized(_ sections: [SidebarSection]) -> [SidebarSection] {
        let changes = preferences.sidebarCustomization
        upstreamSectionTitles = Dictionary(sections.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        allSections = (sections + changes.groups.map { group in
            SidebarSection(id: group.id, title: group.title, items: group.folders.compactMap { path in
                // A folder that is gone is left out until it's back, as a favorite is.
                guard services.places.isFolder(path) != false else { return nil }
                let url = URL(filePath: path, directoryHint: .isDirectory)
                return SidebarItem(Place(title: services.places.name(url), url: url, symbol: "folder"))
            })
        }).map { section in
            for item in section.items {
                let key = item.key(in: section.id)
                if let title = changes.titles[key] {
                    item.originalTitle = item.title
                    item.title = title
                }
                if let symbol = changes.symbols[key] { item.symbol = symbol }
            }
            var items = section.items
            if let order = changes.order[section.id] {
                let places = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                items = items.enumerated().sorted {
                    (places[$0.element.rowKey] ?? order.count, $0.offset) < (places[$1.element.rowKey] ?? order.count, $1.offset)
                }.map(\.element)
            }
            return SidebarSection(id: section.id, title: changes.titles[section.id] ?? section.title, items: items, isEnabled: section.isEnabled)
        }
        guard !changes.hidden.isEmpty else { return allSections }
        return allSections.map { section in
            SidebarSection(id: section.id, title: section.title,
                           items: section.items.filter { !changes.hidden.contains($0.key(in: section.id)) }, isEnabled: section.isEnabled)
        }
    }

    // MARK: - The context menu

    private final class Row {
        let item: SidebarItem
        let section: SidebarSection
        init(_ item: SidebarItem, _ section: SidebarSection) { self.item = item; self.section = section }
    }

    /// Rename, hide and remove for any row, under what upstream offers for it.
    func addCustomizationItems(_ item: SidebarItem, in section: SidebarSection, to menu: NSMenu) {
        let row = Row(item, section)
        func add(_ title: String, _ action: Selector) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.representedObject = row
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        add(forkText("Rename in Sidebar…"), #selector(renameRow(_:)))
        if SidebarCustomization.isGroup(section.id) {
            add(forkText("Remove from “\(section.title)”"), #selector(removeRowFromGroup(_:)))
        } else if item.hideKey == nil {
            add(forkText("Hide “\(item.title)”"), #selector(hideRow(_:)))
        }
    }

    func addEditSidebarItem(to menu: NSMenu) {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: forkText("Edit Sidebar…"), action: #selector(editSidebar(_:)), keyEquivalent: "").target = self
    }

    @objc func editSidebar(_ sender: Any?) { SidebarEditorWindowController.show(for: self) }

    @objc private func renameRow(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? Row, let window = view.window else { return }
        let preferences = preferences
        Self.askForName(row.item.title, original: row.item.originalTitle ?? row.item.title, in: window) { name in
            preferences.sidebarCustomization.titles[row.item.key(in: row.section.id)] = name
        }
    }

    @objc private func hideRow(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? Row else { return }
        preferences.sidebarCustomization.hidden.insert(row.item.key(in: row.section.id))
    }

    @objc private func removeRowFromGroup(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? Row, let path = row.item.url?.path else { return }
        preferences.removeFolder(path, fromSidebarGroup: row.section.id)
    }

    /// Asks for a name in the sidebar. An empty one, or `original`, brings the row's own name back (nil).
    static func askForName(_ current: String, original: String, in window: NSWindow, _ rename: @escaping (String?) -> Void) {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = forkText("Name in the sidebar")
        alert.informativeText = forkText("Only the sidebar shows this name: the item itself isn’t renamed. Leave it empty for “\(original)”.")
        alert.addButton(withTitle: String(localized: "Rename"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = current
        field.placeholderString = original
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            rename(name.isEmpty || name == original ? nil : name)
        }
    }

    // MARK: - Drops

    /// Folders dragged onto a section you made, or between its rows, are added to it. Nil for anything else.
    func groupDrop(_ info: NSDraggingInfo, item: Any?, index: Int) -> (id: String, at: Int, folders: [URL])? {
        guard info.draggingPasteboard.string(forType: .sidebarSection) == nil,
              let section = item as? SidebarSection, SidebarCustomization.isGroup(section.id) else { return nil }
        let copies = services.copies, facts = DragFacts.of(info)
        var urls = FileDrop.urls(info, copies: copies).filter {
            !ReadOnlyCopies.contains($0, copies: copies) && (facts.isPlainFolder($0) || $0.hasDirectoryPath)
        }
        if let path = info.draggingPasteboard.string(forType: .sidebarFavorite), !path.isEmpty {
            urls = [URL(filePath: path, directoryHint: .isDirectory)]
        }
        guard !urls.isEmpty else { return nil }
        return (section.id, index == NSOutlineViewDropOnItemIndex ? section.items.count : index, urls)
    }
}

extension Prefs {
    /// Adds folders to a section you made; ones already there move.
    func addFolders(_ folders: [URL], toSidebarGroup id: String, at index: Int? = nil) {
        var changes = sidebarCustomization
        guard let group = changes.groups.firstIndex(where: { $0.id == id }) else { return }
        let paths = folders.map(\.lexicallyStandardized.path)
        var kept = changes.groups[group].folders
        let anchor = index.flatMap { kept.dropFirst(max(0, $0)).first { !paths.contains($0) } }
        kept.removeAll(where: paths.contains)
        kept.insert(contentsOf: paths, at: anchor.flatMap { anchor in kept.firstIndex(of: anchor) } ?? kept.count)
        changes.groups[group].folders = kept
        changes.order[id] = nil
        sidebarCustomization = changes
    }

    func removeFolder(_ path: String, fromSidebarGroup id: String) {
        guard let group = sidebarCustomization.groups.firstIndex(where: { $0.id == id }) else { return }
        sidebarCustomization.groups[group].folders.removeAll { URL(filePath: $0).lexicallyStandardized.path == path }
    }
}
