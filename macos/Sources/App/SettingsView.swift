import SwiftUI
import AppKit
import ServiceManagement

@MainActor
final class SettingsPanelController: NSObject, NSWindowDelegate {
    static let shared = SettingsPanelController()
    private var panel: NSPanel?

    func show(state: AppState) {
        let view = SettingsView(state: state)
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = .preferredContentSize
        if let panel {
            panel.contentViewController = hosting
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let newPanel = NSPanel(contentViewController: hosting)
        newPanel.title = "显示器设置"
        newPanel.styleMask = [.titled, .closable]
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.isReleasedWhenClosed = false
        newPanel.delegate = self
        newPanel.center()
        newPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel = newPanel
    }

    func windowWillClose(_ notification: Notification) {
        // 关窗后压回无 Dock 模式（弹窗期间系统可能把应用提升为常规应用）
        NSApplication.shared.setActivationPolicy(.accessory)
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    @State private var mode = Config.connectionMode
    @State private var address = Config.deviceAddress ?? ""
    @State private var token = Config.bleToken
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Picker("连接方式", selection: $mode) {
                    Text("蓝牙").tag(ConnectionMode.bluetooth)
                    Text("ADB").tag(ConnectionMode.adb)
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _ in invalid = false }

                if mode == .adb {
                    Text("显示器 ADB 地址").font(.headline)
                    Text("在显示器上开启「网络 ADB 调试」后获得的 IP 地址，端口可省略（默认 5555）。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    TextField("例如 192.168.1.100:5555", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("显示器 ADB 地址")
                        .onChange(of: address) { _ in invalid = false }
                } else {
                    Text("蓝牙 Token").font(.headline)
                    SecureField("显示器端应用显示的 Token", text: $token)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("蓝牙 Token")
                        .onChange(of: token) { _ in invalid = false }
                    HStack {
                        Text(state.connectionMode == .bluetooth ? state.bluetoothDetail : "蓝牙未启用")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("重连") { save(close: false) }
                            .controlSize(.small)
                    }
                }
                if invalid {
                    Text(mode == .adb ? "地址无效，请检查后重试" : "Token 需为 1–113 字节且不含控制字符")
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("音量快捷键").font(.headline)
                Toggle("接管键盘音量键（静音 / 音量±）", isOn: $state.captureVolumeKeys)
                    .toggleStyle(.switch)
                Text("显示器在线时直接控制显示器音量，离线自动回退系统音量；按住 ⌥ Option 可临时调节系统音量。慢按 ±1、快按或长按自动加速至 ±2 / ±5。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if state.captureVolumeKeys {
                    permissionStatusView
                        .padding(.top, 2)
                }
            }

            Divider()
            LoginItemToggle()

            HStack {
                Spacer()
                Button("取消") {
                    NSApp.keyWindow?.close()
                }
                .keyboardShortcut(.cancelAction)
                Button(mode == .adb ? "保存地址" : "保存") { save(close: true) }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 390)
        .task(id: state.volumeKeyStatus) {
            while state.volumeKeyStatus == .needsAccess {
                do { try await Task.sleep(nanoseconds: 1_500_000_000) }
                catch { return }
                if CGPreflightListenEventAccess() { state.refreshVolumeKeyCapture() }
            }
        }
    }

    private func save(close: Bool) {
        let valid = mode == .adb
            ? Config.normalize(address) != nil
            : (try? BleProtocol.Command.auth(token).encode()) != nil
        invalid = !valid
        guard valid else { return }
        state.saveConnection(mode: mode, address: address, token: token)
        if close { NSApp.keyWindow?.close() }
    }

    @ViewBuilder
    private var permissionStatusView: some View {
        switch state.volumeKeyStatus {
        case .off:
            EmptyView()
        case .active:
            Label("音量键接管已启用", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .needsAccess, .unavailable:
            VStack(alignment: .leading, spacing: 8) {
                if state.volumeKeyStatus == .unavailable {
                    Text("已有权限，但音量键接管未启动。请重新检测或退出后重开 MonitorSwitch。")
                } else if #available(macOS 27.3, *) {
                    Text("在「隐私与安全性 → 系统与 App 保护覆盖」中点「＋」，选择 MonitorSwitch。请留意「控制整个 Mac」的授权范围。")
                } else {
                    Text("请在「隐私与安全性 → 辅助功能」中允许 MonitorSwitch 控制这台 Mac。")
                }
                HStack {
                    if state.volumeKeyStatus == .needsAccess {
                        Button("打开系统设置") { state.openVolumeKeySettings() }
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                    }
                    Button("重新检测") { state.refreshVolumeKeyCapture() }
                }
                .controlSize(.small)
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LoginItemToggle: View {
    @State private var status = SMAppService.mainApp.status
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("开机自启", isOn: Binding(
                get: { status == .enabled },
                set: setEnabled
            ))
            .toggleStyle(.switch)
            .help("登录 Mac 后自动在菜单栏运行，切换立即生效。")

            if status == .requiresApproval {
                Button("在系统设置中允许登录时打开") {
                    SMAppService.openSystemSettingsLoginItems()
                }
                .controlSize(.small)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
            errorMessage = nil
        }
    }

    private func setEnabled(_ enabled: Bool) {
        let app = SMAppService.mainApp
        errorMessage = nil
        if enabled && app.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        } else if enabled != (app.status == .enabled) {
            do {
                if enabled {
                    try app.register()
                } else {
                    try app.unregister()
                }
            } catch {
                errorMessage = "无法更改开机自启。\(error.localizedDescription)"
            }
        }
        status = app.status
    }
}
