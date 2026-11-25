import Foundation

enum ModuleKind: String, CaseIterable, Identifiable, Codable {
    case power
    case cpu
    case temperature
    case fan
    case memory
    case gpu
    case network
    case disk

    var id: String { rawValue }

    var title: String {
        switch self {
        case .power: return "功率 / 电池"
        case .cpu: return "CPU"
        case .temperature: return "温度"
        case .fan: return "风扇"
        case .memory: return "内存"
        case .gpu: return "GPU"
        case .network: return "网络"
        case .disk: return "磁盘"
        }
    }

    var shortLabel: String {
        switch self {
        case .power: return "PWR"
        case .cpu: return "CPU"
        case .temperature: return "TMP"
        case .fan: return "FAN"
        case .memory: return "MEM"
        case .gpu: return "GPU"
        case .network: return "NET"
        case .disk: return "DSK"
        }
    }

    var sfSymbol: String {
        switch self {
        case .power: return "bolt.fill"
        case .cpu: return "cpu"
        case .temperature: return "thermometer.medium"
        case .fan: return "fan"
        case .memory: return "memorychip"
        case .gpu: return "square.grid.3x3.fill"
        case .network: return "arrow.up.arrow.down"
        case .disk: return "internaldrive"
        }
    }
}

enum PowerDisplayMode: String, CaseIterable, Identifiable, Codable {
    case smart
    case batteryOnly
    case systemLoad

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smart: return "智能（放电看电池，满电看整机）"
        case .batteryOnly: return "电池充放电功率"
        case .systemLoad: return "整机实时总功耗"
        }
    }
}

enum StatusBarStyle: String, CaseIterable, Identifiable, Codable {
    case textOnly
    case textWithSparkline

    var id: String { rawValue }

    var title: String {
        switch self {
        case .textOnly: return "紧凑文字"
        case .textWithSparkline: return "文字 + 曲线"
        }
    }
}

enum TemperatureUnit: String, CaseIterable, Identifiable, Codable {
    case celsius
    case fahrenheit

    var id: String { rawValue }

    var symbol: String { self == .celsius ? "°C" : "°F" }

    func format(_ celsius: Double) -> String {
        let value = self == .celsius ? celsius : (celsius * 9.0 / 5.0 + 32.0)
        return String(format: "%.0f%@", value, symbol)
    }

    func formatPrecise(_ celsius: Double) -> String {
        let value = self == .celsius ? celsius : (celsius * 9.0 / 5.0 + 32.0)
        return String(format: "%.1f%@", value, symbol)
    }
}

struct PowerSnapshot {
    var batteryPercent: Int = 0
    var voltageV: Double = 0
    var amperageA: Double = 0           // Negative = discharging, positive = charging
    var batteryWatts: Double = 0        // Negative = discharging, positive = charging
    var systemLoadWatts: Double? = nil  // Total system power draw (SMC PSTR / PowerTelemetryData.SystemLoad)
    var adapterInputWatts: Double = 0   // Wall adapter real-time input (SMC PDTR / PowerTelemetryData.SystemPowerIn)
    var adapterRatedWatts: Int = 0      // AdapterDetails.Watts if plugged in
    var isExternalConnected: Bool = false
    var isCharging: Bool = false
    var isFullyCharged: Bool = false
    var timeRemainingMinutes: Int? = nil
    var batteryTempC: Double? = nil
    var cycleCount: Int = 0
    var healthPercent: Double = 100
    var nominalCapacityMah: Int = 0
    var designCapacityMah: Int = 0

    /// Primary wattage shown in menu bar based on chosen mode.
    func primaryWatts(mode: PowerDisplayMode) -> (watts: Double, isChargingSign: Bool, label: String) {
        switch mode {
        case .batteryOnly:
            return (batteryWatts, batteryWatts > 0.2, isCharging ? "充电" : (isExternalConnected ? "稳态" : "放电"))
        case .systemLoad:
            let w = systemLoadWatts ?? abs(batteryWatts)
            return (w, false, "整机")
        case .smart:
            if !isExternalConnected {
                // Discharging: show negative or magnitude cleanly; keep sign negative internally
                return (batteryWatts, false, "放电")
            } else if isCharging && batteryWatts > 0.5 {
                return (batteryWatts, true, "充电")
            } else {
                let w = systemLoadWatts ?? adapterInputWatts
                return (w, false, "插电")
            }
        }
    }

    /// Magnitude of system/battery consumption used for high-power alert color.
    var effectiveDrawWatts: Double {
        if !isExternalConnected {
            return max(abs(batteryWatts), systemLoadWatts ?? 0)
        }
        return systemLoadWatts ?? 0
    }
}

struct FanReading: Identifiable {
    let id: Int
    let name: String
    let currentRPM: Double
    let minRPM: Double
    let maxRPM: Double

    var ratio: Double {
        guard maxRPM > 0 else { return 0 }
        return min(max(currentRPM / maxRPM, 0), 1)
    }
}

struct TemperatureSnapshot {
    var cpuMaxC: Double? = nil
    var cpuAvgC: Double? = nil
    var gpuAvgC: Double? = nil
    var batteryC: Double? = nil
    var sensors: [(name: String, celsius: Double)] = []

    var primaryC: Double? {
        cpuAvgC ?? cpuMaxC ?? gpuAvgC ?? batteryC
    }
}

struct CPUSnapshot {
    var totalUsage: Double = 0      // 0...100
    var userUsage: Double = 0
    var systemUsage: Double = 0
    var idleUsage: Double = 100
    var perCoreUsage: [Double] = []
    var loadAverage: (Double, Double, Double) = (0, 0, 0)
    var coreCount: Int = 0
    var chipName: String = ""
}

struct MemorySnapshot {
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var activeBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    var appBytes: UInt64 = 0
    var freeBytes: UInt64 = 0
    var swapUsedBytes: UInt64 = 0
    var swapTotalBytes: UInt64 = 0

    var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes), 0), 1)
    }
}

struct GPUSnapshot {
    var modelName: String = ""
    var deviceUtilization: Double = 0   // 0...100
    var rendererUtilization: Double = 0
    var tilerUtilization: Double = 0
    var inUseMemoryBytes: UInt64 = 0
}

struct NetworkSnapshot {
    var uploadBytesPerSec: Double = 0
    var downloadBytesPerSec: Double = 0
    var primaryInterface: String = ""
}

struct DiskSnapshot {
    var totalBytes: UInt64 = 0
    var freeBytes: UInt64 = 0
    var readBytesPerSec: Double = 0
    var writeBytesPerSec: Double = 0

    var usedBytes: UInt64 { totalBytes > freeBytes ? totalBytes - freeBytes : 0 }
    var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes), 0), 1)
    }
}

struct ProcessEnergyItem: Identifiable {
    let id: Int32        // PID
    let name: String
    let cpuPercent: Double
    let memoryBytes: UInt64
}

struct SleepAssertionItem: Identifiable {
    let id: String
    let pid: Int32
    let processName: String
    let assertionType: String
    let reason: String
}

struct MetricsSnapshot {
    var timestamp: Date = Date()
    var power = PowerSnapshot()
    var cpu = CPUSnapshot()
    var temperature = TemperatureSnapshot()
    var fans: [FanReading] = []
    var memory = MemorySnapshot()
    var gpu = GPUSnapshot()
    var network = NetworkSnapshot()
    var disk = DiskSnapshot()
}

enum ByteFormatter {
    static func rate(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 {
            return String(format: "%.0f B/s", max(0, bytesPerSec))
        } else if bytesPerSec < 1024 * 1024 {
            return String(format: "%.0f KB/s", bytesPerSec / 1024)
        } else if bytesPerSec < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB/s", bytesPerSec / (1024 * 1024))
        } else {
            return String(format: "%.2f GB/s", bytesPerSec / (1024 * 1024 * 1024))
        }
    }

    static func compactRate(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 {
            return "0K"
        } else if bytesPerSec < 1024 * 1024 {
            return String(format: "%.0fK", bytesPerSec / 1024)
        } else {
            return String(format: "%.1fM", bytesPerSec / (1024 * 1024))
        }
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 100 {
            return String(format: "%.0f GB", gb)
        }
        return String(format: "%.1f GB", gb)
    }

    static func megabytesOrGB(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1024 {
            return String(format: "%.1f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", mb)
    }

    static func duration(minutes: Int?) -> String {
        guard let m = minutes, m > 0, m < 60000 else { return "计算中" }
        let h = m / 60
        let rem = m % 60
        if h > 0 {
            return "\(h)h \(rem)m"
        }
        return "\(rem)m"
    }
}
