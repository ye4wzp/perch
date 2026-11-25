import Foundation
import Combine

/// Central sampling engine for Perch's integrated hardware & power monitor.
/// Runs native C/IOKit sampling on a low-priority serial queue and only samples
/// per-process CPU / sleep assertions while the dashboard popover is visible.
final class MetricsEngine: ObservableObject {
    @Published private(set) var snapshot = MetricsSnapshot()
    @Published private(set) var topProcesses: [ProcessEnergyItem] = []
    @Published private(set) var sleepBlockers: [SleepAssertionItem] = []

    @Published private(set) var powerHistory: [Double] = []
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var tempHistory: [Double] = []
    @Published private(set) var gpuHistory: [Double] = []
    @Published private(set) var memHistory: [Double] = []

    let settings: MonitorSettingsStore
    let sleepController: SleepController

    private let smcReader = SMCReader()
    private let batteryReader = BatteryReader()
    private let systemReader = SystemMetricsReader()
    private let processMonitor = ProcessMonitor()

    private let sampleQueue = DispatchQueue(label: "dev.local.perch.sensors", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var cancellables = Set<AnyCancellable>()
    private var isPopoverOpen = false
    private let maxHistory = 60

    var onSnapshotUpdated: ((MetricsSnapshot) -> Void)?

    init(settings: MonitorSettingsStore, sleepController: SleepController) {
        self.settings = settings
        self.sleepController = sleepController

        Publishers.CombineLatest(settings.$refreshInterval, settings.$monitorEnabled)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
                self?.syncTimerState()
            }
            .store(in: &cancellables)
    }

    func start() {
        syncTimerState()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func setPopoverOpen(_ open: Bool) {
        isPopoverOpen = open
        if open {
            sleepController.refreshLidSleepStatus()
            sampleQueue.async { [weak self] in
                guard let self else { return }
                _ = self.processMonitor.sampleTopProcesses(limit: 6)
                let blockers = self.processMonitor.readSleepBlockers()
                DispatchQueue.main.async {
                    self.sleepBlockers = blockers
                }
            }
            sampleOnce(full: true)
            if timer == nil {
                restartTimer()
            }
        } else if !settings.monitorEnabled && !sleepController.keepDisplayAwake {
            stop()
        }
    }

    private func syncTimerState() {
        if settings.monitorEnabled || isPopoverOpen || sleepController.keepDisplayAwake {
            sampleOnce(full: isPopoverOpen)
            restartTimer()
        } else {
            stop()
        }
    }

    private func restartTimer() {
        timer?.cancel()
        let interval = max(1.0, settings.refreshInterval)
        let t = DispatchSource.makeTimerSource(queue: sampleQueue)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(150))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.performSample(full: self.isPopoverOpen)
        }
        t.resume()
        timer = t
    }

    private func sampleOnce(full: Bool) {
        sampleQueue.async { [weak self] in
            self?.performSample(full: full)
        }
    }

    private func performSample(full: Bool) {
        let enabled = settings.monitorEnabled ? settings.enabledModules : []
        let needPower = full || enabled.contains(.power) || sleepController.keepDisplayAwake
        let needCPU = full || enabled.contains(.cpu)
        let needTemp = full || enabled.contains(.temperature)
        let needFan = full || enabled.contains(.fan)
        let needMem = full || enabled.contains(.memory)
        let needGPU = full || enabled.contains(.gpu)
        let needNet = full || enabled.contains(.network)
        let needDisk = full || enabled.contains(.disk)

        guard needPower || needCPU || needTemp || needFan || needMem || needGPU || needNet || needDisk else { return }

        var next = snapshot
        next.timestamp = Date()

        if needPower {
            next.power = batteryReader.read(smc: smcReader)
            sleepController.handleLowBatteryIfNeeded(
                batteryPercent: next.power.batteryPercent,
                isExternalConnected: next.power.isExternalConnected,
                settings: settings
            )
        }
        if needCPU { next.cpu = systemReader.readCPU() }
        if needTemp {
            next.temperature = smcReader.readTemperatures()
            if next.temperature.batteryC == nil, let bTemp = next.power.batteryTempC {
                next.temperature.batteryC = bTemp
            }
        }
        if needFan { next.fans = smcReader.readFans() }
        if needMem { next.memory = systemReader.readMemory() }
        if needGPU { next.gpu = systemReader.readGPU() }
        if needNet { next.network = systemReader.readNetwork() }
        if needDisk { next.disk = systemReader.readDisk() }

        var procs: [ProcessEnergyItem]? = nil
        var blockers: [SleepAssertionItem]? = nil
        if full {
            procs = processMonitor.sampleTopProcesses(limit: 6)
            blockers = processMonitor.readSleepBlockers()
        }

        let finalSnap = next
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.snapshot = finalSnap
            self.appendHistory(from: finalSnap)
            if let procs { self.topProcesses = procs }
            if let blockers { self.sleepBlockers = blockers }
            self.onSnapshotUpdated?(finalSnap)
        }
    }

    private func appendHistory(from snap: MetricsSnapshot) {
        push(&powerHistory, value: snap.power.effectiveDrawWatts)
        push(&cpuHistory, value: snap.cpu.totalUsage)
        if let temp = snap.temperature.primaryC {
            push(&tempHistory, value: temp)
        }
        push(&gpuHistory, value: snap.gpu.deviceUtilization)
        push(&memHistory, value: snap.memory.usedRatio * 100.0)
    }

    private func push(_ arr: inout [Double], value: Double) {
        arr.append(value)
        if arr.count > maxHistory {
            arr.removeFirst(arr.count - maxHistory)
        }
    }

    static func runDiagnosticProbe() {
        let smc = SMCReader()
        let bat = BatteryReader()
        let sys = SystemMetricsReader()
        let pm = ProcessMonitor()

        _ = sys.readCPU()
        _ = sys.readNetwork()
        _ = sys.readDisk()
        _ = pm.sampleTopProcesses(limit: 5)
        Thread.sleep(forTimeInterval: 1.0)

        let power = bat.read(smc: smc)
        let cpu = sys.readCPU()
        let temp = smc.readTemperatures()
        let fans = smc.readFans()
        let mem = sys.readMemory()
        let gpu = sys.readGPU()
        let net = sys.readNetwork()
        let disk = sys.readDisk()
        let procs = pm.sampleTopProcesses(limit: 5)
        let blockers = pm.readSleepBlockers()

        print("=== Perch Hardware Sensor Probe ===")
        print(String(format: "Power:    %d%% | Battery %.2fW (%.2fV, %.2fA) | SystemLoad: %@ | AdapterIn: %.2fW | Health: %.1f%% (%d cycles) | Time: %@",
                     power.batteryPercent, power.batteryWatts, power.voltageV, power.amperageA,
                     power.systemLoadWatts.map { String(format: "%.2fW", $0) } ?? "N/A",
                     power.adapterInputWatts, power.healthPercent, power.cycleCount,
                     ByteFormatter.duration(minutes: power.timeRemainingMinutes)))
        print(String(format: "CPU:      %.1f%% (User %.1f%%, Sys %.1f%%) | %d cores (%@) | Load: %.2f %.2f %.2f",
                     cpu.totalUsage, cpu.userUsage, cpu.systemUsage, cpu.coreCount, cpu.chipName,
                     cpu.loadAverage.0, cpu.loadAverage.1, cpu.loadAverage.2))
        print(String(format: "Temp:     CPU avg=%@ max=%@ | GPU=%@ | Battery=%@",
                     temp.cpuAvgC.map { String(format: "%.1f°C", $0) } ?? "N/A",
                     temp.cpuMaxC.map { String(format: "%.1f°C", $0) } ?? "N/A",
                     temp.gpuAvgC.map { String(format: "%.1f°C", $0) } ?? "N/A",
                     (temp.batteryC ?? power.batteryTempC).map { String(format: "%.1f°C", $0) } ?? "N/A"))
        print("Fans:     " + (fans.isEmpty ? "None" : fans.map { String(format: "%@ %.0f RPM (max %.0f)", $0.name, $0.currentRPM, $0.maxRPM) }.joined(separator: ", ")))
        print(String(format: "Memory:   %@ / %@ (%.0f%%) | Swap: %@",
                     ByteFormatter.gigabytes(mem.usedBytes), ByteFormatter.gigabytes(mem.totalBytes),
                     mem.usedRatio * 100, ByteFormatter.megabytesOrGB(mem.swapUsedBytes)))
        print(String(format: "GPU:      %@ | Device %.0f%% | Renderer %.0f%% | Tiler %.0f%%",
                     gpu.modelName, gpu.deviceUtilization, gpu.rendererUtilization, gpu.tilerUtilization))
        print("Network:  ↓ \(ByteFormatter.rate(net.downloadBytesPerSec)) | ↑ \(ByteFormatter.rate(net.uploadBytesPerSec)) (\(net.primaryInterface))")
        print("Disk:     Free \(ByteFormatter.gigabytes(disk.freeBytes)) / \(ByteFormatter.gigabytes(disk.totalBytes))")
        print("TopProc:  " + procs.map { String(format: "%@(%.1f%%)", $0.name, $0.cpuPercent) }.joined(separator: ", "))
        print("Blockers: " + (blockers.isEmpty ? "None" : blockers.map { "\($0.processName)(\($0.assertionType))" }.joined(separator: ", ")))
    }
}
