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
    @Environment(\.colorScheme) private var colorScheme
    @State private var mode = Config.connectionMode
    @State private var address = Config.deviceAddress ?? ""
    @State private var token = Config.bleToken
    @State private var invalid = false

    private var isDark: Bool { colorScheme == .dark }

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
        .onAppear {
            state.refreshVolumeKeyCapture()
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
        if state.volumeTapActive {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
                Text("已启用（辅助功能权限正常）")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.caption)
                    Text(state.accessibilityGranted ? "事件拦截未生效，请重试或重新勾选辅助功能权限。" : "需要授予「辅助功能」权限才能拦截系统音量键。")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button("打开系统设置") {
                        state.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                    Button("重新检测") {
                        state.refreshVolumeKeyCapture()
                    }
                    .controlSize(.small)
                }
                Text("若本地重新编译覆盖安装了应用，请在「系统设置 → 隐私与安全性 → 辅助功能（设备控制和数据访问）」中点「−」移除旧项后重新添加。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.orange.opacity(isDark ? 0.14 : 0.08),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.orange.opacity(isDark ? 0.34 : 0.25))
            }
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
