import Foundation
import IOKit

/// Reads real-time battery voltage, current, discharge/charge wattage, PowerTelemetryData,
/// health, and remaining time directly from IOKit's AppleSmartBattery (zero subprocesses, no sudo).
final class BatteryReader {
    func read(smc: SMCReader) -> PowerSnapshot {
        var snap = PowerSnapshot()

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else {
            // Desktop Mac fallback: SMC total system power only
            snap.systemLoadWatts = smc.readSystemPowerWatts()
            snap.isExternalConnected = true
            return snap
        }
        defer { IOObjectRelease(service) }

        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &unmanagedProps, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let props = unmanagedProps?.takeRetainedValue() as? [String: Any] else {
            return snap
        }

        let currentCap = (props["CurrentCapacity"] as? Int) ?? 0
        let maxCap = (props["MaxCapacity"] as? Int) ?? 100
        if maxCap > 0 && maxCap <= 100 {
            snap.batteryPercent = min(max(currentCap, 0), 100)
        } else if maxCap > 0 {
            snap.batteryPercent = min(max(Int(round(Double(currentCap) / Double(maxCap) * 100.0)), 0), 100)
        }

        let voltageMv = (props["Voltage"] as? Int) ?? 0
        snap.voltageV = Double(voltageMv) / 1000.0

        // InstantAmperage is reported as signed mA (sometimes boxed as NSNumber with 64-bit two's complement).
        let rawAmpNum = (props["InstantAmperage"] as? NSNumber) ?? (props["Amperage"] as? NSNumber)
        let ampMa = signedInt64(rawAmpNum)
        snap.amperageA = Double(ampMa) / 1000.0
        snap.batteryWatts = snap.voltageV * snap.amperageA

        snap.isExternalConnected = (props["ExternalConnected"] as? Bool) ?? false
        snap.isCharging = (props["IsCharging"] as? Bool) ?? false
        snap.isFullyCharged = (props["FullyCharged"] as? Bool) ?? false

        if let timeRem = props["TimeRemaining"] as? Int, timeRem > 0, timeRem < 60000 {
            snap.timeRemainingMinutes = timeRem
        } else if !snap.isExternalConnected, let avgEmpty = props["AvgTimeToEmpty"] as? Int, avgEmpty > 0, avgEmpty < 60000 {
            snap.timeRemainingMinutes = avgEmpty
        } else if snap.isCharging, let avgFull = props["AvgTimeToFull"] as? Int, avgFull > 0, avgFull < 60000 {
            snap.timeRemainingMinutes = avgFull
        }

        if let tempRaw = props["Temperature"] as? Int, tempRaw > 0 {
            snap.batteryTempC = Double(tempRaw) / 100.0
        }

        snap.cycleCount = (props["CycleCount"] as? Int) ?? 0
        let designCap = (props["DesignCapacity"] as? Int) ?? 0
        let nominalCap = (props["NominalChargeCapacity"] as? Int)
            ?? (props["AppleRawMaxCapacity"] as? Int)
            ?? 0
        snap.designCapacityMah = designCap
        snap.nominalCapacityMah = nominalCap
        if designCap > 0 && nominalCap > 0 {
            snap.healthPercent = min(Double(nominalCap) / Double(designCap) * 100.0, 100.0)
        }

        if let adapter = props["AdapterDetails"] as? [String: Any], let watts = adapter["Watts"] as? Int {
            snap.adapterRatedWatts = watts
        }

        // Apple Silicon PowerTelemetryData (in mW) + SMC cross-check
        var telemetrySystemLoadW: Double?
        var telemetryPowerInW: Double?
        if let telemetry = props["PowerTelemetryData"] as? [String: Any] {
            if let sysLoadMw = (telemetry["SystemLoad"] as? NSNumber)?.doubleValue, sysLoadMw > 0 {
                telemetrySystemLoadW = sysLoadMw / 1000.0
            }
            if let powerInMw = (telemetry["SystemPowerIn"] as? NSNumber)?.doubleValue, powerInMw >= 0 {
                telemetryPowerInW = powerInMw / 1000.0
            }
        }

        let smcSysW = smc.readSystemPowerWatts()
        let smcInW = smc.readAdapterInputWatts()

        // Prefer SMC PSTR (higher update frequency) and fall back to PowerTelemetryData.SystemLoad
        if let s = smcSysW, s > 0.1 {
            snap.systemLoadWatts = s
        } else {
            snap.systemLoadWatts = telemetrySystemLoadW
        }

        if let smcIn = smcInW, smcIn > 0.1 {
            snap.adapterInputWatts = smcIn
        } else if let telIn = telemetryPowerInW {
            snap.adapterInputWatts = telIn
        }

        return snap
    }

    private func signedInt64(_ num: NSNumber?) -> Int64 {
        guard let num else { return 0 }
        return Int64(bitPattern: num.uint64Value)
    }
}
