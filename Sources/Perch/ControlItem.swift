import AppKit

/// A status item used either as the app's own icon or as a section divider.
///
/// Expanding a divider to `Length.expanded` pushes every item to its left past the
/// screen edge — this is the entire hiding mechanism, and it needs no permissions.
@MainActor
final class ControlItem: NSObject {
    /// How a control item occupies the menu bar.
    ///
    /// A divider is never removed from the bar to hide it: removing a status item
    /// takes its window with it, and the rest of the app needs that window's frame
    /// to know where the sections divide. `discreet` shrinks it instead.
    enum Presentation {
        /// A 10000pt spacer that pushes everything to its left off screen.
        case expanded
        /// Normal width, showing the chevron.
        case marker
        /// A 1pt sliver, present but effectively invisible.
        case discreet
    }

    private enum Length {
        static let standard = NSStatusItem.variableLength
        static let expanded: CGFloat = 10_000
        static let discreet: CGFloat = 1
    }

    var onClick: ((NSEvent) -> Void)?

    private let statusItem: NSStatusItem
    private let autosaveName: String
    private var currentImage: NSImage?
    private(set) var presentation = Presentation.marker

    var windowID: CGWindowID? {
        guard let number = statusItem.button?.window?.windowNumber, number > 0 else { return nil }
        return CGWindowID(number)
    }

    /// Frame in CoreGraphics display coordinates, so it can be compared directly
    /// against the frames of other apps' items.
    var frame: CGRect? { windowID.flatMap(CGS.frame(of:)) }

    init(autosaveName: String, defaultPosition: CGFloat?, image: NSImage?) {
        if let defaultPosition, StatusItemDefaults.preferredPosition(autosaveName) == nil {
            StatusItemDefaults.setPreferredPosition(defaultPosition, autosaveName)
        }
        self.statusItem = NSStatusBar.system.statusItem(withLength: Length.standard)
        self.autosaveName = autosaveName
        self.currentImage = image
        super.init()

        statusItem.autosaveName = autosaveName
        if let button = statusItem.button {
            button.image = image
            button.target = self
            button.action = #selector(buttonClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    func setPresentation(_ presentation: Presentation) {
        guard self.presentation != presentation, let button = statusItem.button else { return }
        self.presentation = presentation
        switch presentation {
        case .expanded:
            // Must not look or behave like a button: it is a 10000pt spacer whose
            // visible portion is off screen.
            button.image = nil
            button.cell?.isEnabled = false
            button.isHighlighted = false
            statusItem.length = Length.expanded
        case .marker:
            button.cell?.isEnabled = true
            button.image = currentImage
            statusItem.length = Length.standard
        case .discreet:
            button.image = nil
            button.cell?.isEnabled = false
            button.isHighlighted = false
            statusItem.length = Length.discreet
        }
    }

    func setImage(_ image: NSImage?) {
        currentImage = image
        guard presentation == .marker else { return }
        statusItem.button?.image = image
    }

    /// Adds or removes the item from the menu bar. AppKit clears the stored position
    /// on removal, so it is cached and written back.
    func setPresent(_ present: Bool) {
        guard statusItem.isVisible != present else { return }
        let cached = StatusItemDefaults.preferredPosition(autosaveName)
        statusItem.isVisible = present
        StatusItemDefaults.setPreferredPosition(cached, autosaveName)
    }

    func showMenu(_ menu: NSMenu) {
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func buttonClicked() {
        guard let event = NSApp.currentEvent else { return }
        onClick?(event)
    }
}
