import AppKit

/// What Strata's floating panels use of Liquid Glass. macOS 26 supplies `NSGlassEffectView`; macOS 15 has none, and
/// gets a material of the same rounded shape.
protocol GlassSurface: NSView {
    var cornerRadius: CGFloat { get set }
    var contentView: NSView? { get set }
}

@available(macOS 26.0, *)
extension NSGlassEffectView: GlassSurface {}

enum Glass {
    static func surface() -> any GlassSurface {
        if #available(macOS 26.0, *) { return NSGlassEffectView() }
        return MaterialSurface()
    }
}

/// The popover material, clipped to rounded corners, holding one view that fills it.
final class MaterialSurface: NSVisualEffectView, GlassSurface {
    var cornerRadius: CGFloat = 0 {
        didSet {
            guard cornerRadius != oldValue else { return }
            maskImage = Self.mask(cornerRadius: cornerRadius)
        }
    }

    var contentView: NSView? {
        didSet {
            guard contentView !== oldValue else { return }
            oldValue?.removeFromSuperview()
            guard let contentView else { return }
            contentView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(contentView)
            NSLayoutConstraint.activate([
                contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
                contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
                contentView.topAnchor.constraint(equalTo: topAnchor),
                contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    init() {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .behindWindow
        state = .active
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // A see-through panel shows what is behind it. In an ordinary window the material lies over the window's own
        // content, as glass does: the filter capsule over the files.
        blendingMode = window.isOpaque ? .withinWindow : .behindWindow
    }

    /// A rounded rectangle that stretches between its corners, as `maskImage` expects.
    private nonisolated static func mask(cornerRadius radius: CGFloat) -> NSImage? {
        guard radius > 0 else { return nil }
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
