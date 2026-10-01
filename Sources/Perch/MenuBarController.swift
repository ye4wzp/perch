import AppKit
import os

/// Owns the app icon and the section dividers, drives the hide/show state, and
/// keeps the menu bar matching the pinned list.
///
/// Layout, left to right: [always-hidden items] AH · [hidden items] H · [visible items] S
/// A higher preferred position places an item further left, so S=0, H=1, AH=2.
@MainActor
final class MenuBarController {
    struct ItemRow: Identifiable {
        let id: String
        let name: String
        let icon: NSImage?
        let isPinned: Bool
        let isMovable: Bool
    }

    private enum Autosave {
        static let icon = "SItem"
        static let hidden = "HItem"
        static let alwaysHidden = "AHItem"
    }

    private let icon: ControlItem
    private let hiddenDivider: ControlItem
    private var alwaysHiddenDivider: ControlItem?

    private var showingHidden = false
    private var showingAlwaysHidden = false
    private var rehideTimer: Timer?
    private var scanTimer: Timer?
    private var profileTimer: Timer?
    private var knownWindowIDs: Set<CGWindowID> = []
    private var isEnforcing = false
    private var isTempShowing = false
    private lazy var settingsWindow = SettingsWindow(controller: self)
    private lazy var bar = PerchBar(
        onSelect: { [weak self] in self?.activate($0, button: $1) },
        onDismiss: { [weak self] in self?.icon.setImage(Icons.collapsed) }
    )

    init() {
        icon = ControlItem(autosaveName: Autosave.icon, defaultPosition: 0, image: Icons.collapsed)
        hiddenDivider = ControlItem(autosaveName: Autosave.hidden, defaultPosition: 1, image: Icons.divider)

        icon.onClick = { [weak self] in self?.handleClick($0) }
        hiddenDivider.onClick = { [weak self] in self?.handleClick($0) }

        if Settings.alwaysHiddenEnabled {
            makeAlwaysHiddenDivider()
        }

        // Collapsing on first launch would make every icon vanish before the user
        // has placed the divider, so start revealed and explain the gesture once.
        if Settings.didOnboard {
            apply()
        } else {
            Settings.didOnboard = true
            showingHidden = true
            apply()
            DispatchQueue.main.async { [weak self] in self?.showSettings() }
        }

        DispatchQueue.main.async { [weak self] in self?.start() }
    }

    private func start() {
        adoptArrangementIfNeeded()
        repairOrderIfNeeded()
        knownWindowIDs = Set(CGS.menuBarWindowIDs(onScreenOnly: false))
        enforce()
        // Status items appear well after their app launches, so poll rather than
        // listening for NSWorkspace launch notifications.
        scanTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scanForNewItems() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleProfileSwitch() }
        }
    }

    // MARK: - Layout profiles

    /// Plugging a display in fires this notification several times, and the menu
    /// bar keeps reflowing for a moment afterwards — adopting or enforcing during
    /// that window would capture a layout that is still in motion.
    private func scheduleProfileSwitch() {
        profileTimer?.invalidate()
        profileTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.switchProfileIfNeeded() }
        }
    }

    private func switchProfileIfNeeded() {
        guard ProfileStore.shared.refreshActive() else { return }
        Logger.perch.notice("profile switched to \(ProfileStore.shared.active?.name ?? "", privacy: .public)")
        // A never-seen display setup inherits the arrangement carried over from the
        // previous one instead of starting empty.
        adoptArrangementIfNeeded()
        knownWindowIDs = Set(CGS.menuBarWindowIDs(onScreenOnly: false))
        enforce()
    }

    // MARK: - State

    private func setShowing(hidden: Bool, alwaysHidden: Bool) {
        showingHidden = hidden
        showingAlwaysHidden = hidden && alwaysHidden
        apply()
        scheduleRehide()
    }

    private func apply() {
        icon.setImage(showingHidden ? Icons.expanded : Icons.collapsed)
        let idle: ControlItem.Presentation = Settings.showDividers ? .marker : .discreet
        hiddenDivider.setPresentation(!showingHidden && canCollapse ? .expanded : idle)
        alwaysHiddenDivider?.setPresentation(!showingAlwaysHidden && canCollapse ? .expanded : idle)
    }

    /// Collapsing while the toggle icon sits left of a divider would push the
    /// toggle off screen, and an expanded divider is not clickable — the app would
    /// become unreachable, and stay that way across restarts because positions
    /// persist. Refuse to collapse until the order is repaired.
    private var canCollapse: Bool {
        guard let iconFrame = icon.frame, let dividerFrame = hiddenDivider.frame else { return true }
        return iconFrame.minX >= dividerFrame.maxX
    }

    private func repairOrderIfNeeded() {
        guard !canCollapse, canManage, !isEnforcing, !isTempShowing else { return }
        guard
            let iconID = icon.windowID,
            let dividerID = hiddenDivider.windowID,
            let iconItem = MenuBarItem(windowID: iconID),
            let divider = MenuBarItem(windowID: dividerID)
        else {
            return
        }
        Task {
            do {
                try await MenuBarItemMover.move(iconItem, .rightOf(divider))
            } catch {
                Logger.perch.error("order repair failed: \(error.localizedDescription, privacy: .public)")
            }
            apply()
        }
    }

    /// Re-reads settings the UI may have changed.
    func applySettings() {
        if Settings.alwaysHiddenEnabled {
            if alwaysHiddenDivider == nil { makeAlwaysHiddenDivider() }
        } else {
            alwaysHiddenDivider?.setPresent(false)
            alwaysHiddenDivider = nil
            showingAlwaysHidden = false
        }
        apply()
        scheduleRehide()
    }

    private func makeAlwaysHiddenDivider() {
        let item = ControlItem(
            autosaveName: Autosave.alwaysHidden,
            defaultPosition: 2,
            image: Icons.smallDivider
        )
        item.onClick = { [weak self] in self?.handleClick($0) }
        alwaysHiddenDivider = item
    }

    // MARK: - Input

    private func handleClick(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .rightMouseUp || flags.contains(.control) {
            icon.showMenu(makeMenu())
        } else if flags.contains(.option), alwaysHiddenDivider != nil {
            setShowing(hidden: true, alwaysHidden: !showingAlwaysHidden)
        } else if Settings.useBar {
            toggleBar()
        } else {
            setShowing(hidden: !showingHidden, alwaysHidden: false)
        }
    }

    // MARK: - Aggregated bar

    private func toggleBar() {
        guard !bar.isVisible else {
            bar.hide()
            icon.setImage(Icons.collapsed)
            return
        }
        guard let screen = NSScreen.main, let divider = hiddenDivider.frame else {
            // Without a divider frame there is nothing to aggregate; fall back to
            // expanding the bar itself rather than leaving the click dead.
            setShowing(hidden: !showingHidden, alwaysHidden: false)
            return
        }
        let sections = MenuBarItem.partition(
            externalItems(),
            hiddenDivider: divider,
            alwaysHiddenDivider: alwaysHiddenDivider?.frame
        )
        guard bar.show(items: sections[.hidden] ?? [], on: screen) else { return }
        icon.setImage(Icons.expanded)
    }

    /// Brings a hidden item back into view just long enough to click it, so its
    /// menu opens where the user expects rather than off screen.
    private func activate(_ item: MenuBarItem, button: CGMouseButton) {
        icon.setImage(Icons.collapsed)
        guard canManage, !isTempShowing, !isEnforcing else { return }
        guard
            let dividerID = hiddenDivider.windowID,
            let divider = MenuBarItem(windowID: dividerID)
        else {
            return
        }

        isTempShowing = true
        Task {
            do {
                try await MenuBarItemMover.move(item, .rightOf(divider))
                if let shown = MenuBarItem(windowID: item.windowID) {
                    try await MenuBarItemMover.click(shown, button: button)
                    await waitForInterfaceToClose(pid: item.ownerPID)
                }
            } catch {
                // Whatever was disturbed is restored below.
                Logger.perch.error("activate \(item.displayName, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
            isTempShowing = false
            // The item belongs to the hidden section, so the pinned list takes it
            // back — and does so with an on-screen drop point, which a direct
            // return move would not have while the section is collapsed.
            enforce()
        }
    }

    private func waitForInterfaceToClose(pid: pid_t) async {
        try? await Task.sleep(for: .milliseconds(400))
        for _ in 0..<200 where Self.hasOpenInterface(pid: pid) {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Whether a menu is open — for one process, or anywhere when `pid` is nil.
    private static func hasOpenInterface(pid: pid_t? = nil) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[CFString: Any]] else {
            return false
        }
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return list.contains { info in
            guard info[kCGWindowLayer] as? Int ?? 0 >= menuLevel else { return false }
            return pid.map { info[kCGWindowOwnerPID] as? pid_t == $0 } ?? true
        }
    }

    // MARK: - Pinned list

    private func externalItems() -> [MenuBarItem] {
        MenuBarItem.all().filter { !$0.isOwnedByPerch }
    }

    /// The first run inherits whatever is already visible, so enabling the feature
    /// never sweeps the user's menu bar clean.
    ///
    /// Deferred until Screen Recording is granted: without it every Control Center
    /// icon shares one identity, and a list seeded from those would mismatch every
    /// item the moment titles become readable.
    private func adoptArrangementIfNeeded() {
        guard
            Settings.pinned == nil,
            canManage,
            let divider = hiddenDivider.frame
        else {
            return
        }
        Settings.pinned = Set(
            externalItems().filter { $0.frame.minX >= divider.maxX }.map(\.identity)
        )
    }

    /// Both permissions are required: one to identify items, one to move them.
    var canManage: Bool {
        Permissions.isAccessibilityTrusted && Permissions.isScreenRecordingTrusted
    }

    func itemRows() -> [ItemRow] {
        let pinned = Settings.pinned ?? []
        return externalItems().reversed().map { item in
            ItemRow(
                id: item.identity,
                name: item.displayName,
                icon: item.icon,
                isPinned: item.isMovable ? pinned.contains(item.identity) : true,
                isMovable: item.isMovable
            )
        }
    }

    func setPinned(_ shouldPin: Bool, identity: String) {
        var list = Settings.pinned ?? []
        if shouldPin { list.insert(identity) } else { list.remove(identity) }
        Settings.pinned = list
        enforce()
    }

    private func scanForNewItems() {
        adoptArrangementIfNeeded()
        repairOrderIfNeeded()
        // Building items reads window titles, which counts as screen capture and
        // keeps the system's recording indicator lit. Gate it behind one cheap CGS
        // call so the steady state touches no capture API at all.
        let windowIDs = Set(CGS.menuBarWindowIDs(onScreenOnly: false))
        guard windowIDs != knownWindowIDs else { return }
        knownWindowIDs = windowIDs
        // Gate on windows rather than identities: an app that relaunches keeps its
        // identity but gets a new window, and losing its place is exactly the case
        // the pinned list exists to fix. `enforce` is free when nothing is misplaced.
        enforce()
    }

    /// Moves every misplaced item to the side its pinned state calls for.
    ///
    /// Each move invalidates the frames of everything around it, so the list is
    /// recomputed after every step rather than planned up front.
    func enforce() {
        guard !isEnforcing, !isTempShowing, canManage else { return }
        guard NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return }
        // A synthesized drag would slam shut whatever menu the user is reading.
        // Skipping is harmless; the scan timer comes back around.
        guard !Self.hasOpenInterface() else { return }
        guard nextMisplaced() != nil else { return }

        isEnforcing = true
        let wasShowing = showingHidden
        // Drop points have to be on screen, which they are not while collapsed.
        setShowing(hidden: true, alwaysHidden: showingAlwaysHidden)

        Task {
            defer {
                isEnforcing = false
                // With auto-rehide off there is no timer to collapse the section
                // again, and the user never asked for it to open — restore it here.
                if !wasShowing, !Settings.autoRehide {
                    setShowing(hidden: false, alwaysHidden: false)
                } else {
                    // Unconditional: enforcement invalidated any timer that was
                    // already pending, including one the user's own click started.
                    scheduleRehide()
                }
            }
            for _ in 0..<30 {
                guard let (item, destination) = nextMisplaced() else { return }
                do {
                    try await MenuBarItemMover.move(item, destination)
                } catch {
                    Logger.perch.error("enforce stopped at \(item.displayName, privacy: .public) (\(item.identity, privacy: .public)): \(error.localizedDescription, privacy: .public)")
                    return
                }
            }
        }
    }

    /// One window-server round trip: the divider is in the same list as everything
    /// else, so there is no need to describe it separately.
    private func nextMisplaced() -> (MenuBarItem, MenuBarItemMover.Destination)? {
        guard let dividerID = hiddenDivider.windowID, let pinned = Settings.pinned else { return nil }
        let items = MenuBarItem.all()
        guard let divider = items.first(where: { $0.windowID == dividerID }) else { return nil }
        for item in items where !item.isOwnedByPerch && item.isMovable {
            let isVisible = item.frame.minX >= divider.frame.maxX
            let shouldBeVisible = pinned.contains(item.identity)
            if isVisible != shouldBeVisible {
                return (item, shouldBeVisible ? .rightOf(divider) : .leftOf(divider))
            }
        }
        return nil
    }

    // MARK: - Auto rehide

    private func scheduleRehide() {
        rehideTimer?.invalidate()
        rehideTimer = nil
        guard Settings.autoRehide, showingHidden, !isEnforcing else { return }
        rehideTimer = Timer.scheduledTimer(withTimeInterval: Settings.rehideDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.rehideIfPointerAway() }
        }
    }

    /// Rehiding while the pointer sits in the menu bar would fight the user, so defer.
    private func rehideIfPointerAway() {
        if isPointerInMenuBar || settingsWindow.isVisible {
            scheduleRehide()
        } else {
            setShowing(hidden: false, alwaysHidden: false)
        }
    }

    private var isPointerInMenuBar: Bool {
        let location = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) else {
            return false
        }
        return location.y >= screen.frame.maxY - NSStatusBar.system.thickness
    }

    // MARK: - Menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(plain("设置…", action: #selector(showSettings)))
        menu.addItem(.separator())
        menu.addItem(plain("退出 Perch", action: #selector(quit)))
        return menu
    }

    private func plain(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc func showSettings() {
        setShowing(hidden: true, alwaysHidden: showingAlwaysHidden)
        settingsWindow.show()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

// MARK: - Icons

private enum Icons {
    static let collapsed = symbol("chevron.backward", pointSize: 13, weight: .semibold)
    static let expanded = symbol("chevron.forward", pointSize: 13, weight: .semibold)
    static let divider = symbol("chevron.compact.left", pointSize: 15, weight: .medium)
    static let smallDivider = symbol("chevron.compact.left", pointSize: 10, weight: .medium)

    private static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return image?.withSymbolConfiguration(config)
    }
}
