import AppKit
import Combine
import SwiftUI

enum SettingsTab: Int, Hashable {
    case icons = 0
    case monitor = 1
}

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model: SettingsModel
    private let monitorController: MonitorStatusController
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    init(controller: MenuBarController, monitorController: MonitorStatusController) {
        self.model = SettingsModel(controller: controller)
        self.monitorController = monitorController
        super.init()
    }

    func show(tab: SettingsTab = .icons) {
        model.selectedTab = tab
        if window == nil {
            let root = SettingsView(
                model: model,
                monitorSettings: monitorController.settings,
                sleepController: monitorController.sleepController
            )
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.title = "Perch 设置"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        model.startRefreshing()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.stopRefreshing()
    }
}

// MARK: - Model

@MainActor
final class SettingsModel: ObservableObject {
    struct ProfileRow: Identifiable {
        let id: String
        let name: String
        let isActive: Bool
        let count: Int
    }

    @Published var selectedTab: SettingsTab = .icons
    @Published var searchText: String = ""

    @Published private(set) var rows: [MenuBarController.ItemRow] = []
    @Published private(set) var profiles: [ProfileRow] = []
    @Published private(set) var activeProfileName = ""
    @Published private(set) var accessibility = false
    @Published private(set) var screenRecording = false
    @Published private(set) var canManage = false

    @Published var autoRehide = Settings.autoRehide
    @Published var rehideDelay = Settings.rehideDelay
    @Published var useBar = Settings.useBar
    @Published var showDividers = Settings.showDividers
    @Published var alwaysHiddenEnabled = Settings.alwaysHiddenEnabled
    @Published var launchAtLogin = LaunchAtLogin.isEnabled

    private weak var controller: MenuBarController?
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var isSyncing = false

    var filteredRows: [MenuBarController.ItemRow] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return rows }
        return rows.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.id.localizedCaseInsensitiveContains(q)
        }
    }

    init(controller: MenuBarController) {
        self.controller = controller

        bind($autoRehide) { Settings.autoRehide = $0 }
        bind($useBar) { Settings.useBar = $0 }
        bind($rehideDelay) { Settings.rehideDelay = $0 }
        bind($launchAtLogin) { LaunchAtLogin.setEnabled($0) }
        bind($showDividers) { [weak self] in
            Settings.showDividers = $0
            self?.controller?.applySettings()
        }
        bind($alwaysHiddenEnabled) { [weak self] in
            Settings.alwaysHiddenEnabled = $0
            self?.controller?.applySettings()
        }
    }

    private func bind<T>(_ publisher: Published<T>.Publisher, _ apply: @escaping (T) -> Void) {
        publisher
            .dropFirst()
            .sink { [weak self] value in
                guard let self, !isSyncing else { return }
                apply(value)
            }
            .store(in: &cancellables)
    }

    func startRefreshing() {
        stopRefreshing()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stopRefreshing() {
        timer?.invalidate()
        timer = nil
    }

    func deleteProfile(_ key: String) {
        ProfileStore.shared.remove(key: key)
        refresh()
    }

    func refresh() {
        if selectedTab == .icons {
            rows = controller?.itemRows() ?? []
        }
        let store = ProfileStore.shared
        activeProfileName = store.active?.name ?? ProfileStore.currentName
        profiles = store.profiles.map {
            ProfileRow(id: $0.key, name: $0.name, isActive: $0.key == store.activeKey,
                       count: $0.pinned?.count ?? 0)
        }
        accessibility = Permissions.isAccessibilityTrusted
        screenRecording = Permissions.isScreenRecordingTrusted
        canManage = controller?.canManage ?? false

        isSyncing = true
        defer { isSyncing = false }
        launchAtLogin = LaunchAtLogin.isEnabled
    }

    func pinBinding(_ row: MenuBarController.ItemRow) -> Binding<Bool> {
        Binding(
            get: { row.isPinned },
            set: { [weak self] value in
                self?.controller?.setPinned(value, identity: row.id)
                self?.refresh()
            }
        )
    }

    func setAllPinned(_ pinned: Bool) {
        let targets = filteredRows.filter(\.isMovable).map(\.id)
        controller?.setAllPinned(pinned, identities: targets)
        refresh()
    }

    func grantAccessibility() {
        if !Permissions.requestAccessibility() {
            Permissions.openSettings("Privacy_Accessibility")
        }
    }

    func grantScreenRecording() {
        if !Permissions.requestScreenRecording() {
            Permissions.openSettings("Privacy_ScreenCapture")
        }
    }
}

// MARK: - View

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var monitorSettings: MonitorSettingsStore
    @ObservedObject var sleepController: SleepController

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.selectedTab) {
                Label("图标收纳", systemImage: "menubar.rectangle").tag(SettingsTab.icons)
                Label("系统监控", systemImage: "bolt.fill").tag(SettingsTab.monitor)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            if model.selectedTab == .icons {
                iconsSettingsBody
            } else {
                monitorSettingsBody
            }
        }
        .frame(width: 460)
        .onAppear { model.refresh() }
    }

    // MARK: - Tab 1: Icon Management

    private var iconsSettingsBody: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                permissions
                pinnedList
                options
            }
            .padding(18)
        }
        .frame(height: 580)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("权限").font(.headline)
            permissionRow(
                granted: model.accessibility,
                title: "辅助功能",
                detail: model.accessibility ? "已授予" : "未授予，无法自动归位图标",
                action: model.grantAccessibility
            )
            permissionRow(
                granted: model.screenRecording,
                title: "屏幕录制",
                detail: model.screenRecording ? "已授予" : "未授予，无法区分同一 App 的多个图标",
                action: model.grantScreenRecording
            )
            if !model.canManage {
                HStack(spacing: 6) {
                    Text("在系统设置里勾选后，需要重新启动 Perch 才会生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("重新启动", action: Permissions.restartApp)
                        .controlSize(.small)
                }
            }
        }
    }

    private func permissionRow(granted: Bool, title: String, detail: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("去授权", action: action)
            }
        }
    }

    private var pinnedList: some View {
        let pinnedCount = model.rows.filter(\.isPinned).count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("常驻图标").font(.headline)
                Text("已常驻 \(pinnedCount)/\(model.rows.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("全选") { model.setAllPinned(true) }.buttonStyle(.link)
                Button("全不选") { model.setAllPinned(false) }.buttonStyle(.link)
            }
            .disabled(!model.canManage)

            profileBar

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("搜索菜单栏图标…", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !model.searchText.isEmpty {
                    Button {
                        model.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))

            if !model.canManage {
                Text("两项权限都授予后才能管理常驻图标。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            List(model.filteredRows) { row in
                Toggle(isOn: model.pinBinding(row)) {
                    HStack(spacing: 8) {
                        if let icon = row.icon {
                            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                        }
                        Text(row.name)
                        if !row.isMovable {
                            Text("系统锁定").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(!row.isMovable || !model.canManage)
            }
            .frame(height: 220)
            .border(Color.secondary.opacity(0.2))
        }
    }

    private var profileBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "display")
                .foregroundStyle(.secondary)
            Text("当前布局：\(model.activeProfileName)")
                .font(.caption)
            Spacer()
            if model.profiles.count > 1 {
                Menu("已保存 \(model.profiles.count) 套") {
                    ForEach(model.profiles) { profile in
                        if profile.isActive {
                            Text("✓ \(profile.name)（\(profile.count) 个常驻）")
                        } else {
                            Button("删除「\(profile.name)」") { model.deleteProfile(profile.id) }
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(.caption)
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("收纳选项").font(.headline)
            HStack {
                Toggle("自动重新隐藏", isOn: $model.autoRehide)
                Picker("", selection: $model.rehideDelay) {
                    Text("5 秒").tag(5.0)
                    Text("10 秒").tag(10.0)
                    Text("30 秒").tag(30.0)
                    Text("1 分钟").tag(60.0)
                }
                .labelsHidden()
                .frame(width: 90)
                .disabled(!model.autoRehide)
            }
            Toggle("展开时用独立面板显示隐藏图标（刘海屏推荐）", isOn: $model.useBar)
            Toggle("显示分隔符图标", isOn: $model.showDividers)
            Toggle("启用「始终隐藏」区（⌥ + 点击展开）", isOn: $model.alwaysHiddenEnabled)
            Toggle("开机时启动 Perch", isOn: $model.launchAtLogin)
            Text("按住 ⌘ 拖动菜单栏图标可手动调整顺序。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Tab 2: System Monitor & Power

    private var monitorSettingsBody: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                monitorSection(title: "状态栏监控模块", subtitle: "监控项归属 Perch 自身，默认常驻在右侧，不会被误收纳；按住 ⌘ 可自由拖动") {
                    Toggle("启用状态栏系统监控", isOn: $monitorSettings.monitorEnabled)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.bottom, 4)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(ModuleKind.allCases) { module in
                            let isOn = monitorSettings.enabledModules.contains(module)
                            Button {
                                monitorSettings.toggleModule(module)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: module.sfSymbol)
                                        .font(.system(size: 11))
                                        .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                                        .frame(width: 14)
                                    Text(module.title)
                                        .font(.system(size: 11.5, weight: isOn ? .semibold : .regular))
                                    Spacer()
                                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 12))
                                        .foregroundStyle(isOn ? Color.accentColor : Color.secondary.opacity(0.5))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(isOn ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(!monitorSettings.monitorEnabled)
                            .opacity(monitorSettings.monitorEnabled ? 1 : 0.45)
                        }
                    }
                }

                monitorSection(title: "功率与状态栏样式") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("功率口径")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: $monitorSettings.powerDisplayMode) {
                                ForEach(PowerDisplayMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 225)
                        }

                        HStack {
                            Text("状态栏样式")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: $monitorSettings.statusBarStyle) {
                                ForEach(StatusBarStyle.allCases) { st in
                                    Text(st.title).tag(st)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 170)
                        }

                        Toggle("放电功率显示负号（如 -9.6W）", isOn: $monitorSettings.showPowerSign)
                            .font(.system(size: 12))

                        HStack {
                            Text("高功耗预警阈值（变橙色）")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: $monitorSettings.highPowerWarningWatts) {
                                Text("12 W").tag(12.0)
                                Text("15 W").tag(15.0)
                                Text("18 W").tag(18.0)
                                Text("22 W").tag(22.0)
                                Text("28 W").tag(28.0)
                            }
                            .labelsHidden()
                            .frame(width: 90)
                        }
                    }
                }

                monitorSection(title: "采样频率与单位") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("刷新频率")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: $monitorSettings.refreshInterval) {
                                Text("1 秒").tag(1.0)
                                Text("2 秒（推荐）").tag(2.0)
                                Text("3 秒").tag(3.0)
                                Text("5 秒").tag(5.0)
                            }
                            .labelsHidden()
                            .frame(width: 130)
                        }

                        HStack {
                            Text("温度单位")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: $monitorSettings.temperatureUnit) {
                                ForEach(TemperatureUnit.allCases) { u in
                                    Text(u.symbol).tag(u)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 100)
                        }
                    }
                }

                monitorSection(title: "休眠安全保护") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("电量低于 \(monitorSettings.lowBatteryThresholdPercent)% 时自动关闭保持亮屏", isOn: $monitorSettings.lowBatteryAutoReleaseKeepAwake)
                            .font(.system(size: 12))

                        Toggle("退出 Perch 时自动恢复合盖休眠", isOn: $monitorSettings.restoreLidSleepOnQuit)
                            .font(.system(size: 12))
                    }
                }
            }
            .padding(18)
        }
        .frame(height: 580)
    }

    private func monitorSection<Content: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
                )
        )
    }
}
