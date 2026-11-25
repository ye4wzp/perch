import Foundation
import IOKit

/// Direct 80-byte IOKit AppleSMC reader (no sudo, no subprocesses).
/// Uses flat byte buffer to match AppleSMC's exact C ABI struct layout on arm64 & x86_64.
final class SMCReader {
    private var conn: io_connect_t = 0
    private var keyInfoCache: [String: (size: UInt32, type: String)] = [:]
    private let lock = NSLock()

    // Known Apple Silicon & Intel temperature keys
    private let cpuTempKeys = [
        "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b", "Tp0f", "Tp0j",
        "TC0P", "TC0D", "TC0E", "TC0F"
    ]
    private let gpuTempKeys = [
        "Tg05", "Tg0D", "Tg0L", "Tg0T", "Tg04", "Tg0C", "TG0D", "TG0P"
    ]
    private let batteryTempKeys = ["TB0T", "TB1T", "TB2T"]

    private var activeCpuKeys: [String] = []
    private var activeGpuKeys: [String] = []
    private var activeBatteryKeys: [String] = []
    private var keysProbed = false

    init() {
        open()
    }

    deinit {
        close()
    }

    private func open() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        if IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS {
            self.conn = connection
        }
    }

    private func close() {
        if conn != 0 {
            IOServiceClose(conn)
            conn = 0
        }
    }

    private func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func fromFourCC(_ v: UInt32) -> String {
        String(
            bytes: [
                UInt8((v >> 24) & 0xFF),
                UInt8((v >> 16) & 0xFF),
                UInt8((v >> 8) & 0xFF),
                UInt8(v & 0xFF)
            ],
            encoding: .ascii
        ) ?? ""
    }

    private func getKeyInfo(_ key: String) -> (size: UInt32, type: String)? {
        if let cached = keyInfoCache[key] {
            return cached
        }
        guard conn != 0 else { return nil }
        var inp = [UInt8](repeating: 0, count: 80)
        var out = [UInt8](repeating: 0, count: 80)
        let k = fourCC(key)
        withUnsafeBytes(of: k) { inp.replaceSubrange(0..<4, with: $0) }
        inp[42] = 9 // kSMCGetKeyInfo
        var outSize = 80
        let kr = IOConnectCallStructMethod(conn, 2, &inp, 80, &out, &outSize)
        guard kr == KERN_SUCCESS, out[40] == 0 else { return nil }

        let size = out.withUnsafeBytes { $0.load(fromByteOffset: 28, as: UInt32.self) }
        let typeNum = out.withUnsafeBytes { $0.load(fromByteOffset: 32, as: UInt32.self) }
        let info = (size: size, type: fromFourCC(typeNum))
        keyInfoCache[key] = info
        return info
    }

    func readDouble(_ key: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return readDoubleUnlocked(key)
    }

    private func readDoubleUnlocked(_ key: String) -> Double? {
        guard conn != 0, let info = getKeyInfo(key), info.size > 0, info.size <= 32 else { return nil }
        var inp = [UInt8](repeating: 0, count: 80)
        var out = [UInt8](repeating: 0, count: 80)
        let k = fourCC(key)
        withUnsafeBytes(of: k) { inp.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: info.size) { inp.replaceSubrange(28..<32, with: $0) }
        inp[42] = 5 // kSMCReadKey
        var outSize = 80
        let kr = IOConnectCallStructMethod(conn, 2, &inp, 80, &out, &outSize)
        guard kr == KERN_SUCCESS, out[40] == 0 else { return nil }

        let bytes = Array(out[48..<(48 + Int(info.size))])
        switch info.type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let val = bytes.withUnsafeBytes { $0.load(as: Float.self) }
            return val.isFinite ? Double(val) : nil
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            return Double(Int8(bitPattern: bytes[0])) + Double(bytes[1]) / 256.0
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case "ui8 ":
            return Double(bytes[0])
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            let v = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            return Double(v)
        case "si16":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(Int16(bitPattern: raw))
        default:
            return nil
        }
    }

    private func probeTemperatureKeysIfNeeded() {
        guard !keysProbed else { return }
        keysProbed = true
        activeCpuKeys = cpuTempKeys.filter {
            if let v = readDoubleUnlocked($0), v > 5, v < 125 { return true }
            return false
        }
        activeGpuKeys = gpuTempKeys.filter {
            if let v = readDoubleUnlocked($0), v > 5, v < 125 { return true }
            return false
        }
        activeBatteryKeys = batteryTempKeys.filter {
            if let v = readDoubleUnlocked($0), v > 5, v < 90 { return true }
            return false
        }
    }

    func readSystemPowerWatts() -> Double? {
        guard let v = readDouble("PSTR"), v >= 0, v < 300 else { return nil }
        return v
    }

    func readAdapterInputWatts() -> Double? {
        guard let v = readDouble("PDTR"), v >= 0, v < 300 else { return nil }
        return v
    }

    func readFans() -> [FanReading] {
        lock.lock()
        defer { lock.unlock() }
        guard let countVal = readDoubleUnlocked("FNum") else { return [] }
        let count = Int(countVal)
        guard count > 0, count <= 8 else { return [] }
        var result: [FanReading] = []
        for i in 0..<count {
            let current = readDoubleUnlocked("F\(i)Ac") ?? 0
            let minRPM = readDoubleUnlocked("F\(i)Mn") ?? 0
            let maxRPM = readDoubleUnlocked("F\(i)Mx") ?? 6000
            let label = count == 1 ? "风扇" : (i == 0 ? "左风扇" : "右风扇")
            result.append(FanReading(id: i, name: label, currentRPM: max(0, current), minRPM: minRPM, maxRPM: maxRPM))
        }
        return result
    }

    func readTemperatures() -> TemperatureSnapshot {
        lock.lock()
        defer { lock.unlock() }
        probeTemperatureKeysIfNeeded()

        var snap = TemperatureSnapshot()
        let cpuVals = activeCpuKeys.compactMap { readDoubleUnlocked($0) }.filter { $0 > 5 && $0 < 125 }
        let gpuVals = activeGpuKeys.compactMap { readDoubleUnlocked($0) }.filter { $0 > 5 && $0 < 125 }
        let batVals = activeBatteryKeys.compactMap { readDoubleUnlocked($0) }.filter { $0 > 5 && $0 < 90 }

        if !cpuVals.isEmpty {
            snap.cpuAvgC = cpuVals.reduce(0, +) / Double(cpuVals.count)
            snap.cpuMaxC = cpuVals.max()
            snap.sensors.append(("CPU 核心均温", snap.cpuAvgC!))
            snap.sensors.append(("CPU 核心峰值", snap.cpuMaxC!))
        }
        if !gpuVals.isEmpty {
            snap.gpuAvgC = gpuVals.reduce(0, +) / Double(gpuVals.count)
            snap.sensors.append(("GPU 芯片温度", snap.gpuAvgC!))
        }
        if !batVals.isEmpty {
            snap.batteryC = batVals.reduce(0, +) / Double(batVals.count)
            snap.sensors.append(("电池传感器", snap.batteryC!))
        }

        // Fallback to IOHID temperature sensors if SMC temperature keys were empty
        if snap.cpuAvgC == nil {
            let hid = readHIDTemperatures()
            if !hid.isEmpty {
                let cpuHid = hid.filter { $0.name.lowercased().contains("tdie") || $0.name.lowercased().contains("cpu") }
                if !cpuHid.isEmpty {
                    let avg = cpuHid.map(\.celsius).reduce(0, +) / Double(cpuHid.count)
                    snap.cpuAvgC = avg
                    snap.cpuMaxC = cpuHid.map(\.celsius).max()
                    snap.sensors.append(("SoC 芯片温度", avg))
                }
            }
        }

        return snap
    }

    private func readHIDTemperatures() -> [(name: String, celsius: Double)] {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return [] }
        defer { dlclose(handle) }

        typealias CreateFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
        typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void
        typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> CFArray?
        typealias CopyPropFn = @convention(c) (UnsafeMutableRawPointer, CFString) -> CFTypeRef?
        typealias CopyEventFn = @convention(c) (UnsafeMutableRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
        typealias GetFloatFn = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Double

        guard
            let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
            let setMatchSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
            let copySvcsSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
            let copyPropSym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
            let copyEventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
            let getFloatSym = dlsym(handle, "IOHIDEventGetFloatValue")
        else { return [] }

        let create = unsafeBitCast(createSym, to: CreateFn.self)
        let setMatch = unsafeBitCast(setMatchSym, to: SetMatchingFn.self)
        let copySvcs = unsafeBitCast(copySvcsSym, to: CopyServicesFn.self)
        let copyProp = unsafeBitCast(copyPropSym, to: CopyPropFn.self)
        let copyEvent = unsafeBitCast(copyEventSym, to: CopyEventFn.self)
        let getFloat = unsafeBitCast(getFloatSym, to: GetFloatFn.self)

        guard let client = create(kCFAllocatorDefault) else { return [] }
        defer { Unmanaged<AnyObject>.fromOpaque(client).release() }

        let filter: NSDictionary = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5]
        setMatch(client, filter)
        guard let services = copySvcs(client) as? [AnyObject] else { return [] }

        var readings: [(String, Double)] = []
        for s in services {
            let ptr = Unmanaged.passUnretained(s).toOpaque()
            let name = (copyProp(ptr, "Product" as CFString) as? String) ?? "Sensor"
            if let ev = copyEvent(ptr, 15, 0, 0) {
                let val = getFloat(ev, 15 << 16)
                Unmanaged<AnyObject>.fromOpaque(ev).release()
                if val > 5 && val < 125 {
                    readings.append((name, val))
                }
            }
        }
        return readings
    }
}
