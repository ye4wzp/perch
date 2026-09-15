import AppKit
import ApplicationServices
import os

enum Permissions {
    /// Required to post the synthesized ⌘-drag that moves an item.
    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    static func requestAccessibility() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Required to read `kCGWindowName`, which is how an app's individual items
    /// are told apart. Without it every Control Center icon looks identical.
    ///
    /// `CGPreflightScreenCaptureAccess` only reports the state sampled when the
    /// process started, so it stays false after the user grants access. Testing
    /// the capability directly — a foreign window title is only readable with the
    /// permission — reflects reality.
    /// Cached for the process lifetime: the check costs a window-server query, and
    /// a grant made while running does not take effect until relaunch anyway.
    static var isScreenRecordingTrusted: Bool {
        if let cached = screenRecordingCache { return cached }
        // Not every status item window carries a name, so a single sample could
        // report false for a reason unrelated to the permission — and this value
        // is cached for the process lifetime. Any readable title proves access.
        let items = MenuBarItem.all().filter { !$0.isOwnedByPerch }
        let result = items.isEmpty
            ? CGPreflightScreenCaptureAccess()
            : items.contains { $0.title != nil }
        screenRecordingCache = result
        Logger.perch.notice("screen recording \(result ? "granted" : "missing", privacy: .public); pinned list \(result && isAccessibilityTrusted ? "active" : "disabled", privacy: .public)")
        return result
    }

    @discardableResult
    static func requestScreenRecording() -> Bool {
        screenRecordingCache = nil
        return CGRequestScreenCaptureAccess()
    }

    private static var screenRecordingCache: Bool?

    /// Screen recording only takes effect for a process that starts after the
    /// grant, so the app has to relaunch itself.
    static func restartApp() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    static func openSettings(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
