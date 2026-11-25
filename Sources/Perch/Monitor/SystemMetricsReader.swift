import Foundation
import Darwin
import IOKit

/// Native macOS Mach / IOKit / BSD readers for CPU, Memory, GPU, Network, and Disk.
/// Zero subprocess spawning, minimal CPU footprint.
final class SystemMetricsReader {
    private var prevCPUInfo: [Int32] = []
    private var prevCoreCount: natural_t = 0

    private var prevNetIn: UInt64 = 0
    private var prevNetOut: UInt64 = 0
    private var prevNetTime: CFAbsoluteTime = 0

    private var prevDiskRead: UInt64 = 0
    private var prevDiskWrite: UInt64 = 0
    private var prevDiskTime: CFAbsoluteTime = 0

    private let chipName: String
    private let totalMemoryBytes: UInt64

    init() {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        if size > 0 {
            var buf = [CChar](repeating: 0, count: size)
            sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
            self.chipName = String(cString: buf)
        } else {
            self.chipName = "Apple Silicon"
        }
        self.totalMemoryBytes = ProcessInfo.processInfo.physicalMemory
    }

    // MARK: - CPU (Mach host_processor_info)

    func readCPU() -> CPUSnapshot {
        var snap = CPUSnapshot()
        snap.chipName = chipName

        var loadAvg = [Double](repeating: 0, count: 3)
        if getloadavg(&loadAvg, 3) == 3 {
            snap.loadAverage = (loadAvg[0], loadAvg[1], loadAvg[2])
        }

        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCpuInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCpuInfo
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return snap }
        defer {
            let byteCount = vm_size_t(numCpuInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteCount)
        }

        let current = Array(UnsafeBufferPointer(start: info, count: Int(numCpuInfo)))
        snap.coreCount = Int(numCPUs)

        if prevCPUInfo.count == current.count && prevCoreCount == numCPUs {
            var sumUser: Double = 0
            var sumSys: Double = 0
            var sumIdle: Double = 0
            var cores: [Double] = []
            cores.reserveCapacity(Int(numCPUs))

            let stride = Int(CPU_STATE_MAX)
            for i in 0..<Int(numCPUs) {
                let base = i * stride
                let dUser = Double(UInt32(bitPattern: current[base + Int(CPU_STATE_USER)]) &- UInt32(bitPattern: prevCPUInfo[base + Int(CPU_STATE_USER)]))
                let dNice = Double(UInt32(bitPattern: current[base + Int(CPU_STATE_NICE)]) &- UInt32(bitPattern: prevCPUInfo[base + Int(CPU_STATE_NICE)]))
                let dSys = Double(UInt32(bitPattern: current[base + Int(CPU_STATE_SYSTEM)]) &- UInt32(bitPattern: prevCPUInfo[base + Int(CPU_STATE_SYSTEM)]))
                let dIdle = Double(UInt32(bitPattern: current[base + Int(CPU_STATE_IDLE)]) &- UInt32(bitPattern: prevCPUInfo[base + Int(CPU_STATE_IDLE)]))

                let user = dUser + dNice
                let total = user + dSys + dIdle
                if total > 0 {
                    cores.append(((user + dSys) / total) * 100.0)
                } else {
                    cores.append(0)
                }
                sumUser += user
                sumSys += dSys
                sumIdle += dIdle
            }

            let grandTotal = sumUser + sumSys + sumIdle
            if grandTotal > 0 {
                snap.userUsage = (sumUser / grandTotal) * 100.0
                snap.systemUsage = (sumSys / grandTotal) * 100.0
                snap.idleUsage = (sumIdle / grandTotal) * 100.0
                snap.totalUsage = min(max(snap.userUsage + snap.systemUsage, 0), 100)
            }
            snap.perCoreUsage = cores
        }

        prevCPUInfo = current
        prevCoreCount = numCPUs
        return snap
    }

    // MARK: - Memory (Mach host_statistics64 + vm.swapusage)

    func readMemory() -> MemorySnapshot {
        var snap = MemorySnapshot()
        snap.totalBytes = totalMemoryBytes

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let pSize = UInt64(pageSize)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let active = UInt64(stats.active_count) * pSize
            let wired = UInt64(stats.wire_count) * pSize
            let compressed = UInt64(stats.compressor_page_count) * pSize
            let internalPages = UInt64(stats.internal_page_count) * pSize
            let purgeable = UInt64(stats.purgeable_count) * pSize
            let appMem = internalPages > purgeable ? (internalPages - purgeable) : internalPages

            // Matches macOS Activity Monitor "Memory Used" = App Memory + Wired + Compressed
            let used = appMem + wired + compressed
            snap.activeBytes = active
            snap.wiredBytes = wired
            snap.compressedBytes = compressed
            snap.appBytes = appMem
            snap.usedBytes = min(used, totalMemoryBytes)
            snap.freeBytes = totalMemoryBytes > snap.usedBytes ? (totalMemoryBytes - snap.usedBytes) : 0
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            snap.swapUsedBytes = swap.xsu_used
            snap.swapTotalBytes = swap.xsu_total
        }

        return snap
    }

    // MARK: - GPU (IOKit IOAccelerator / AGXAccelerator)

    func readGPU() -> GPUSnapshot {
        var snap = GPUSnapshot()
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator)
        guard kr == KERN_SUCCESS else { return snap }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            var unmanaged: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let props = unmanaged?.takeRetainedValue() as? [String: Any]
            else { continue }

            if let model = props["model"] as? String {
                snap.modelName = model
            }
            if let perf = props["PerformanceStatistics"] as? [String: Any] {
                if let dev = (perf["Device Utilization %"] as? NSNumber)?.doubleValue {
                    snap.deviceUtilization = dev
                }
                if let rend = (perf["Renderer Utilization %"] as? NSNumber)?.doubleValue {
                    snap.rendererUtilization = rend
                }
                if let tiler = (perf["Tiler Utilization %"] as? NSNumber)?.doubleValue {
                    snap.tilerUtilization = tiler
                }
                if let mem = (perf["In use system memory"] as? NSNumber)?.uint64Value {
                    snap.inUseMemoryBytes = mem
                }
                break
            }
        }
        return snap
    }

    // MARK: - Network (BSD getifaddrs)

    func readNetwork() -> NetworkSnapshot {
        var snap = NetworkSnapshot()
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return snap }
        defer { freeifaddrs(ifaddrPtr) }

        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var activeName = ""

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let name = String(cString: current.pointee.ifa_name)
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            // Count physical/primary en* interfaces only to avoid double-counting utun/bridge tunnels
            if isUp && !isLoopback && name.hasPrefix("en"),
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let data = current.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                let ibytes = UInt64(data.pointee.ifi_ibytes)
                let obytes = UInt64(data.pointee.ifi_obytes)
                if ibytes > 0 || obytes > 0 {
                    totalIn &+= ibytes
                    totalOut &+= obytes
                    if activeName.isEmpty { activeName = name }
                }
            }
            ptr = current.pointee.ifa_next
        }

        let now = CFAbsoluteTimeGetCurrent()
        if prevNetTime > 0 {
            let dt = now - prevNetTime
            if dt > 0.1 {
                let dIn = totalIn >= prevNetIn ? Double(totalIn - prevNetIn) : 0
                let dOut = totalOut >= prevNetOut ? Double(totalOut - prevNetOut) : 0
                snap.downloadBytesPerSec = dIn / dt
                snap.uploadBytesPerSec = dOut / dt
            }
        }
        prevNetIn = totalIn
        prevNetOut = totalOut
        prevNetTime = now
        snap.primaryInterface = activeName
        return snap
    }

    // MARK: - Disk (statfs + IOBlockStorageDriver)

    func readDisk() -> DiskSnapshot {
        var snap = DiskSnapshot()
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: "/") {
            if let total = attrs[.systemSize] as? NSNumber { snap.totalBytes = total.uint64Value }
            if let free = attrs[.systemFreeSize] as? NSNumber { snap.freeBytes = free.uint64Value }
        }
        // Prefer volumeAvailableCapacityForImportantUsage for APFS accuracy
        if let url = URL(string: "file:///"),
           let vals = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            if let t = vals.volumeTotalCapacity { snap.totalBytes = UInt64(t) }
            if let f = vals.volumeAvailableCapacityForImportantUsage { snap.freeBytes = UInt64(max(0, f)) }
        }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }
            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer {
                    IOObjectRelease(service)
                    service = IOIteratorNext(iterator)
                }
                var props: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                   let dict = props?.takeRetainedValue() as? [String: Any],
                   let stats = dict["Statistics"] as? [String: Any] {
                    if let r = stats["Bytes (Read)"] as? NSNumber { totalRead &+= r.uint64Value }
                    if let w = stats["Bytes (Write)"] as? NSNumber { totalWrite &+= w.uint64Value }
                }
            }
        }

        let now = CFAbsoluteTimeGetCurrent()
        if prevDiskTime > 0 {
            let dt = now - prevDiskTime
            if dt > 0.1 {
                snap.readBytesPerSec = totalRead >= prevDiskRead ? Double(totalRead - prevDiskRead) / dt : 0
                snap.writeBytesPerSec = totalWrite >= prevDiskWrite ? Double(totalWrite - prevDiskWrite) / dt : 0
            }
        }
        prevDiskRead = totalRead
        prevDiskWrite = totalWrite
        prevDiskTime = now
        return snap
    }
}
