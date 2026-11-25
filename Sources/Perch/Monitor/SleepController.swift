import Foundation
import AppKit
import IOKit.pwr_mgt

enum KeepAwakeDuration: Int, CaseIterable, Identifiable {
    case indefinite = 0
    case minutes30 = 30
    case minutes60 = 60
    case minutes120 = 120

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .indefinite: return "一直保持"
        case .minutes30: return "30 分钟"
        case .minutes60: return "1 小时"
        case .minutes120: return "2 小时"
        }
    }
}

/// Manages:
/// 1. Keep Display Awake (native IOPMAssertion, zero sudo, optional timer + low-battery guard)
/// 2. Lid-Closed No Sleep (true macOS clamshell sleep disable via `pmset -a disablesleep 1/0` with native Touch ID/password auth)
final class SleepController: ObservableObject {
    @Published private(set) var keepDisplayAwake: Bool = false
    @Published private(set) var keepAwakeExpiresAt: Date? = nil
    @Published var selectedDuration: KeepAwakeDuration = .indefinite

    @Published private(set) var lidClosedNoSleep: Bool = false
    @Published private(set) var isUpdatingLidSleep: Bool = false
    @Published var lastErrorMessage: String? = nil

    private var displayAssertionID: IOPMAssertionID = 0
    private var lidSleepAssertionID: IOPMAssertionID = 0
    private var expiryTimer: Timer?

    init() {
        refreshLidSleepStatus()
    }

    deinit {
        releaseDisplayAssertion()
        releaseLidAssertion()
    }

    // MARK: - Keep Display Awake (No sudo)

    func setKeepDisplayAwake(_ enable: Bool, duration: KeepAwakeDuration? = nil) {
        if let duration {
            selectedDuration = duration
        }
        if enable {
            releaseDisplayAssertion()
            var id: IOPMAssertionID = 0
            let reason = "Perch 保持亮屏" as CFString
            let kr = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &id
            )
            if kr == kIOReturnSuccess {
                displayAssertionID = id
                keepDisplayAwake = true
                lastErrorMessage = nil
                scheduleExpiryIfNeeded()
            } else {
                keepDisplayAwake = false
                lastErrorMessage = "无法开启保持亮屏（IOKit 错误 \(kr)）"
            }
        } else {
            releaseDisplayAssertion()
            keepDisplayAwake = false
            keepAwakeExpiresAt = nil
            expiryTimer?.invalidate()
            expiryTimer = nil
        }
    }

    func toggleKeepDisplayAwake() {
        setKeepDisplayAwake(!keepDisplayAwake)
    }

    func handleLowBatteryIfNeeded(batteryPercent: Int, isExternalConnected: Bool, settings: MonitorSettingsStore) {
        guard keepDisplayAwake,
              !isExternalConnected,
              settings.lowBatteryAutoReleaseKeepAwake,
              batteryPercent > 0,
              batteryPercent <= settings.lowBatteryThresholdPercent
        else { return }
        DispatchQueue.main.async { [weak self] in
            self?.setKeepDisplayAwake(false)
            self?.lastErrorMessage = "电量低于 \(settings.lowBatteryThresholdPercent)%，已自动关闭保持亮屏"
        }
    }

    var keepAwakeRemainingText: String? {
        guard keepDisplayAwake, let exp = keepAwakeExpiresAt else { return nil }
        let rem = Int(exp.timeIntervalSinceNow)
        if rem <= 0 { return nil }
        let h = rem / 3600
        let m = (rem % 3600) / 60
        if h > 0 { return "剩余 \(h)h \(m)m" }
        return "剩余 \(max(1, m))m"
    }

    private func scheduleExpiryIfNeeded() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard selectedDuration.rawValue > 0 else {
            keepAwakeExpiresAt = nil
            return
        }
        let secs = TimeInterval(selectedDuration.rawValue * 60)
        keepAwakeExpiresAt = Date().addingTimeInterval(secs)
        expiryTimer = Timer.scheduledTimer(withTimeInterval: secs, repeats: false) { [weak self] _ in
            self?.setKeepDisplayAwake(false)
        }
    }

    private func releaseDisplayAssertion() {
        if displayAssertionID != 0 {
            IOPMAssertionRelease(displayAssertionID)
            displayAssertionID = 0
        }
    }

    private func createLidAssertion() {
        releaseLidAssertion()
        var id: IOPMAssertionID = 0
        let kr = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Perch 合盖不休眠" as CFString,
            &id
        )
        if kr == kIOReturnSuccess {
            lidSleepAssertionID = id
        }
    }

    private func releaseLidAssertion() {
        if lidSleepAssertionID != 0 {
            IOPMAssertionRelease(lidSleepAssertionID)
            lidSleepAssertionID = 0
        }
    }

    // MARK: - Lid-Closed No Sleep (`pmset -a disablesleep 1/0`)

    func refreshLidSleepStatus() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let disabled = Self.querySystemSleepDisabled()
            DispatchQueue.main.async {
                self?.lidClosedNoSleep = disabled
                if disabled {
                    self?.createLidAssertion()
                } else {
                    self?.releaseLidAssertion()
                }
            }
        }
    }

    func setLidClosedNoSleep(_ enable: Bool) {
        guard !isUpdatingLidSleep else { return }
        isUpdatingLidSleep = true
        lastErrorMessage = nil

        let targetVal = enable ? 1 : 0
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let scriptSource = "do shell script \"/usr/bin/pmset -a disablesleep \(targetVal)\" with administrator privileges"
            var errDict: NSDictionary?
            let script = NSAppleScript(source: scriptSource)
            _ = script?.executeAndReturnError(&errDict)

            let actualState = Self.querySystemSleepDisabled()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isUpdatingLidSleep = false
                self.lidClosedNoSleep = actualState
                if actualState {
                    self.createLidAssertion()
                } else {
                    self.releaseLidAssertion()
                }
                if let err = errDict {
                    let code = (err[NSAppleScript.errorNumber] as? Int) ?? 0
                    // -128 = user cancelled auth prompt, treat silently
                    if code != -128 {
                        let msg = (err[NSAppleScript.errorMessage] as? String) ?? "权限验证失败"
                        self.lastErrorMessage = "合盖不休眠切换失败：\(msg)"
                    }
                }
            }
        }
    }

    func toggleLidClosedNoSleep() {
        setLidClosedNoSleep(!lidClosedNoSleep)
    }

    /// Synchronously restore system sleep on quit if enabled and configured to auto-restore.
    func cleanupBeforeTermination(restoreLidSleep: Bool) {
        releaseDisplayAssertion()
        releaseLidAssertion()
        guard restoreLidSleep && lidClosedNoSleep else { return }
        let script = NSAppleScript(source: "do shell script \"/usr/bin/pmset -a disablesleep 0\" with administrator privileges")
        var errDict: NSDictionary?
        _ = script?.executeAndReturnError(&errDict)
    }

    private static func querySystemSleepDisabled() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let text = String(data: data, encoding: .utf8) else { return false }
            for line in text.split(separator: "\n") {
                if line.contains("SleepDisabled") {
                    let parts = line.split(whereSeparator: { $0.isWhitespace })
                    if let last = parts.last, last == "1" {
                        return true
                    }
                }
            }
        } catch {
            return false
        }
        return false
    }
}
