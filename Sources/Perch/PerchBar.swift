import AppKit
import SwiftUI

/// A floating strip under the menu bar showing the hidden icons.
///
/// The real items stay off screen; what is drawn here are captured images of their
/// windows. Clicking one hands off to the controller, which briefly moves the real
/// item back into view so its menu or popover opens in the right place.
@MainActor
final class PerchBar {
    struct Entry: Identifiable {
        let id: CGWindowID
        let item: MenuBarItem
        let image: NSImage
    }

    private var panel: NSPanel?
    private var monitors: [Any] = []
    private let onSelect: (MenuBarItem, CGMouseButton) -> Void
    private let onPin: (MenuBarItem) -> Void
    private let onDismiss: () -> Void

    var isVisible: Bool { panel?.isVisible ?? false }

    init(
        onSelect: @escaping (MenuBarItem, CGMouseButton) -> Void,
        onPin: @escaping (MenuBarItem) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.onSelect = onSelect
        self.onPin = onPin
        self.onDismiss = onDismiss
    }

    /// Returns false when there is nothing to show, so the caller can leave its own
    /// state alone rather than pretending the bar opened.
    @discardableResult
    func show(items: [MenuBarItem], on screen: NSScreen) -> Bool {
        let entries = ScreenCapture.images(for: items, scale: screen.backingScaleFactor)
            .compactMap { windowID, image -> Entry? in
                guard let item = items.first(where: { $0.windowID == windowID }) else { return nil }
                return Entry(id: windowID, item: item, image: image)
            }
            .sorted { $0.item.frame.minX < $1.item.frame.minX }

        guard !entries.isEmpty else {
            hide()
            return false
        }

        // Wrap into rows when hidden icon count is large so the panel stays inside notched screens.
        let maxRowWidth = min(max(320, screen.frame.width - 32), 540)
        let rows = Self.packIntoRows(entries, maxWidth: maxRowWidth)

        let view = PerchBarView(
            rows: rows,
            totalCount: entries.count,
            onSelect: { [weak self] entry, button, isOption in
                self?.hide()
                if isOption {
                    self?.onPin(entry.item)
                } else {
                    self?.onSelect(entry.item, button)
                }
            }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.layout()
        let size = hosting.fittingSize

        let panel = self.panel ?? makePanel()
        panel.contentView = hosting

        let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
        let clampedX = max(screen.frame.minX + 8, screen.frame.maxX - size.width - 8)
        panel.setFrame(
            CGRect(
                x: clampedX,
                y: screen.frame.maxY - menuBarHeight - size.height - 4,
                width: size.width,
                height: size.height
            ),
            display: true
        )
        panel.orderFrontRegardless()
        self.panel = panel
        startWatchingForOutsideClicks()
        return true
    }

    func hide() {
        stopWatchingForOutsideClicks()
        panel?.orderOut(nil)
    }

    private static func packIntoRows(_ entries: [Entry], maxWidth: CGFloat) -> [[Entry]] {
        var rows: [[Entry]] = []
        var current: [Entry] = []
        var width: CGFloat = 0

        for entry in entries {
            let itemW = max(24, entry.image.size.width) + 4
            if !current.isEmpty && width + itemW > maxWidth {
                rows.append(current)
                current = [entry]
                width = itemW
            } else {
                current.append(entry)
                width += itemW
            }
        }
        if !current.isEmpty {
            rows.append(current)
        }
        return rows
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        // Above the menu bar, so it is never clipped by it.
        panel.level = .mainMenu + 1
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .moveToActiveSpace]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        return panel
    }

    private func startWatchingForOutsideClicks() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let dismiss: @MainActor () -> Void = { [weak self] in
            self?.hide()
            self?.onDismiss()
        }
        // The global monitor never sees clicks in this app's own windows, so a
        // local one is needed for the settings window and the panel itself.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in
                Task { @MainActor in dismiss() }
            },
            NSEvent.addLocalMonitorForEvents(matching: mask) { event in
                if event.window !== self.panel {
                    Task { @MainActor in dismiss() }
                }
                return event
            },
        ].compactMap { $0 }
    }

    private func stopWatchingForOutsideClicks() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}

// MARK: - View

private struct PerchBarView: View {
    let rows: [[PerchBar.Entry]]
    let totalCount: Int
    let onSelect: (PerchBar.Entry, CGMouseButton, Bool) -> Void

    @State private var hoveredID: CGWindowID?

    private var hoveredEntry: PerchBar.Entry? {
        guard let hoveredID else { return nil }
        for row in rows {
            if let found = row.first(where: { $0.id == hoveredID }) {
                return found
            }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 2) {
                        ForEach(row) { entry in
                            let isHovered = hoveredID == entry.id
                            Image(nsImage: entry.image)
                                .frame(width: max(24, entry.image.size.width), height: NSStatusBar.system.thickness)
                                .padding(.horizontal, 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(isHovered ? Color.primary.opacity(0.14) : Color.clear)
                                )
                                .overlay(
                                    ClickCatcher { button, isOption in
                                        onSelect(entry, button, isOption)
                                    }
                                )
                                .onHover { inside in
                                    if inside {
                                        hoveredID = entry.id
                                    } else if hoveredID == entry.id {
                                        hoveredID = nil
                                    }
                                }
                                .help(entry.item.displayName)
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                if let entry = hoveredEntry {
                    Text(entry.item.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if entry.item.isMovable {
                        Text("· ⌥点击常驻")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("已隐藏 \(totalCount) 个图标 · 左键打开 · 右键菜单 · ⌥点击常驻")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.14))
        )
        .fixedSize()
    }
}

/// A SwiftUI `Button` only reacts to the left button, so the real item's context
/// menu would be unreachable from the panel.
private struct ClickCatcher: NSViewRepresentable {
    let onClick: (CGMouseButton, Bool) -> Void

    func makeNSView(context: Context) -> CatcherView {
        CatcherView()
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onClick = onClick
    }

    final class CatcherView: NSView {
        var onClick: ((CGMouseButton, Bool) -> Void)?

        // The panel never becomes key, so without this the first click is eaten.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {}

        override func mouseUp(with event: NSEvent) {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.option) {
                onClick?(.left, true)
                return
            }
            // ⌃-click means right-click in the menu bar too.
            onClick?(flags.contains(.control) ? .right : .left, false)
        }

        override func rightMouseDown(with event: NSEvent) {}

        override func rightMouseUp(with event: NSEvent) {
            onClick?(.right, false)
        }
    }
}
