import AppKit
import Combine
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model: SettingsModel
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    init(controller: MenuBarController) {
        self.model = SettingsModel(controller: controller)
        super.init()
    }

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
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
    /// Suppresses write-back while `refresh` pulls real state into the bindings.
    private var isSyncing = false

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
        // Reopening an already-open window would otherwise orphan the previous
        // timer, which keeps enumerating (and reading titles) forever.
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
        rows = controller?.itemRows() ?? []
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
        // Registration can fail, so the toggle reflects the service, not the click.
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
        for row in rows where row.isMovable {
            controller?.setPinned(pinned, identity: row.id)
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            permissions
            pinnedList
            options
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { model.refresh() }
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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("常驻图标").font(.headline)
                Text("勾选的图标始终显示").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("全选") { model.setAllPinned(true) }.buttonStyle(.link)
                Button("全不选") { model.setAllPinned(false) }.buttonStyle(.link)
            }
            .disabled(!model.canManage)
            profileBar
            if !model.canManage {
                Text("两项权限都授予后才能管理常驻图标。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            List(model.rows) { row in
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
            .frame(height: 260)
            .border(Color.secondary.opacity(0.2))
        }
    }

    /// Each display setup keeps its own list and swaps in automatically, so the
    /// user needs to see which one they are editing.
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
            Text("选项").font(.headline)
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
            Toggle("开机时启动", isOn: $model.launchAtLogin)
            Text("按住 ⌘ 拖动菜单栏图标可手动调整顺序。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
