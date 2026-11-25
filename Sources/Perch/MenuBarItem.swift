import AppKit

/// One icon in the menu bar. Every status item is a window at `kCGStatusWindowLevel`.
struct MenuBarItem {
    let windowID: CGWindowID
    let frame: CGRect
    let ownerPID: pid_t
    let ownerName: String?
    let bundleID: String?
    /// Distinguishes the sub-items an app vends (Control Center has ~15).
    /// Requires Screen Recording; nil without it.
    let title: String?

    var displayName: String {
        if let title, bundleID == "com.apple.controlcenter" || bundleID == "com.apple.systemuiserver" {
            return Self.systemNames[title] ?? title
        }
        return NSRunningApplication(processIdentifier: ownerPID)?.localizedName
            ?? ownerName
            ?? title
            ?? "未知"
    }

    /// macOS refuses to reposition these, and trying leaves the drag stuck.
    var isMovable: Bool {
        guard let bundleID, let title else { return true }
        return !Self.immovable.contains("\(bundleID):\(title)")
    }

    /// Perch's own icon, dividers, and integrated monitor widgets.
    var isOwnedByPerch: Bool { ownerPID == getpid() }

    /// Stable across relaunches, unlike `windowID`. Without Screen Recording the
    /// title is nil and identity degrades to app level.
    var identity: String {
        let owner = bundleID ?? ownerName ?? "pid\(ownerPID)"
        return title.map { "\(owner):\($0)" } ?? owner
    }

    var icon: NSImage? {
        NSRunningApplication(processIdentifier: ownerPID)?.icon
    }

    private init?(info: [CFString: Any]) {
        guard
            let windowID = info[kCGWindowNumber] as? CGWindowID,
            let ownerPID = info[kCGWindowOwnerPID] as? pid_t,
            let bounds = info[kCGWindowBounds] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds),
            // The menu bar itself sits one level below the items and would
            // otherwise be treated as a very wide icon.
            info[kCGWindowLayer] as? Int == Self.statusLevel,
            // AppKit names every live status item window. Untitled ones are stale
            // duplicates a disconnected display left behind; they still render
            // (blank) and would otherwise be moved, listed and captured.
            info[kCGWindowName] as? String != ""
        else {
            return nil
        }
        self.windowID = windowID
        self.frame = frame
        self.ownerPID = ownerPID
        self.ownerName = info[kCGWindowOwnerName] as? String
        self.title = info[kCGWindowName] as? String
        self.bundleID = NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier
    }

    init?(windowID: CGWindowID) {
        guard let item = Self.items(for: [windowID]).first else { return nil }
        self = item
    }

    /// All menu bar items, ordered left to right.
    ///
    /// `onScreenOnly` must be false to see items an expanded divider has pushed
    /// past the screen edge.
    static func all(onScreenOnly: Bool = false) -> [MenuBarItem] {
        items(for: CGS.menuBarWindowIDs(onScreenOnly: onScreenOnly))
    }

    /// Filters items to the same display menu bar as `anchorFrame` (the hidden divider),
    /// excluding status items that belong to other attached monitors while preserving items
    /// pushed off-screen to the left of an expanded divider.
    static func filteringToSameDisplay(_ items: [MenuBarItem], anchorFrame: CGRect?) -> [MenuBarItem] {
        guard let anchor = anchorFrame else { return items }
        let displayBounds = activeDisplayBounds()
        guard displayBounds.count > 1 else {
            return items.filter { abs($0.frame.midY - anchor.midY) <= 16 }
        }

        let anchorPoint = CGPoint(x: anchor.maxX - 1, y: anchor.midY)
        let primaryBounds = displayBounds.first { $0.contains(anchorPoint) }
        let otherBounds = displayBounds.filter { $0 != primaryBounds }

        return items.filter { item in
            guard abs(item.frame.midY - anchor.midY) <= 16 else { return false }
            // Pushed past the left edge of the divider belongs to this display's hidden section.
            if item.frame.maxX <= anchor.minX + 4 {
                return true
            }
            let mid = CGPoint(x: item.frame.midX, y: item.frame.midY)
            if let primaryBounds, primaryBounds.contains(mid) {
                return true
            }
            // Drop items that sit cleanly inside another monitor's menu bar.
            return !otherBounds.contains { $0.contains(mid) }
        }
    }

    private static func activeDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// Describes every window in a single trip to the window server. Querying them
    /// one at a time costs one round trip each, which at scan frequency is enough
    /// to show up as real CPU time.
    static func items(for windowIDs: [CGWindowID]) -> [MenuBarItem] {
        guard !windowIDs.isEmpty else { return [] }
        var pointers = windowIDs.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard
            let array = CFArrayCreate(kCFAllocatorDefault, &pointers, windowIDs.count, nil),
            let list = CGWindowListCreateDescriptionFromArray(array) as? [[CFString: Any]]
        else {
            return []
        }
        return list.compactMap(MenuBarItem.init(info:)).sorted { $0.frame.minX < $1.frame.minX }
    }

    private static let statusLevel = Int(CGWindowLevelForKey(.statusWindow))

    private static let immovable: Set<String> = [
        "com.apple.controlcenter:Clock",
        "com.apple.controlcenter:BentoBox",
        "com.apple.systemuiserver:Siri",
    ]

    private static let systemNames = [
        "AccessibilityShortcuts": "辅助功能",
        "AudioVideoModule": "音视频",
        "BentoBox": "控制中心",
        "Battery": "电池",
        "Bluetooth": "蓝牙",
        "Clock": "时钟",
        "FocusModes": "专注模式",
        "NowPlaying": "正在播放",
        "ScreenMirroring": "屏幕镜像",
        "Siri": "Siri",
        "StageManager": "调度中心",
        "UserSwitcher": "快速用户切换",
        "WiFi": "Wi-Fi",
    ]
}

// MARK: - Sections

enum MenuBarSectionKind: CaseIterable {
    case visible, hidden, alwaysHidden

    var title: String {
        switch self {
        case .visible: "常驻区"
        case .hidden: "隐藏区"
        case .alwaysHidden: "始终隐藏区"
        }
    }
}

extension MenuBarItem {
    /// Splits items into sections using the divider frames as delimiters.
    /// Works regardless of hide state: an expanded divider simply has a very
    /// negative `minX`, and the items it pushed off screen sit further left still.
    static func partition(
        _ items: [MenuBarItem],
        hiddenDivider: CGRect?,
        alwaysHiddenDivider: CGRect?
    ) -> [MenuBarSectionKind: [MenuBarItem]] {
        guard let hiddenDivider else {
            return [.visible: items]
        }
        let scoped = filteringToSameDisplay(items, anchorFrame: hiddenDivider)
        var result: [MenuBarSectionKind: [MenuBarItem]] = [:]
        for item in scoped {
            let kind: MenuBarSectionKind
            if item.frame.minX >= hiddenDivider.maxX {
                kind = .visible
            } else if let alwaysHiddenDivider, item.frame.maxX <= alwaysHiddenDivider.minX {
                kind = .alwaysHidden
            } else {
                kind = .hidden
            }
            result[kind, default: []].append(item)
        }
        return result
    }
}
