import Foundation

final class MonitorSettingsStore: ObservableObject {
    static let shared = MonitorSettingsStore()

    private let defaults = UserDefaults.standard

    @Published var monitorEnabled: Bool {
        didSet { defaults.set(monitorEnabled, forKey: Keys.monitorEnabled) }
    }
    @Published var enabledModules: Set<ModuleKind> {
        didSet { saveEnabledModules() }
    }
    @Published var statusBarStyle: StatusBarStyle {
        didSet { defaults.set(statusBarStyle.rawValue, forKey: Keys.statusBarStyle) }
    }
    @Published var powerDisplayMode: PowerDisplayMode {
        didSet { defaults.set(powerDisplayMode.rawValue, forKey: Keys.powerDisplayMode) }
    }
    @Published var showPowerSign: Bool {
        didSet { defaults.set(showPowerSign, forKey: Keys.showPowerSign) }
    }
    @Published var temperatureUnit: TemperatureUnit {
        didSet { defaults.set(temperatureUnit.rawValue, forKey: Keys.temperatureUnit) }
    }
    @Published var refreshInterval: Double {
        didSet { defaults.set(refreshInterval, forKey: Keys.refreshInterval) }
    }
    @Published var highPowerWarningWatts: Double {
        didSet { defaults.set(highPowerWarningWatts, forKey: Keys.highPowerWarningWatts) }
    }
    @Published var lowBatteryAutoReleaseKeepAwake: Bool {
        didSet { defaults.set(lowBatteryAutoReleaseKeepAwake, forKey: Keys.lowBatteryAutoRelease) }
    }
    @Published var lowBatteryThresholdPercent: Int {
        didSet { defaults.set(lowBatteryThresholdPercent, forKey: Keys.lowBatteryThreshold) }
    }
    @Published var restoreLidSleepOnQuit: Bool {
        didSet { defaults.set(restoreLidSleepOnQuit, forKey: Keys.restoreLidSleepOnQuit) }
    }

    private enum Keys {
        static let monitorEnabled = "Monitor.Enabled"
        static let enabledModules = "Monitor.EnabledModules"
        static let statusBarStyle = "Monitor.StatusBarStyle"
        static let powerDisplayMode = "Monitor.PowerDisplayMode"
        static let showPowerSign = "Monitor.ShowPowerSign"
        static let temperatureUnit = "Monitor.TemperatureUnit"
        static let refreshInterval = "Monitor.RefreshInterval"
        static let highPowerWarningWatts = "Monitor.HighPowerWarningWatts"
        static let lowBatteryAutoRelease = "Monitor.LowBatteryAutoRelease"
        static let lowBatteryThreshold = "Monitor.LowBatteryThreshold"
        static let restoreLidSleepOnQuit = "Monitor.RestoreLidSleepOnQuit"
    }

    private init() {
        self.monitorEnabled = defaults.object(forKey: Keys.monitorEnabled) as? Bool ?? true

        if let saved = defaults.stringArray(forKey: Keys.enabledModules) {
            self.enabledModules = Set(saved.compactMap(ModuleKind.init(rawValue:)))
        } else {
            self.enabledModules = [.power, .cpu, .temperature, .fan]
        }

        self.statusBarStyle = StatusBarStyle(rawValue: defaults.string(forKey: Keys.statusBarStyle) ?? "") ?? .textOnly
        self.powerDisplayMode = PowerDisplayMode(rawValue: defaults.string(forKey: Keys.powerDisplayMode) ?? "") ?? .smart
        self.showPowerSign = defaults.object(forKey: Keys.showPowerSign) as? Bool ?? true
        self.temperatureUnit = TemperatureUnit(rawValue: defaults.string(forKey: Keys.temperatureUnit) ?? "") ?? .celsius

        let interval = defaults.double(forKey: Keys.refreshInterval)
        self.refreshInterval = interval > 0 ? interval : 2.0

        let warnW = defaults.double(forKey: Keys.highPowerWarningWatts)
        self.highPowerWarningWatts = warnW > 0 ? warnW : 18.0

        self.lowBatteryAutoReleaseKeepAwake = defaults.object(forKey: Keys.lowBatteryAutoRelease) as? Bool ?? true
        let threshold = defaults.integer(forKey: Keys.lowBatteryThreshold)
        self.lowBatteryThresholdPercent = threshold > 0 ? threshold : 15
        self.restoreLidSleepOnQuit = defaults.object(forKey: Keys.restoreLidSleepOnQuit) as? Bool ?? true
    }

    func toggleModule(_ module: ModuleKind) {
        if enabledModules.contains(module) {
            enabledModules.remove(module)
        } else {
            enabledModules.insert(module)
        }
    }

    private func saveEnabledModules() {
        defaults.set(enabledModules.map(\.rawValue), forKey: Keys.enabledModules)
    }
}
