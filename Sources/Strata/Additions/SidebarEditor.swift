import AppKit
import SwiftUI

/// Edit Sidebar…: every section and row of the sidebar in one list, hidden ones too. A change shows in the sidebar at once.
final class SidebarEditorWindowController: NSWindowController, NSWindowDelegate {
    private static var shown: SidebarEditorWindowController?
    private let model: SidebarEditorModel

    static func show(for sidebar: SidebarViewController) {
        if let shown {
            shown.model.sidebar = sidebar
            shown.model.reload()
            shown.showWindow(nil)
            return
        }
        let controller = SidebarEditorWindowController(sidebar)
        shown = controller
        controller.window?.center()
        controller.showWindow(nil)
    }

    private init(_ sidebar: SidebarViewController) {
        model = SidebarEditorModel(sidebar)
        let window = NSWindow(contentViewController: NSHostingController(rootView: SidebarEditorView(model: model)))
        window.title = forkText("Edit Sidebar")
        window.styleMask = [.titled, .closable, .resizable]
        window.collectionBehavior = [.auxiliary, .moveToActiveSpace, .fullScreenAuxiliary]
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 460, height: 620))
        window.contentMinSize = NSSize(width: 400, height: 320)
        super.init(window: window)
        window.delegate = self
        model.window = window
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) { Self.shown = nil }
}

/// The sidebar being edited, as rows. It's read again after every change, from the sidebar itself.
final class SidebarEditorModel: ObservableObject {
    struct Row: Identifiable {
        let id: String
        let item: SidebarItem
        let sectionID: String
        let isVisible: Bool
        let canRemove: Bool
    }

    struct Section: Identifiable {
        let id: String
        let title: String
        let isVisible: Bool
        let rows: [Row]
        var isGroup: Bool { SidebarCustomization.isGroup(id) }
        /// Folders can be added to it.
        var takesFolders: Bool { isGroup || id == SidebarEditorModel.favoritesID }
    }

    static let favoritesID = "favorites"

    weak var sidebar: SidebarViewController?
    weak var window: NSWindow?
    private let preferences: Prefs
    private let services: BrowserServices
    @Published private(set) var sections: [Section] = []

    init(_ sidebar: SidebarViewController) {
        self.sidebar = sidebar
        services = sidebar.services
        preferences = sidebar.preferences
        for name in [Notification.Name.sidebarHiddenChanged, .sidebarSectionOrderChanged, .sidebarDevicesChanged, .favoritesChanged,
                     .savedSearchesChanged, .workspacesChanged] {
            preferences.notifications.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .placesChecked, object: nil)
        reload()
    }

    /// The sidebar hears of the change too, and may hear of it later.
    @objc private func changed() {
        Task { [weak self] in self?.reload() }
    }

    func reload() {
        guard let sidebar else { return }
        let hiddenSections = preferences.hiddenSidebarSections, hiddenItems = preferences.hiddenSidebarItems
        let hiddenRows = preferences.sidebarCustomization.hidden
        let all = sidebar.allSections.filter(\.isEnabled)
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let order = (sidebar.layout.visible.map(\.id) + preferences.sidebarSectionOrder + all.map(\.id)).filter { byID[$0] != nil && seen.insert($0).inserted }
        // Hidden and empty sections keep the place the saved order gives them.
        let saved = preferences.sidebarSectionOrder.isEmpty ? all.map(\.id) : preferences.sidebarSectionOrder
        let places = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = order.enumerated().sorted { (places[$0.element] ?? .max, $0.offset) < (places[$1.element] ?? .max, $1.offset) }.map(\.element)
        sections = ordered.compactMap { byID[$0] }.map { section in
            Section(id: section.id, title: section.title, isVisible: !hiddenSections.contains(section.id), rows: section.items.map { item in
                let key = item.key(in: section.id)
                let isVisible = item.hideKey.map { !hiddenItems.contains($0) } ?? !hiddenRows.contains(key)
                return Row(id: key, item: item, sectionID: section.id, isVisible: isVisible, canRemove: canRemove(item, from: section.id))
            })
        }
    }

    private func canRemove(_ item: SidebarItem, from section: String) -> Bool {
        if SidebarCustomization.isGroup(section) { return true }
        if section == Self.favoritesID { return item.url != nil }
        if case .search = item.target { return item.tagName == nil }
        return false
    }

    // MARK: - Changes

    func show(_ section: Section, _ visible: Bool) {
        if visible { preferences.hiddenSidebarSections.remove(section.id) } else { preferences.hiddenSidebarSections.insert(section.id) }
    }

    func show(_ row: Row, _ visible: Bool) {
        if let key = row.item.hideKey {
            if visible { preferences.hiddenSidebarItems.remove(key) } else { preferences.hiddenSidebarItems.insert(key) }
        } else if visible {
            preferences.sidebarCustomization.hidden.remove(row.id)
        } else {
            preferences.sidebarCustomization.hidden.insert(row.id)
        }
    }

    func move(_ section: Section, by step: Int) {
        var ids = sections.map(\.id)
        guard let index = ids.firstIndex(of: section.id), ids.indices.contains(index + step) else { return }
        ids.swapAt(index, index + step)
        preferences.sidebarSectionOrder = ids
    }

    func move(_ rows: IndexSet, to gap: Int, in section: Section) {
        if section.id == Self.favoritesID {
            // Recents stays first; the folders keep upstream's own order, which dragging in the sidebar changes too.
            let before = section.rows.prefix { $0.item.url == nil }.count
            let urls = rows.compactMap { section.rows[$0].item.url }
            guard !urls.isEmpty else { return }
            Task { [preferences, services] in
                await Places.addFavorites(urls, at: max(0, gap - before), preferences: preferences, checks: services.places)
            }
            return
        }
        var keys = section.rows.map(\.item.rowKey)
        keys.move(fromOffsets: rows, toOffset: gap)
        preferences.sidebarCustomization.order[section.id] = keys
    }

    func setSymbol(_ symbol: String?, for row: Row) { preferences.sidebarCustomization.symbols[row.id] = symbol }

    func rename(_ row: Row) {
        guard let window else { return }
        SidebarViewController.askForName(row.item.title, original: row.item.originalTitle ?? row.item.title, in: window) { [preferences] name in
            preferences.sidebarCustomization.titles[row.id] = name
        }
    }

    func rename(_ section: Section) {
        guard let window else { return }
        let own = preferences.sidebarCustomization.groups.first { $0.id == section.id }?.title ?? sidebar?.upstreamSectionTitles[section.id]
        SidebarViewController.askForName(section.title, original: own ?? section.title, in: window) { [preferences] name in
            if let group = preferences.sidebarCustomization.groups.firstIndex(where: { $0.id == section.id }) {
                if let name { preferences.sidebarCustomization.groups[group].title = name }
            } else {
                preferences.sidebarCustomization.titles[section.id] = name
            }
        }
    }

    func remove(_ row: Row) {
        if SidebarCustomization.isGroup(row.sectionID) {
            if let path = row.item.url?.path { preferences.removeFolder(path, fromSidebarGroup: row.sectionID) }
        } else if case .search(let search) = row.item.target {
            services.savedSearches.remove(search)
        } else if let url = row.item.url {
            Places.removeFavorite(url, preferences: preferences, checks: services.places)
        }
    }

    func remove(_ section: Section) {
        preferences.sidebarCustomization.removeGroup(section.id)
        preferences.sidebarSectionOrder.removeAll { $0 == section.id }
    }

    func addSection() {
        chooseFolders(forkText("Choose the folders for the new section.")) { [preferences] folders in
            let id = SidebarCustomization.groupPrefix + UUID().uuidString
            preferences.sidebarCustomization.groups.append(.init(id: id, title: forkText("New Section"), folders: folders.map(\.lexicallyStandardized.path)))
        }
    }

    func addFolders(to section: Section) {
        chooseFolders(forkText("Choose folders to add to “\(section.title)”.")) { [preferences, services] folders in
            if section.isGroup { return preferences.addFolders(folders, toSidebarGroup: section.id) }
            Task { await Places.addFavorites(folders, preferences: preferences, checks: services.places) }
        }
    }

    private func chooseFolders(_ message: String, _ chosen: @escaping ([URL]) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = message
        panel.prompt = forkText("Add")
        panel.beginSheetModal(for: window) { response in
            if response == .OK, !panel.urls.isEmpty { chosen(panel.urls) }
        }
    }

    func reset() {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = forkText("Bring back the original sidebar?")
        alert.informativeText = forkText("Your names, icons, order, hidden rows, favorites and sections are removed from the sidebar. The folders themselves stay.")
        alert.addButton(withTitle: forkText("Bring Back")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [preferences] response in
            guard response == .alertFirstButtonReturn else { return }
            preferences.sidebarCustomization = SidebarCustomization()
            preferences.hiddenSidebarSections = []
            preferences.hiddenSidebarItems = []
            preferences.sidebarSectionOrder = []
            preferences.favoritePaths = nil
        }
    }
}

private struct SidebarEditorView: View {
    @ObservedObject var model: SidebarEditorModel

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(model.sections) { section in
                    Section {
                        ForEach(section.rows) { row in SidebarEditorRow(model: model, row: row) }
                            .onMove { model.move($0, to: $1, in: section) }
                    } header: {
                        SidebarEditorHeader(model: model, section: section)
                    }
                }
            }
            Divider()
            HStack {
                Button(forkText("New Section…")) { model.addSection() }
                Spacer()
                Button(forkText("Bring Back Original…")) { model.reset() }
            }
            .padding(12)
        }
        .frame(minWidth: 400, minHeight: 320)
    }
}

private struct SidebarEditorHeader: View {
    @ObservedObject var model: SidebarEditorModel
    let section: SidebarEditorModel.Section

    var body: some View {
        HStack(spacing: 6) {
            Toggle(isOn: Binding(get: { section.isVisible }, set: { model.show(section, $0) })) {
                Text(verbatim: section.title).font(.headline)
            }
            Spacer()
            if section.takesFolders {
                EditorButton("plus", forkText("Add folders")) { model.addFolders(to: section) }
            }
            EditorButton("pencil", forkText("Rename")) { model.rename(section) }
            EditorButton("chevron.up", forkText("Move up")) { model.move(section, by: -1) }
                .disabled(section.id == model.sections.first?.id)
            EditorButton("chevron.down", forkText("Move down")) { model.move(section, by: 1) }
                .disabled(section.id == model.sections.last?.id)
            if section.isGroup {
                EditorButton("minus.circle", forkText("Delete section")) { model.remove(section) }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct SidebarEditorRow: View {
    @ObservedObject var model: SidebarEditorModel
    let row: SidebarEditorModel.Row
    @State private var choosesSymbol = false

    var body: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { row.isVisible }, set: { model.show(row, $0) })) { EmptyView() }
                .labelsHidden()
                .accessibilityLabel(row.item.title)
            Button { choosesSymbol = true } label: {
                Image(systemName: row.item.symbol)
                    .foregroundStyle(row.item.tint.map(Color.init(nsColor:)) ?? .primary)
                    .frame(width: 20)
            }
            .buttonStyle(.borderless)
            .help(forkText("Change icon"))
            .accessibilityLabel(forkText("Change icon"))
            .popover(isPresented: $choosesSymbol) {
                SidebarSymbolPicker(current: row.item.symbol) { symbol in
                    choosesSymbol = false
                    model.setSymbol(symbol, for: row)
                }
            }
            Text(verbatim: row.item.title)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(row.isVisible ? .primary : .secondary)
                .help(row.item.url?.path ?? row.item.title)
            Spacer()
            EditorButton("pencil", forkText("Rename")) { model.rename(row) }
            if row.canRemove {
                EditorButton("minus.circle", forkText("Remove")) { model.remove(row) }
            }
        }
    }
}

private struct EditorButton: View {
    let symbol: String
    let title: String
    let action: () -> Void

    init(_ symbol: String, _ title: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
    }
}

/// Common symbols, and a field for the name of any other.
private struct SidebarSymbolPicker: View {
    private static let symbols = [
        "folder", "folder.fill", "star", "heart", "house", "bookmark", "flag", "tag", "doc", "doc.text", "tray", "archivebox",
        "photo", "camera", "film", "tv", "music.note", "mic", "headphones", "book", "briefcase", "graduationcap", "building.2", "cart",
        "creditcard", "gift", "calendar", "clock", "bell", "person", "person.2", "globe", "map", "airplane", "car", "gamecontroller",
        "hammer", "wrench.and.screwdriver", "terminal", "chevron.left.forwardslash.chevron.right", "cube", "shippingbox", "puzzlepiece", "lightbulb",
        "bolt", "flame", "leaf", "pawprint", "paintbrush", "paintpalette", "scissors", "lock", "key", "desktopcomputer", "laptopcomputer", "iphone",
        "externaldrive", "internaldrive", "server.rack", "network", "cloud", "arrow.down.circle", "square.grid.2x2", "trash",
    ]

    let current: String
    let choose: (String?) -> Void
    @State private var typed = ""

    private var typedSymbol: String? {
        let name = typed.trimmingCharacters(in: .whitespaces)
        return !name.isEmpty && NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil ? name : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: SwiftUI.GridItem(.fixed(28), spacing: 4), count: 8), spacing: 4) {
                ForEach(Self.symbols, id: \.self) { symbol in
                    Button { choose(symbol) } label: {
                        Image(systemName: symbol)
                            .frame(width: 28, height: 26)
                            .background(symbol == current ? Color.accentColor.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(symbol)
                }
            }
            HStack {
                TextField(forkText("SF Symbols name"), text: $typed).textFieldStyle(.roundedBorder)
                Button(forkText("Use")) { choose(typedSymbol) }.disabled(typedSymbol == nil)
            }
            Button(forkText("Original icon")) { choose(nil) }
        }
        .padding(12)
        .frame(width: 280)
    }
}
