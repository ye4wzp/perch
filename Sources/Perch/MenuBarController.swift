import AppKit
import os

/// Owns the app icon and the section dividers, drives the hide/show state, and
/// keeps the menu bar matching the pinned list.
///
/// Layout, left to right: [always-hidden items] AH · [hidden items] H · [visible items] S · [Monitor widgets]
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
    let monitorController: MonitorStatusController

    private var showingHidden = false
    private var showingAlwaysHidden = false
    private var rehideTimer: Timer?
    private var scanTimer: Timer?
    private var profileTimer: Timer?
    private var knownWindowIDs: Set<CGWindowID> = []
    private var failedWindowCooldowns: [CGWindowID: Date] = [:]
    private var isEnforcing = false
    private var isTempShowing = false
    private lazy var settingsWindow = SettingsWindow(controller: self, monitorController: monitorController)
    private lazy var bar = PerchBar(
        onSelect: { [weak self] in self?.activate($0, button: $1) },
        onPin: { [weak self] item in
            self?.icon.setImage(Icons.collapsed)
            self?.setPinned(true, identity: item.identity)
        },
        onDismiss: { [weak self] in self?.icon.setImage(Icons.collapsed) }
    )

    init(monitorController: MonitorStatusController) {
        self.monitorController = monitorController
        icon = ControlItem(autosaveName: Autosave.icon, defaultPosition: 0, image: Icons.collapsed)
        hiddenDivider = ControlItem(autosaveName: Autosave.hidden, defaultPosition: 1, image: Icons.divider)

        icon.onClick = { [weak self] in self?.handleClick($0) }
        hiddenDivider.onClick = { [weak self] in self?.handleClick($0) }

        monitorController.onOpenSettings = { [weak self] in
            self?.showSettings(tab: .monitor)
        }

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
            DispatchQueue.main.async { [weak self] in self?.showSettings(tab: .icons) }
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
        failedWindowCooldowns.removeAll()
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
    /// menu or popover opens where the user expects rather than off screen.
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
                let beforeWindows = Self.onScreenNonStatusWindowIDs(pid: item.ownerPID)
                try await MenuBarItemMover.move(item, .rightOf(divider))
                if let shown = MenuBarItem(windowID: item.windowID) {
                    try await MenuBarItemMover.click(shown, button: button)
                    await waitForInterfaceToClose(pid: item.ownerPID, beforeWindows: beforeWindows)
                }
            } catch {
                Logger.perch.error("activate \(item.displayName, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
            isTempShowing = false
            enforce()
        }
    }

    /// Tracks both traditional NSMenus (`>= popUpMenuWindow`) and NSPopovers /
    /// SwiftUI MenuBarExtra panels (any new window opened by `pid` after the click).
    private func waitForInterfaceToClose(pid: pid_t, beforeWindows: Set<CGWindowID>) async {
        try? await Task.sleep(for: .milliseconds(450))
        for _ in 0..<240 {
            let menuOpen = Self.hasOpenInterface(pid: pid)
            let popoverOpen = Self.hasNewNonStatusWindow(pid: pid, excluding: beforeWindows)
            guard menuOpen || popoverOpen else { break }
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

    private static func onScreenNonStatusWindowIDs(pid: pid_t) -> Set<CGWindowID> {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[CFString: Any]] else {
            return []
        }
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        var ids = Set<CGWindowID>()
        for info in list {
            guard info[kCGWindowOwnerPID] as? pid_t == pid,
                  let wid = info[kCGWindowNumber] as? CGWindowID,
                  let layer = info[kCGWindowLayer] as? Int,
                  layer != statusLevel
            else { continue }
            ids.insert(wid)
        }
        return ids
    }

    private static func hasNewNonStatusWindow(pid: pid_t, excluding before: Set<CGWindowID>) -> Bool {
        let current = onScreenNonStatusWindowIDs(pid: pid)
        return !current.subtracting(before).isEmpty
    }

    // MARK: - Pinned list

    private func externalItems() -> [MenuBarItem] {
        let all = MenuBarItem.all().filter { !$0.isOwnedByPerch }
        return MenuBarItem.filteringToSameDisplay(all, anchorFrame: hiddenDivider.frame)
    }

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
        failedWindowCooldowns.removeAll()
        enforce()
    }

    /// Batch updates pinned identities in a single defaults write and single enforce pass.
    func setAllPinned(_ shouldPin: Bool, identities: [String]) {
        var list = Settings.pinned ?? []
        if shouldPin {
            list.formUnion(identities)
        } else {
            list.subtract(identities)
        }
        Settings.pinned = list
        failedWindowCooldowns.removeAll()
        enforce()
    }

    private func scanForNewItems() {
        adoptArrangementIfNeeded()
        repairOrderIfNeeded()
        // Gate behind one cheap CGS call so steady state touches no capture API at all.
        let windowIDs = Set(CGS.menuBarWindowIDs(onScreenOnly: false))
        guard windowIDs != knownWindowIDs else { return }
        knownWindowIDs = windowIDs
        // Clear stale cooldowns for disappeared windows.
        failedWindowCooldowns = failedWindowCooldowns.filter { windowIDs.contains($0.key) }
        enforce()
    }

    /// Moves every misplaced item to the side its pinned state calls for.
    /// Skips individual items that fail instead of aborting the entire pass.
    func enforce() {
        guard !isEnforcing, !isTempShowing, canManage else { return }
        guard !monitorController.isPopoverShown else { return }
        guard NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return }
        guard !Self.hasOpenInterface() else { return }

        let now = Date()
        let activeCooldowns = Set(failedWindowCooldowns.compactMap { $0.value > now ? $0.key : nil })
        guard nextMisplaced(excluding: activeCooldowns) != nil else { return }

        isEnforcing = true
        let wasShowing = showingHidden
        setShowing(hidden: true, alwaysHidden: showingAlwaysHidden)

        Task {
            defer {
                isEnforcing = false
                if !wasShowing, !Settings.autoRehide {
                    setShowing(hidden: false, alwaysHidden: false)
                } else {
                    scheduleRehide()
                }
            }
            var skipped = activeCooldowns
            for _ in 0..<30 {
                guard let (item, destination) = nextMisplaced(excluding: skipped) else { return }
                do {
                    try await MenuBarItemMover.move(item, destination)
                    failedWindowCooldowns.removeValue(forKey: item.windowID)
                } catch {
                    Logger.perch.error("enforce skipped \(item.displayName, privacy: .public) (\(item.identity, privacy: .public)): \(error.localizedDescription, privacy: .public)")
                    skipped.insert(item.windowID)
                    failedWindowCooldowns[item.windowID] = Date().addingTimeInterval(60)
                }
            }
        }
    }

    private func nextMisplaced(excluding skipped: Set<CGWindowID>) -> (MenuBarItem, MenuBarItemMover.Destination)? {
        guard let dividerID = hiddenDivider.windowID, let pinned = Settings.pinned else { return nil }
        let rawItems = MenuBarItem.all()
        guard let divider = rawItems.first(where: { $0.windowID == dividerID }) else { return nil }
        let scoped = MenuBarItem.filteringToSameDisplay(rawItems, anchorFrame: divider.frame)

        for item in scoped where !item.isOwnedByPerch && item.isMovable && !skipped.contains(item.windowID) {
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

    private func rehideIfPointerAway() {
        if isPointerInMenuBar || settingsWindow.isVisible || monitorController.isPopoverShown {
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
        menu.addItem(plain("系统监控面板", action: #selector(openMonitorDashboard)))
        menu.addItem(.separator())

        let sleep = monitorController.sleepController
        menu.addItem(plain(
            sleep.keepDisplayAwake ? "✓ 保持亮屏（点击关闭）" : "开启保持亮屏",
            action: #selector(toggleKeepAwake)
        ))
        menu.addItem(plain(
            sleep.lidClosedNoSleep ? "✓ 合盖不休眠（点击关闭）" : "开启合盖不休眠…",
            action: #selector(toggleLidSleep)
        ))
        menu.addItem(.separator())

        menu.addItem(plain("设置…", action: #selector(openSettingsDefault)))
        menu.addItem(.separator())
        menu.addItem(plain("退出 Perch", action: #selector(quit)))
        return menu
    }

    private func plain(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func openMonitorDashboard() {
        monitorController.showDashboard(anchoredTo: nil)
    }

    @objc private func toggleKeepAwake() {
        monitorController.sleepController.toggleKeepDisplayAwake()
    }

    @objc private func toggleLidSleep() {
        monitorController.sleepController.toggleLidClosedNoSleep()
    }

    @objc private func openSettingsDefault() {
        showSettings(tab: .icons)
    }

    func showSettings(tab: SettingsTab = .icons) {
        if tab == .icons {
            setShowing(hidden: true, alwaysHidden: showingAlwaysHidden)
        }
        settingsWindow.show(tab: tab)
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
