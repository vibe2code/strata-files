import AppKit

/// The bars on the edges of the main window's split view items: the status bar under the files, the sidebar's footer,
/// and a pane's notice or search scope under the toolbar.
///
/// macOS 26 attaches them natively (`NSSplitViewItemAccessoryViewController`). macOS 15 has no such accessories:
/// there each bar lies over its item's edge, and the item's safe area makes room for it, as a native attachment does.
/// The bars themselves are plain view controllers, so one class serves both.
final class SplitAccessories {
    private var bars: [EdgeBar] = []
    private var topBar: EdgeBar?
    private weak var top: NSViewController?
    private var viewsAreLoaded = false

    func attach(_ bar: NSViewController, below item: NSSplitViewItem) {
        if #available(macOS 26.0, *) {
            item.addBottomAlignedAccessoryViewController(NativeSplitAccessory.holding(bar))
        } else {
            let edgeBar = EdgeBar(bar, at: .bottom, of: item.viewController)
            bars.append(edgeBar)
            if viewsAreLoaded { edgeBar.install() }
        }
    }

    func show(_ bar: NSViewController?, above item: NSSplitViewItem) {
        guard top !== bar else { return }
        top = bar
        if #available(macOS 26.0, *) {
            item.topAlignedAccessoryViewControllers = bar.map { [NativeSplitAccessory.holding($0)] } ?? []
        } else {
            topBar?.remove()
            topBar = bar.map { EdgeBar($0, at: .top, of: item.viewController) }
            if viewsAreLoaded { topBar?.install() }
        }
    }

    /// The split view's items have their views: a bar attached before that goes in now.
    func splitViewDidLoad() {
        guard !viewsAreLoaded else { return }
        viewsAreLoaded = true
        for bar in bars { bar.install() }
        topBar?.install()
    }
}

/// macOS 26: the native accessory, showing a bar's own view so AppKit pads and tints it as it would the bar itself.
@available(macOS 26.0, *)
private final class NativeSplitAccessory: NSSplitViewItemAccessoryViewController {
    private static let holders = NSMapTable<NSViewController, NativeSplitAccessory>.weakToWeakObjects()
    private let bar: NSViewController

    /// One accessory per bar, for as long as something shows it: a bar shown again gets the same one back.
    static func holding(_ bar: NSViewController) -> NativeSplitAccessory {
        if let holder = holders.object(forKey: bar) { return holder }
        let holder = NativeSplitAccessory(bar)
        holders.setObject(holder, forKey: bar)
        return holder
    }

    private init(_ bar: NSViewController) {
        self.bar = bar
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    override func loadView() {
        view = bar.view
    }
}

/// macOS 15: a bar across the top or bottom edge of a view controller's view.
private final class EdgeBar {
    enum Edge { case top, bottom }

    private let bar: NSViewController
    private let edge: Edge
    private weak var owner: NSViewController?
    /// The bar's own parent, as AppKit's accessory container is on macOS 26: a themed bar colors its parent's bounds.
    private let holder = NSView()
    private var isInstalled = false

    init(_ bar: NSViewController, at edge: Edge, of owner: NSViewController) {
        self.bar = bar
        self.edge = edge
        self.owner = owner
    }

    func install() {
        guard !isInstalled, let owner else { return }
        isInstalled = true
        let parent = owner.view
        let content = bar.view
        content.removeFromSuperview()
        content.translatesAutoresizingMaskIntoConstraints = false
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(content)
        parent.addSubview(holder)
        let height = content.fittingSize.height
        var constraints = [
            content.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            content.topAnchor.constraint(equalTo: holder.topAnchor),
            content.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            holder.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            holder.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        ]
        switch edge {
        case .bottom:
            constraints.append(holder.bottomAnchor.constraint(equalTo: parent.bottomAnchor))
            parent.additionalSafeAreaInsets.bottom = height
        case .top:
            // Under the toolbar: the safe area starts where the bar ends.
            parent.additionalSafeAreaInsets.top = height
            constraints.append(holder.bottomAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.topAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    func remove() {
        guard isInstalled else { return }
        isInstalled = false
        holder.removeFromSuperview()
        bar.view.removeFromSuperview()
        guard let owner else { return }
        switch edge {
        case .bottom: owner.view.additionalSafeAreaInsets.bottom = 0
        case .top: owner.view.additionalSafeAreaInsets.top = 0
        }
    }
}
