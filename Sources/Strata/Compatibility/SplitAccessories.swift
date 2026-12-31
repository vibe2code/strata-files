import AppKit

/// The bars on the edges of the main window's split view items: the status bar under the files, the sidebar's footer,
/// and a pane's notice or search scope under the toolbar.
///
/// macOS 26 attaches them natively (`NSSplitViewItemAccessoryViewController`). macOS 15 has no such accessories:
/// there each bar lies over its item's edge, and the item's safe area makes room for it, as a native attachment does.
/// The bars themselves are plain view controllers (`SplitAccessoryBar`), so one class serves both.
final class SplitAccessories {
    private var bars: [EdgeBar] = []
    private var topBar: EdgeBar?
    private weak var top: SplitAccessoryBar?
    private var viewsAreLoaded = false

    func attach(_ bar: SplitAccessoryBar, below item: NSSplitViewItem) {
        if #available(macOS 26.0, *) {
            item.addBottomAlignedAccessoryViewController(NativeSplitAccessory.holding(bar))
        } else {
            // A sidebar's rows scroll under its footer: the footer needs the sidebar's own material behind it.
            let edgeBar = EdgeBar(bar, at: .bottom, of: item.viewController, material: item.behavior == .sidebar ? .sidebar : nil)
            bars.append(edgeBar)
            if viewsAreLoaded { edgeBar.install() }
        }
    }

    func show(_ bar: SplitAccessoryBar?, above item: NSSplitViewItem) {
        guard top !== bar else { return }
        top?.attachment = nil
        top = bar
        if #available(macOS 26.0, *) {
            item.topAlignedAccessoryViewControllers = bar.map { [NativeSplitAccessory.holding($0)] } ?? []
        } else {
            topBar?.remove()
            topBar = bar.map { EdgeBar($0, at: .top, of: item.viewController, material: nil) }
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

/// A bar that `SplitAccessories` attaches to a split view item, with what the app's bars use of the native accessory.
class SplitAccessoryBar: NSViewController {
    /// A hidden bar gives its space back to the item, as the native accessory's `isHidden` does.
    var isHidden = false {
        didSet {
            guard isHidden != oldValue else { return }
            if let attachment { attachment(isHidden) } else if isViewLoaded { view.isHidden = isHidden }
        }
    }

    /// Hides the bar where it is attached; nil while it isn't attached to an item, as in a pane's header.
    fileprivate var attachment: ((Bool) -> Void)?
}

/// macOS 26: the native accessory, showing a bar's own view so AppKit pads and tints it as it would the bar itself.
@available(macOS 26.0, *)
private final class NativeSplitAccessory: NSSplitViewItemAccessoryViewController {
    private static let holders = NSMapTable<SplitAccessoryBar, NativeSplitAccessory>.weakToWeakObjects()
    private let bar: SplitAccessoryBar

    /// One accessory per bar, for as long as something shows it: a bar shown again gets the same one back.
    static func holding(_ bar: SplitAccessoryBar) -> NativeSplitAccessory {
        let holder = holders.object(forKey: bar) ?? NativeSplitAccessory(bar)
        holders.setObject(holder, forKey: bar)
        holder.isHidden = bar.isHidden
        bar.attachment = { [weak holder] hidden in holder?.isHidden = hidden }
        return holder
    }

    private init(_ bar: SplitAccessoryBar) {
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

    private let bar: SplitAccessoryBar
    private let edge: Edge
    private weak var owner: NSViewController?
    /// The bar's own parent, as AppKit's accessory container is on macOS 26: a themed bar colors its parent's bounds.
    private let holder: NSView
    private var isInstalled = false
    private var height: CGFloat = 0

    init(_ bar: SplitAccessoryBar, at edge: Edge, of owner: NSViewController, material: NSVisualEffectView.Material?) {
        self.bar = bar
        self.edge = edge
        self.owner = owner
        if let material {
            let backdrop = NSVisualEffectView()
            backdrop.material = material
            backdrop.blendingMode = .behindWindow
            holder = backdrop
        } else {
            holder = NSView()
        }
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
        content.isHidden = false
        height = content.fittingSize.height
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
        case .top:
            // Under the toolbar: the safe area starts where the bar ends.
            constraints.append(holder.bottomAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.topAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        show(!bar.isHidden)
        bar.attachment = { [weak self] hidden in self?.show(!hidden) }
    }

    /// A hidden bar gives its space back.
    private func show(_ shown: Bool) {
        guard isInstalled, let owner else { return }
        holder.isHidden = !shown
        switch edge {
        case .bottom: owner.view.additionalSafeAreaInsets.bottom = shown ? height : 0
        case .top: owner.view.additionalSafeAreaInsets.top = shown ? height : 0
        }
    }

    func remove() {
        guard isInstalled else { return }
        show(false)
        isInstalled = false
        bar.attachment = nil
        holder.removeFromSuperview()
        bar.view.removeFromSuperview()
    }
}
