import SwiftUI
import AppKit

struct MonitorPopoverView: View {
    @ObservedObject var engine: MetricsEngine
    @ObservedObject var settings: MonitorSettingsStore
    @ObservedObject var sleepController: SleepController
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.35)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    heroPowerCard
                    sleepControlCard
                    metricsGrid
                    processesAndBlockersCard
                }
                .padding(12)
            }
        }
        .frame(width: 392, height: 590)
        .background(.ultraThinMaterial)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(powerAccentColor)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Perch · 系统监控")
                        .font(.system(size: 13, weight: .bold))
                    Text(engine.snapshot.cpu.chipName.isEmpty ? "macOS Monitor" : engine.snapshot.cpu.chipName)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Button(action: onOpenSettings) {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                    Text("设置")
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("打开 Perch 设置")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Hero Power Card

    private var powerAccentColor: Color {
        let p = engine.snapshot.power
        if p.isCharging && p.batteryWatts > 0.5 { return .green }
        if !p.isExternalConnected {
            let draw = p.effectiveDrawWatts
            if draw >= settings.highPowerWarningWatts + 10 { return .red }
            if draw >= settings.highPowerWarningWatts { return .orange }
        }
        return .cyan
    }

    private var powerStatusBadge: (text: String, color: Color) {
        let p = engine.snapshot.power
        if p.isCharging && p.batteryWatts > 0.5 { return ("充电中", .green) }
        if p.isExternalConnected { return ("电源供电", .blue) }
        let draw = p.effectiveDrawWatts
        if draw >= settings.highPowerWarningWatts + 10 { return ("高耗电", .red) }
        if draw >= settings.highPowerWarningWatts { return ("功耗偏高", .orange) }
        return ("正常放电", .teal)
    }

    private var heroPowerCard: some View {
        let p = engine.snapshot.power
        let primary = p.primaryWatts(mode: settings.powerDisplayMode)
        let badge = powerStatusBadge

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("实时功率")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(badge.text)
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badge.color.opacity(0.16), in: Capsule())
                            .foregroundStyle(badge.color)
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(formatHeroWatts(primary.watts))
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(powerAccentColor)
                        Text("W")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: batterySymbol(percent: p.batteryPercent, charging: p.isCharging))
                            .foregroundStyle(p.batteryPercent <= 20 && !p.isExternalConnected ? Color.red : Color.primary)
                        Text("\(p.batteryPercent)%")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    Text(p.isExternalConnected
                         ? (p.isFullyCharged ? "已充满" : (p.isCharging ? "充满约 \(ByteFormatter.duration(minutes: p.timeRemainingMinutes))" : "已接电源"))
                         : "预计剩余 \(ByteFormatter.duration(minutes: p.timeRemainingMinutes))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            SparklineCardChart(
                values: engine.powerHistory,
                color: powerAccentColor,
                minScale: max(20.0, settings.highPowerWarningWatts * 1.25),
                unit: "W"
            )
            .frame(height: 46)

            HStack(spacing: 6) {
                powerRailPill(
                    title: "整机负载",
                    value: p.systemLoadWatts.map { String(format: "%.1f W", $0) } ?? "--",
                    sub: "SMC / Telemetry"
                )
                powerRailPill(
                    title: "电池端口",
                    value: String(format: "%+.1f W", p.batteryWatts),
                    sub: String(format: "%.2fV · %+.2fA", p.voltageV, p.amperageA)
                )
                powerRailPill(
                    title: "电源输入",
                    value: String(format: "%.1f W", p.adapterInputWatts),
                    sub: p.adapterRatedWatts > 0 ? "额定 \(p.adapterRatedWatts)W" : (p.isExternalConnected ? "已接入" : "未接电源")
                )
            }

            HStack(spacing: 10) {
                Label(String(format: "健康 %.1f%%", p.healthPercent), systemImage: "heart.fill")
                    .foregroundStyle(p.healthPercent >= 80 ? Color.secondary : Color.orange)
                Text("·").foregroundStyle(.quaternary)
                Text("\(p.cycleCount) 次循环")
                Text("·").foregroundStyle(.quaternary)
                if let bt = p.batteryTempC {
                    Text("电池 \(settings.temperatureUnit.formatPrecise(bt))")
                }
                Spacer()
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(12)
        .background(cardBackground)
    }

    private func powerRailPill(title: String, value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
            Text(sub)
                .font(.system(size: 8.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func formatHeroWatts(_ watts: Double) -> String {
        if settings.showPowerSign {
            if watts > 0.15 { return String(format: "+%.1f", watts) }
            if watts < -0.15 { return String(format: "-%.1f", abs(watts)) }
        } else if watts > 0.15 {
            return String(format: "+%.1f", watts)
        }
        return String(format: "%.1f", abs(watts))
    }

    private func batterySymbol(percent: Int, charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case 85...100: return "battery.100percent"
        case 60..<85: return "battery.75percent"
        case 35..<60: return "battery.50percent"
        case 15..<35: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    // MARK: - Sleep Controls

    private var sleepControlCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: sleepController.keepDisplayAwake ? "sun.max.fill" : "sun.max")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(sleepController.keepDisplayAwake ? Color.orange : Color.secondary)
                        Spacer()
                        Menu {
                            ForEach(KeepAwakeDuration.allCases) { dur in
                                Button {
                                    sleepController.setKeepDisplayAwake(true, duration: dur)
                                } label: {
                                    if sleepController.keepDisplayAwake && sleepController.selectedDuration == dur {
                                        Label(dur.label, systemImage: "checkmark")
                                    } else {
                                        Text(dur.label)
                                    }
                                }
                            }
                            if sleepController.keepDisplayAwake {
                                Divider()
                                Button("关闭保持亮屏") {
                                    sleepController.setKeepDisplayAwake(false)
                                }
                            }
                        } label: {
                            Image(systemName: "clock")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 22)
                    }

                    Button {
                        sleepController.toggleKeepDisplayAwake()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("保持亮屏")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(sleepController.keepDisplayAwake
                                 ? (sleepController.keepAwakeRemainingText ?? "已开启 · 一直保持")
                                 : "已关闭 · 免密码")
                                .font(.system(size: 9.5))
                                .foregroundStyle(sleepController.keepDisplayAwake ? Color.orange : Color.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(sleepController.keepDisplayAwake ? Color.orange.opacity(0.14) : Color.primary.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(sleepController.keepDisplayAwake ? Color.orange.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
                )

                Button {
                    sleepController.toggleLidClosedNoSleep()
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: sleepController.lidClosedNoSleep ? "laptopcomputer.and.arrow.down" : "laptopcomputer")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(sleepController.lidClosedNoSleep ? Color.purple : Color.secondary)
                            Spacer()
                            if sleepController.isUpdatingLidSleep {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Text(sleepController.lidClosedNoSleep ? "ON" : "OFF")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(sleepController.lidClosedNoSleep ? Color.purple : Color.secondary)
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("合盖不休眠")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(sleepController.lidClosedNoSleep ? "系统休眠已禁用" : "点击授权切换")
                                .font(.system(size: 9.5))
                                .foregroundStyle(sleepController.lidClosedNoSleep ? Color.purple : Color.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(sleepController.lidClosedNoSleep ? Color.purple.opacity(0.14) : Color.primary.opacity(0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(sleepController.lidClosedNoSleep ? Color.purple.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(sleepController.isUpdatingLidSleep)
            }

            if let msg = sleepController.lastErrorMessage {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                    Text(msg)
                        .font(.system(size: 10))
                        .lineLimit(2)
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - 2x3 System Metrics Grid

    private var metricsGrid: some View {
        let s = engine.snapshot
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            miniMetricCard(
                icon: "cpu",
                title: "CPU",
                value: String(format: "%.0f%%", s.cpu.totalUsage),
                accent: s.cpu.totalUsage >= 75 ? .orange : .blue
            ) {
                VStack(alignment: .leading, spacing: 3) {
                    ProgressBarTiny(value: s.cpu.totalUsage / 100.0, color: s.cpu.totalUsage >= 75 ? .orange : .blue)
                    HStack {
                        Text(String(format: "用户 %.0f%%", s.cpu.userUsage))
                        Spacer()
                        Text(String(format: "系统 %.0f%%", s.cpu.systemUsage))
                    }
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    Text(String(format: "负载 %.1f / %.1f / %.1f", s.cpu.loadAverage.0, s.cpu.loadAverage.1, s.cpu.loadAverage.2))
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }

            let cpuC = s.temperature.primaryC
            miniMetricCard(
                icon: "thermometer.medium",
                title: "温度",
                value: cpuC.map { settings.temperatureUnit.formatPrecise($0) } ?? "--",
                accent: (cpuC ?? 0) >= 75 ? .orange : .mint
            ) {
                VStack(alignment: .leading, spacing: 2.5) {
                    sensorRow("CPU 峰值", s.temperature.cpuMaxC.map { settings.temperatureUnit.formatPrecise($0) } ?? "--")
                    sensorRow("GPU 芯片", s.temperature.gpuAvgC.map { settings.temperatureUnit.formatPrecise($0) } ?? "--")
                    sensorRow("电池", (s.temperature.batteryC ?? s.power.batteryTempC).map { settings.temperatureUnit.formatPrecise($0) } ?? "--")
                }
            }

            let maxFan = s.fans.map(\.currentRPM).max() ?? 0
            miniMetricCard(
                icon: "fan",
                title: "风扇",
                value: maxFan < 10 ? "静音" : String(format: "%.0f", maxFan),
                accent: maxFan >= 3000 ? .orange : .teal
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    if s.fans.isEmpty {
                        Text("无风扇传感器")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(s.fans) { fan in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(fan.name)
                                    Spacer()
                                    Text(String(format: "%.0f RPM", fan.currentRPM))
                                }
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                ProgressBarTiny(value: fan.ratio, color: .teal)
                            }
                        }
                    }
                }
            }

            miniMetricCard(
                icon: "memorychip",
                title: "内存",
                value: String(format: "%.0f%%", s.memory.usedRatio * 100),
                accent: s.memory.usedRatio >= 0.85 ? .orange : .indigo
            ) {
                VStack(alignment: .leading, spacing: 3) {
                    ProgressBarTiny(value: s.memory.usedRatio, color: s.memory.usedRatio >= 0.85 ? .orange : .indigo)
                    Text("\(ByteFormatter.gigabytes(s.memory.usedBytes)) / \(ByteFormatter.gigabytes(s.memory.totalBytes))")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Text("压缩 \(ByteFormatter.megabytesOrGB(s.memory.compressedBytes)) · Swap \(ByteFormatter.megabytesOrGB(s.memory.swapUsedBytes))")
                        .font(.system(size: 8.8))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .monospacedDigit()
                }
            }

            miniMetricCard(
                icon: "square.grid.3x3.fill",
                title: "GPU",
                value: String(format: "%.0f%%", s.gpu.deviceUtilization),
                accent: .pink
            ) {
                VStack(alignment: .leading, spacing: 3) {
                    ProgressBarTiny(value: s.gpu.deviceUtilization / 100.0, color: .pink)
                    HStack {
                        Text(String(format: "渲染 %.0f%%", s.gpu.rendererUtilization))
                        Spacer()
                        Text(String(format: "分块 %.0f%%", s.gpu.tilerUtilization))
                    }
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    Text("显存 \(ByteFormatter.megabytesOrGB(s.gpu.inUseMemoryBytes))")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }

            miniMetricCard(
                icon: "arrow.up.arrow.down",
                title: "网络 & 磁盘",
                value: ByteFormatter.compactRate(s.network.downloadBytesPerSec),
                accent: .green
            ) {
                VStack(alignment: .leading, spacing: 2.5) {
                    sensorRow("↑ 上传", ByteFormatter.rate(s.network.uploadBytesPerSec))
                    sensorRow("↓ 下载", ByteFormatter.rate(s.network.downloadBytesPerSec))
                    sensorRow("磁盘可用", ByteFormatter.gigabytes(s.disk.freeBytes))
                }
            }
        }
    }

    private func miniMetricCard<Content: View>(
        icon: String,
        title: String,
        value: String,
        accent: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(value)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private func sensorRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
        }
        .font(.system(size: 9.5))
    }

    // MARK: - Top Processes & Sleep Blockers

    private var processesAndBlockersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("高耗电进程（实时 CPU）", systemImage: "flame.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("活动监视器") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                }
                .font(.system(size: 10))
                .buttonStyle(.link)
            }

            if engine.topProcesses.isEmpty {
                Text("正在采样进程耗时…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 4) {
                    ForEach(engine.topProcesses.prefix(5)) { proc in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(proc.cpuPercent >= 50 ? Color.red : (proc.cpuPercent >= 20 ? Color.orange : Color.cyan))
                                .frame(width: 5, height: 5)
                            Text(proc.name)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                            Text("#\(proc.id)")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                            Spacer()
                            Text(ByteFormatter.megabytesOrGB(proc.memoryBytes))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                            Text(String(format: "%.1f%%", proc.cpuPercent))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(proc.cpuPercent >= 50 ? Color.red : (proc.cpuPercent >= 20 ? Color.orange : Color.primary))
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
            }

            if !engine.sleepBlockers.isEmpty {
                Divider().opacity(0.3)
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.yellow)
                        .padding(.top, 1)
                    Text("阻止休眠：\(engine.sleepBlockers.prefix(3).map { "\($0.processName)(\($0.assertionType))" }.joined(separator: "、"))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 11)
            .fill(Color.primary.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
            )
    }
}

private struct ProgressBarTiny: View {
    let value: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.09))
                Capsule()
                    .fill(color)
                    .frame(width: max(2, geo.size.width * CGFloat(min(max(value, 0), 1))))
            }
        }
        .frame(height: 4)
    }
}

private struct SparklineCardChart: View {
    let values: [Double]
    let color: Color
    let minScale: Double
    let unit: String

    var body: some View {
        let maxVal = max(minScale, (values.max() ?? 0) * 1.15, 1.0)
        let avgVal = values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
        let peakVal = values.max() ?? 0

        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                guard values.count >= 2 else { return }
                let stepX = size.width / CGFloat(max(1, values.count - 1))
                var line = Path()
                var area = Path()

                for (i, val) in values.enumerated() {
                    let x = CGFloat(i) * stepX
                    let norm = CGFloat(min(max(val / maxVal, 0), 1))
                    let y = size.height - 3 - norm * (size.height - 10)
                    let pt = CGPoint(x: x, y: y)
                    if i == 0 {
                        line.move(to: pt)
                        area.move(to: CGPoint(x: x, y: size.height))
                        area.addLine(to: pt)
                    } else {
                        line.addLine(to: pt)
                        area.addLine(to: pt)
                    }
                }
                area.addLine(to: CGPoint(x: size.width, y: size.height))
                area.closeSubpath()

                ctx.fill(
                    area,
                    with: .linearGradient(
                        Gradient(colors: [color.opacity(0.28), color.opacity(0.02)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))

            HStack {
                Text(String(format: "均值 %.1f%@ · 峰值 %.1f%@", avgVal, unit, peakVal, unit))
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                Spacer()
            }
        }
    }
}
