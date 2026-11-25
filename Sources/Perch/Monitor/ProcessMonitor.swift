import Foundation
import Darwin
import IOKit.pwr_mgt

/// Native libproc CPU delta sampler + IOKit sleep-assertion inspector.
/// Zero shell subprocesses; invoked only when the dashboard popover is visible.
final class ProcessMonitor {
    private var prevProcessTicks: [Int32: UInt64] = [:]
    private var prevSampleTime: CFAbsoluteTime = 0
    private let tickToSeconds: Double
    private let selfPid = getpid()

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        if tb.denom > 0 {
            self.tickToSeconds = (Double(tb.numer) / Double(tb.denom)) / 1_000_000_000.0
        } else {
            self.tickToSeconds = 1.0 / 1_000_000_000.0
        }
    }

    func resetBaseline() {
        prevProcessTicks.removeAll(keepingCapacity: true)
        prevSampleTime = 0
    }

    func sampleTopProcesses(limit: Int = 6) -> [ProcessEnergyItem] {
        let bufferSize = proc_listallpids(nil, 0)
        guard bufferSize > 0 else { return [] }
        let capacity = Int(bufferSize) + 64
        var pids = [Int32](repeating: 0, count: capacity)
        let bytesWritten = proc_listallpids(&pids, Int32(capacity * MemoryLayout<Int32>.stride))
        guard bytesWritten > 0 else { return [] }
        let pidCount = Int(bytesWritten) / MemoryLayout<Int32>.stride

        let now = CFAbsoluteTimeGetCurrent()
        let dt = prevSampleTime > 0 ? (now - prevSampleTime) : 0

        var currentTicks: [Int32: UInt64] = Dictionary(minimumCapacity: pidCount)
        var candidates: [ProcessEnergyItem] = []
        candidates.reserveCapacity(64)

        var taskInfo = proc_taskinfo()
        let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.size)

        for i in 0..<pidCount {
            let pid = pids[i]
            guard pid > 0 else { continue }
            let ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskInfoSize)
            guard ret == taskInfoSize else { continue }

            let totalTicks = taskInfo.pti_total_user &+ taskInfo.pti_total_system
            currentTicks[pid] = totalTicks

            if dt > 0.2, let prev = prevProcessTicks[pid], totalTicks >= prev {
                let deltaTicks = totalTicks - prev
                let cpuSeconds = Double(deltaTicks) * tickToSeconds
                let cpuPct = (cpuSeconds / dt) * 100.0
                if cpuPct >= 0.3 {
                    let name = processName(for: pid)
                    candidates.append(
                        ProcessEnergyItem(
                            id: pid,
                            name: name,
                            cpuPercent: cpuPct,
                            memoryBytes: taskInfo.pti_resident_size
                        )
                    )
                }
            }
        }

        prevProcessTicks = currentTicks
        prevSampleTime = now

        candidates.sort { $0.cpuPercent > $1.cpuPercent }
        return Array(candidates.prefix(limit))
    }

    func readSleepBlockers() -> [SleepAssertionItem] {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let dict = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        else { return [] }

        var items: [SleepAssertionItem] = []
        var seenKeys = Set<String>()

        for (pidNum, assertions) in dict {
            let pid = pidNum.int32Value
            if pid == selfPid { continue }
            for entry in assertions {
                let assertType = (entry["AssertType"] as? String) ?? ""
                let isSleepBlocker = assertType.contains("PreventUserIdleSystemSleep")
                    || assertType.contains("PreventUserIdleDisplaySleep")
                    || assertType.contains("PreventSystemSleep")
                    || assertType.contains("NoIdleSleepAssertion")
                    || assertType.contains("NoDisplaySleepAssertion")
                guard isSleepBlocker else { continue }

                let procName = (entry["Process Name"] as? String)
                    ?? (entry["ProcessName"] as? String)
                    ?? processName(for: pid)
                // Skip powerd's routine "display is on" assertion so real third-party blockers stand out
                if procName == "powerd" || procName == "WindowServer" { continue }

                let reason = (entry["AssertName"] as? String) ?? assertType
                let key = "\(pid):\(assertType):\(reason)"
                if seenKeys.insert(key).inserted {
                    items.append(
                        SleepAssertionItem(
                            id: key,
                            pid: pid,
                            processName: procName,
                            assertionType: shortAssertionLabel(assertType),
                            reason: reason
                        )
                    )
                }
            }
        }
        items.sort { $0.processName.localizedCaseInsensitiveCompare($1.processName) == .orderedAscending }
        return items
    }

    private func shortAssertionLabel(_ type: String) -> String {
        if type.contains("Display") { return "防熄屏" }
        if type.contains("SystemSleep") || type.contains("IdleSleep") { return "防休眠" }
        return type
    }

    private func processName(for pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 4 + 1)
        let len = proc_name(pid, &buf, UInt32(buf.count))
        if len > 0 {
            return String(cString: buf)
        }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let pLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        if pLen > 0 {
            return URL(fileURLWithPath: String(cString: pathBuf)).lastPathComponent
        }
        return "PID \(pid)"
    }
}
