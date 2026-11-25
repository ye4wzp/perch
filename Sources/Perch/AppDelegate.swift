import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitorController: MonitorStatusController?
    private var controller: MenuBarController?

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            if running.count > 1 {
                NSApp.terminate(nil)
                return
            }
        }
        let monitor = MonitorStatusController()
        self.monitorController = monitor
        self.controller = MenuBarController(monitorController: monitor)
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        monitorController?.stopAndCleanup()
    }
}
