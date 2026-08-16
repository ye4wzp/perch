import AppKit
import SwiftUI

/// A floating strip under the menu bar showing the hidden icons.
///
/// The real items stay off screen; what is drawn here are captured images of their
/// windows. Clicking one hands off to the controller, which briefly moves the real
/// item back into view so its menu opens in the right place.
@MainActor
final class PerchBar {
    struct Entry: Identifiable {
        let id: CGWindowID
        let item: MenuBarItem
        let image: NSImage
    }

    private var panel: NSPanel?
    private var monitors: [Any] = []
    private let onSelect: (MenuBarItem) -> Void
    private let onDismiss: () -> Void

    var isVisible: Bool { panel?.isVisible ?? false }

    init(onSelect: @escaping (MenuBarItem) -> Void, onDismiss: @escaping () -> Void) {
        self.onSelect = onSelect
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

        let view = PerchBarView(entries: entries) { [weak self] entry in
            self?.hide()
            self?.onSelect(entry.item)
        }
        let hosting = NSHostingView(rootView: view)
        hosting.layout()
        let size = hosting.fittingSize

        let panel = self.panel ?? makePanel()
        panel.contentView = hosting

        let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
        panel.setFrame(
            CGRect(
                x: screen.frame.maxX - size.width - 8,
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
    let entries: [PerchBar.Entry]
    let onSelect: (PerchBar.Entry) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(entries) { entry in
                Button {
                    onSelect(entry)
                } label: {
                    Image(nsImage: entry.image)
                        .frame(width: entry.image.size.width, height: NSStatusBar.system.thickness)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Color.primary.opacity(0.12))
        )
        .fixedSize()
    }
}
