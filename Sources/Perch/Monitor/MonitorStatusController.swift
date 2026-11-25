import AppKit
import SwiftUI
import Combine

/// Owns Perch's integrated system-monitor NSStatusItems (Power, CPU, Temp, Fan, etc.)
/// and their shared dashboard popover.
///
/// Newly enabled items are seeded to the RIGHT of Perch's `SItem` (smaller preferredPosition)
/// so they land cleanly in the always-visible area and are never hidden behind `HItem`.
@MainActor
final class MonitorStatusController: NSObject, NSPopoverDelegate {
    let settings: MonitorSettingsStore
    let sleepController: SleepController
    let engine: MetricsEngine

    var onOpenSettings: (() -> Void)?

    private var statusItems: [ModuleKind: NSStatusItem] = [:]
    private let popover = NSPopover()
    private var eventMonitor: Any?
    private var cancellables = Set<AnyCancellable>()
    private var lastClickedModule: ModuleKind?

    var isPopoverShown: Bool { popover.isShown }

    private let creationOrder: [ModuleKind] = [.disk, .network, .gpu, .memory, .fan, .temperature, .cpu, .power]

    init(settings: MonitorSettingsStore = .shared, sleepController: SleepController = SleepController()) {
        self.settings = settings
        self.sleepController = sleepController
        self.engine = MetricsEngine(settings: settings, sleepController: sleepController)
        super.init()

        configurePopover()
        syncStatusItems()
        bindObservers()
        engine.start()
    }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func stopAndCleanup() {
        engine.stop()
        sleepController.cleanupBeforeTermination(restoreLidSleep: settings.restoreLidSleepOnQuit)
    }

    func showDashboard(anchoredTo button: NSStatusBarButton?) {
        let targetButton = button ?? statusItems[.power]?.button ?? statusItems.values.first?.button
        guard let anchor = targetButton else { return }
        if popover.isShown {
            closePopover()
        } else {
            showPopover(relativeTo: anchor)
        }
    }

    private func configurePopover() {
        popover.contentSize = NSSize(width: 392, height: 590)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let rootView = MonitorPopoverView(
            engine: engine,
            settings: settings,
            sleepController: sleepController,
            onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.onOpenSettings?()
            }
        )
        popover.contentViewController = NSHostingController(rootView: rootView)
    }

    private func bindObservers() {
        engine.onSnapshotUpdated = { [weak self] _ in
            self?.renderAllItems()
        }

        Publishers.CombineLatest4(
            settings.$monitorEnabled,
            settings.$enabledModules,
            settings.$statusBarStyle,
            settings.$powerDisplayMode
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _, _ in
            self?.syncStatusItems()
            self?.renderAllItems()
        }
        .store(in: &cancellables)

        Publishers.CombineLatest4(
            settings.$showPowerSign,
            settings.$temperatureUnit,
            settings.$highPowerWarningWatts,
            Publishers.CombineLatest(sleepController.$keepDisplayAwake, sleepController.$lidClosedNoSleep)
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _, _ in
            self?.renderAllItems()
        }
        .store(in: &cancellables)
    }

    private func autosaveName(for module: ModuleKind) -> String {
        "Monitor.\(module.rawValue)"
    }

    private func syncStatusItems() {
        let active: Set<ModuleKind> = settings.monitorEnabled ? settings.enabledModules : []

        // Remove disabled items while caching their saved position
        for (module, item) in statusItems where !active.contains(module) {
            let name = autosaveName(for: module)
            let cached = StatusItemDefaults.preferredPosition(name)
            NSStatusBar.system.removeStatusItem(item)
            StatusItemDefaults.setPreferredPosition(cached, name)
            statusItems.removeValue(forKey: module)
        }

        // Seed newly added items immediately to the RIGHT of Perch's SItem (smaller preferredPosition = further right)
        let sPos = StatusItemDefaults.preferredPosition("SItem") ?? 280
        let hPos = StatusItemDefaults.preferredPosition("HItem") ?? 500
        let safeAnchor = min(sPos, hPos)

        for (idx, module) in creationOrder.enumerated() where active.contains(module) && statusItems[module] == nil {
            let name = autosaveName(for: module)
            if StatusItemDefaults.preferredPosition(name) == nil {
                // Keep all monitor widgets cleanly inside the visible area to the right of SItem/HItem
                let seeded = max(12, safeAnchor - 12 - CGFloat(idx) * 8)
                StatusItemDefaults.setPreferredPosition(seeded, name)
            }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = name
            if let button = item.button {
                button.target = self
                button.action = #selector(handleStatusItemClick(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.tag = ModuleKind.allCases.firstIndex(of: module) ?? 0
                button.imagePosition = .imageOnly
            }
            statusItems[module] = item
        }
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let idx = sender.tag
        let module = ModuleKind.allCases.indices.contains(idx) ? ModuleKind.allCases[idx] : .power

        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(for: sender)
            return
        }

        if popover.isShown && lastClickedModule == module {
            closePopover()
        } else {
            lastClickedModule = module
            showPopover(relativeTo: sender)
        }
    }

    private func showPopover(relativeTo button: NSStatusBarButton) {
        engine.setPopoverOpen(true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        startEventMonitor()
    }

    private func closePopover() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        engine.setPopoverOpen(false)
        stopEventMonitor()
    }

    private func startEventMonitor() {
        stopEventMonitor()
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                if self?.popover.isShown == true {
                    self?.closePopover()
                }
            }
        }
    }

    private func stopEventMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    private func showContextMenu(for button: NSStatusBarButton) {
        let menu = NSMenu()

        let keepItem = NSMenuItem(
            title: sleepController.keepDisplayAwake ? "✓ 保持亮屏（点击关闭）" : "开启保持亮屏",
            action: #selector(menuToggleKeepAwake),
            keyEquivalent: ""
        )
        keepItem.target = self
        menu.addItem(keepItem)

        let lidItem = NSMenuItem(
            title: sleepController.lidClosedNoSleep ? "✓ 合盖不休眠（点击关闭）" : "开启合盖不休眠…",
            action: #selector(menuToggleLidSleep),
            keyEquivalent: ""
        )
        lidItem.target = self
        menu.addItem(lidItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Perch 设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let actItem = NSMenuItem(title: "打开活动监视器", action: #selector(menuOpenActivityMonitor), keyEquivalent: "")
        actItem.target = self
        menu.addItem(actItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 Perch", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        if let item = statusItems.values.first(where: { $0.button === button }) {
            item.menu = menu
            button.performClick(nil)
            item.menu = nil
        }
    }

    @objc private func menuToggleKeepAwake() { sleepController.toggleKeepDisplayAwake() }
    @objc private func menuToggleLidSleep() { sleepController.toggleLidClosedNoSleep() }
    @objc private func menuOpenSettings() { onOpenSettings?() }
    @objc private func menuOpenActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    // MARK: - Crisp Retina Rendering

    private func renderAllItems() {
        let snap = engine.snapshot
        let style = settings.statusBarStyle

        for (module, item) in statusItems {
            guard let button = item.button else { continue }
            let isDarkBar = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

            switch module {
            case .power:
                let info = snap.power.primaryWatts(mode: settings.powerDisplayMode)
                let wattsText = formatMenuBarWatts(info.watts, showSign: settings.showPowerSign)
                let drawW = snap.power.effectiveDrawWatts

                var accent: NSColor? = nil
                if info.isChargingSign {
                    accent = NSColor.systemGreen
                } else if !snap.power.isExternalConnected {
                    if drawW >= settings.highPowerWarningWatts + 10 {
                        accent = NSColor.systemRed
                    } else if drawW >= settings.highPowerWarningWatts {
                        accent = NSColor.systemOrange
                    }
                }

                var topText = info.label
                if sleepController.lidClosedNoSleep {
                    topText = "合盖●"
                } else if sleepController.keepDisplayAwake {
                    topText = "亮屏●"
                }

                let spark: ([Double], Double)? = style == .textWithSparkline
                    ? (engine.powerHistory, max(30.0, settings.highPowerWarningWatts * 1.5))
                    : nil
                button.image = renderStackedMetric(
                    top: topText,
                    bottom: wattsText,
                    accentColor: accent,
                    isDarkBar: isDarkBar,
                    sparkline: spark
                )

            case .cpu:
                let val = String(format: "%.0f%%", snap.cpu.totalUsage)
                let accent: NSColor? = snap.cpu.totalUsage >= 85 ? .systemRed : (snap.cpu.totalUsage >= 65 ? .systemOrange : nil)
                let spark: ([Double], Double)? = style == .textWithSparkline ? (engine.cpuHistory, 100.0) : nil
                button.image = renderStackedMetric(top: "CPU", bottom: val, accentColor: accent, isDarkBar: isDarkBar, sparkline: spark)

            case .temperature:
                let val = snap.temperature.primaryC.map { settings.temperatureUnit.format($0) } ?? "--"
                let c = snap.temperature.primaryC ?? 0
                let accent: NSColor? = c >= 85 ? .systemRed : (c >= 72 ? .systemOrange : nil)
                let spark: ([Double], Double)? = style == .textWithSparkline ? (engine.tempHistory, 100.0) : nil
                button.image = renderStackedMetric(top: "TMP", bottom: val, accentColor: accent, isDarkBar: isDarkBar, sparkline: spark)

            case .fan:
                let maxRPM = snap.fans.map(\.currentRPM).max() ?? 0
                let val: String
                if maxRPM < 10 {
                    val = "0"
                } else if maxRPM >= 1000 {
                    val = String(format: "%.1fk", maxRPM / 1000.0)
                } else {
                    val = String(format: "%.0f", maxRPM)
                }
                button.image = renderStackedMetric(top: "FAN", bottom: val, accentColor: nil, isDarkBar: isDarkBar, sparkline: nil)

            case .memory:
                let val = String(format: "%.0f%%", snap.memory.usedRatio * 100)
                let accent: NSColor? = snap.memory.usedRatio >= 0.88 ? .systemOrange : nil
                let spark: ([Double], Double)? = style == .textWithSparkline ? (engine.memHistory, 100.0) : nil
                button.image = renderStackedMetric(top: "MEM", bottom: val, accentColor: accent, isDarkBar: isDarkBar, sparkline: spark)

            case .gpu:
                let val = String(format: "%.0f%%", snap.gpu.deviceUtilization)
                let spark: ([Double], Double)? = style == .textWithSparkline ? (engine.gpuHistory, 100.0) : nil
                button.image = renderStackedMetric(top: "GPU", bottom: val, accentColor: nil, isDarkBar: isDarkBar, sparkline: spark)

            case .network:
                let up = "↑" + ByteFormatter.compactRate(snap.network.uploadBytesPerSec)
                let down = "↓" + ByteFormatter.compactRate(snap.network.downloadBytesPerSec)
                button.image = renderDualRateMetric(top: up, bottom: down, isDarkBar: isDarkBar)

            case .disk:
                let val = ByteFormatter.gigabytes(snap.disk.freeBytes).replacingOccurrences(of: " GB", with: "G")
                button.image = renderStackedMetric(top: "DSK", bottom: val, accentColor: nil, isDarkBar: isDarkBar, sparkline: nil)
            }
        }
    }

    private func formatMenuBarWatts(_ watts: Double, showSign: Bool) -> String {
        let absW = abs(watts)
        let prefix: String
        if showSign {
            if watts > 0.15 { prefix = "+" }
            else if watts < -0.15 { prefix = "-" }
            else { prefix = "" }
        } else {
            prefix = watts > 0.15 ? "+" : ""
        }
        if absW >= 100 {
            return String(format: "%@%.0fW", prefix, absW)
        }
        return String(format: "%@%.1fW", prefix, absW)
    }

    private func renderStackedMetric(
        top: String,
        bottom: String,
        accentColor: NSColor?,
        isDarkBar: Bool,
        sparkline: ([Double], Double)?
    ) -> NSImage {
        let baseFg: NSColor = isDarkBar ? .white : .black
        let topColor: NSColor = accentColor?.withAlphaComponent(0.95) ?? baseFg.withAlphaComponent(0.68)
        let bottomColor: NSColor = accentColor ?? baseFg

        let topAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 7.5, weight: .semibold),
            .foregroundColor: topColor
        ]
        let bottomAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: bottomColor
        ]

        let topStr = NSAttributedString(string: top, attributes: topAttrs)
        let botStr = NSAttributedString(string: bottom, attributes: bottomAttrs)
        let topSize = topStr.size()
        let botSize = botStr.size()

        let textWidth = ceil(max(topSize.width, botSize.width))
        let graphWidth: CGFloat = sparkline != nil ? 24 : 0
        let graphGap: CGFloat = sparkline != nil ? 4 : 0
        let totalWidth = max(26, textWidth + graphWidth + graphGap + 4)
        let height: CGFloat = 22

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
            let textOriginX: CGFloat = 2
            let topX = textOriginX + (textWidth - topSize.width) / 2.0
            let botX = textOriginX + (textWidth - botSize.width) / 2.0

            topStr.draw(at: NSPoint(x: topX, y: 11.5))
            botStr.draw(at: NSPoint(x: botX, y: 0.5))

            if let (values, maxScale) = sparkline, values.count >= 2 {
                let gx = textOriginX + textWidth + graphGap
                let gy: CGFloat = 3
                let gh: CGFloat = 15
                let gw: CGFloat = graphWidth

                let framePath = NSBezierPath(roundedRect: NSRect(x: gx, y: gy, width: gw, height: gh), xRadius: 2, yRadius: 2)
                baseFg.withAlphaComponent(0.14).setStroke()
                framePath.lineWidth = 0.6
                framePath.stroke()

                let slice = Array(values.suffix(20))
                let effectiveMax = max(maxScale, slice.max() ?? 1.0, 1.0)
                let path = NSBezierPath()
                let stepX = gw / CGFloat(max(1, slice.count - 1))
                for (i, v) in slice.enumerated() {
                    let norm = CGFloat(min(max(v / effectiveMax, 0), 1))
                    let pt = NSPoint(x: gx + CGFloat(i) * stepX, y: gy + 1.5 + norm * (gh - 3))
                    if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
                }
                (accentColor ?? baseFg.withAlphaComponent(0.85)).setStroke()
                path.lineWidth = 1.2
                path.lineJoinStyle = .round
                path.stroke()
            }
            return true
        }
        image.isTemplate = (accentColor == nil)
        return image
    }

    private func renderDualRateMetric(top: String, bottom: String, isDarkBar: Bool) -> NSImage {
        let fg: NSColor = isDarkBar ? .white : .black
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium),
            .foregroundColor: fg
        ]
        let tStr = NSAttributedString(string: top, attributes: attrs)
        let bStr = NSAttributedString(string: bottom, attributes: attrs)
        let w = ceil(max(tStr.size().width, bStr.size().width)) + 4
        let image = NSImage(size: NSSize(width: max(36, w), height: 22), flipped: false) { _ in
            tStr.draw(at: NSPoint(x: 2, y: 10.5))
            bStr.draw(at: NSPoint(x: 2, y: 0.5))
            return true
        }
        image.isTemplate = true
        return image
    }
}
