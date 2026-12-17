import SwiftUI
import AppKit

// MARK: - 面板（.window 样式：点按钮不收起，可连点音量）

struct PanelContent: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var sliderValue: Double = 0
    @State private var dragging = false
    @State private var backlightSlider: Double = 1
    @State private var backlightDragging = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerView
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("信号源")
                    .font(.subheadline.weight(.semibold))
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(SourceItem.all) { item in
                        let selected = state.online && state.currentSource == item.id
                        Button {
                            state.switchSource(item.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.id == 30 ? "cable.connector" : "display")
                                    .frame(width: 20)
                                Text(item.name)
                                Spacer(minLength: 0)
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.bold))
                                    .opacity(selected ? 1 : 0)
                            }
                            .font(.callout.weight(selected ? .semibold : .medium))
                            .padding(.horizontal, 12)
                            .frame(height: 42)
                        }
                        .buttonStyle(SourceButtonStyle(selected: selected))
                        .accessibilityValue(selected ? "当前信号源" : "")
                        .help("切换至 \(item.name)")
                    }
                }
            }
            Divider()
            VStack(spacing: 4) {
                controlHeading(
                    "背光",
                    value: state.online ? "\(Int(backlightSlider.rounded()))%" : "—",
                    online: state.online
                )
                HStack(spacing: 8) {
                    Image(systemName: backlightIcon)
                        .foregroundStyle(Color.primary.opacity(state.online ? (isDark ? 0.88 : 0.72) : (isDark ? 0.42 : 0.35)))
                        .frame(width: 24, height: 24)
                    Slider(value: $backlightSlider, in: 1...100) { editing in
                        backlightDragging = editing
                        if editing {
                            state.beginBacklightDrag()
                        } else {
                            state.setBacklight(Int(backlightSlider.rounded()))
                        }
                    }
                    .disabled(!state.online)
                    .accessibilityLabel("背光")
                    .accessibilityValue("\(Int(backlightSlider.rounded()))%")
                    .help("背光（1–100）")
                    .onAppear {
                        if !backlightDragging { backlightSlider = max(1, state.backlight) }
                    }
                    .onChange(of: state.backlight) { polled in
                        if !backlightDragging { backlightSlider = max(1, polled) }
                    }
                }
            }
            VStack(spacing: 4) {
                controlHeading(
                    "音量",
                    value: state.online ? (state.isMuted ? "静音" : "\(Int(sliderValue.rounded()))") : "—",
                    online: state.online
                )
                HStack(spacing: 8) {
                    Button {
                        state.toggleMute()
                    } label: {
                        Image(systemName: volumeIcon)
                            .opacity(state.isMuted ? 0.72 : 1)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(GhostButtonStyle(cornerRadius: 6))
                    .disabled(!state.online)
                    .accessibilityLabel("切换静音")
                    .help("切换静音")
                    Slider(value: $sliderValue, in: 0...max(state.volumeMax, 1)) { editing in
                        dragging = editing
                        if editing {
                            state.beginVolumeDrag()
                        } else {
                            // 松手才发送，拖动过程不触发任何调整
                            state.setVolume(Int(sliderValue.rounded()))
                        }
                    }
                    .disabled(!state.online)
                    .accessibilityLabel("音量")
                    .accessibilityValue("\(Int(sliderValue.rounded()))，最大 \(Int(state.volumeMax))")
                    .onAppear {
                        // 面板每次打开都会新建视图：主动取一次当前值，
                        // 否则 onChange 在"值没变"时永远不触发，滑块停在初始 0
                        if !dragging { sliderValue = state.volume }
                    }
                    .onChange(of: state.volume) { polled in
                        if !dragging { sliderValue = polled } // 非拖动期间同步设备值
                    }
                }
            }
            Divider()
            HStack {
                Button { state.openSettings() } label: {
                    Label("设置…", systemImage: "gearshape")
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                }
                Spacer()
                if state.connectionMode == .bluetooth {
                    Button { state.wakeDisplay() } label: {
                        Label(state.isWakingDisplay ? "开机中…" : "开机", systemImage: "power")
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                    }
                    .disabled(!state.online || !state.bluetoothWakeSupported || state.isWakingDisplay)
                    .help(state.online && !state.bluetoothWakeSupported
                          ? "需要支持蓝牙开机的显示器端应用"
                          : "通过蓝牙唤醒待机中的显示器")
                }
                Button { state.refresh() } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 26, height: 26)
                }
                .accessibilityLabel("刷新连接状态")
                .help("刷新连接状态")
                Button { NSApplication.shared.terminate(nil) } label: {
                    Text("退出")
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                }
                .padding(.leading, 2)
            }
            .buttonStyle(GhostButtonStyle(cornerRadius: 6))
            .font(.system(size: 12))
        }
        .padding(16)
        .frame(width: 340)
    }

    private var headerView: some View {
        HStack(spacing: 10) {
            ZStack {
                if state.online {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.gradient)
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.white.opacity(isDark ? 0.24 : 0.18), lineWidth: 1)
                        }
                        .shadow(color: Color.black.opacity(isDark ? 0.22 : 0.10), radius: 2.5, y: 1)
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(isDark ? 0.14 : 0.08))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.primary.opacity(isDark ? 0.16 : 0.10), lineWidth: 1)
                        }
                }
                Image(systemName: "display")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(state.online ? Color.white : Color.primary.opacity(isDark ? 0.68 : 0.55))
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 3) {
                Text("Redmi G Pro 27U")
                    .font(.headline)
                Text(statusDetail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(isDark ? 0.72 : 0.60))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(statusDetail)
            }
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                Circle()
                    .fill(state.online ? Color.green : Color.primary.opacity(isDark ? 0.42 : 0.35))
                    .frame(width: 6, height: 6)
                Text(state.online ? "已连接" : "未连接")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(
                        Color.primary.opacity(
                            state.online
                                ? (isDark ? 0.90 : 0.78)
                                : (isDark ? 0.65 : 0.55)
                        )
                    )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background {
                Capsule()
                    .fill(Color.primary.opacity(isDark ? 0.11 : 0.06))
            }
            .overlay {
                Capsule()
                    .strokeBorder(Color.primary.opacity(isDark ? 0.15 : 0.09), lineWidth: 0.5)
            }
            .fixedSize()
        }
    }

    private var statusDetail: String {
        if state.connectionMode == .bluetooth {
            return state.bluetoothDetail
        } else if state.adbMissing {
            return "未找到 adb，请安装 platform-tools"
        } else if !state.configured {
            return "请在设置中填写显示器地址"
        }
        return Config.deviceAddress ?? ""
    }

    private func controlHeading(_ title: String, value: String, online: Bool) -> some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            Text(value)
                .font(.callout.monospacedDigit())
                .foregroundStyle(
                    Color.primary.opacity(
                        online
                            ? (isDark ? 0.86 : 0.72)
                            : (isDark ? 0.45 : 0.40)
                    )
                )
        }
    }

    private var backlightIcon: String {
        if backlightSlider <= 0 { return "moon.fill" }
        if backlightSlider < 40 { return "sun.min.fill" }
        return "sun.max.fill"
    }

    private var volumeIcon: String {
        if state.isMuted || sliderValue <= 0 { return "speaker.slash.fill" }
        if sliderValue < state.volumeMax * 0.4 { return "speaker.wave.1.fill" }
        return "speaker.wave.3.fill"
    }
}

/// 轻量交互按钮：在深色半透明玻璃上保持清晰可读，悬停与按压仅调整明暗，不缩放控件。
private struct GhostButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        GhostButtonBody(configuration: configuration, cornerRadius: cornerRadius)
    }
}

private struct GhostButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }

    private var foregroundOpacity: Double {
        if !isEnabled { return isDark ? 0.38 : 0.32 }
        if isHovering || configuration.isPressed { return 1.0 }
        return isDark ? 0.86 : 0.74
    }

    private var backgroundOpacity: Double {
        guard isEnabled else { return 0 }
        if configuration.isPressed { return isDark ? 0.20 : 0.13 }
        if isHovering { return isDark ? 0.14 : 0.08 }
        return 0
    }

    var body: some View {
        configuration.label
            .foregroundStyle(Color.primary.opacity(foregroundOpacity))
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(backgroundOpacity))
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { isHovering = $0 && isEnabled }
            .onChange(of: isEnabled) { enabled in
                if !enabled { isHovering = false }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isEnabled && isHovering)
    }
}

private struct SourceButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        SourceButtonBody(configuration: configuration, selected: selected)
    }
}

private struct SourceButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }
    private var activeHover: Bool { isEnabled && isHovering }

    var body: some View {
        configuration.label
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.gradient)
                        .overlay {
                            if activeHover {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.white.opacity(0.10))
                            }
                        }
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            Color.primary.opacity(
                                activeHover
                                    ? (isDark ? 0.18 : 0.10)
                                    : (isDark ? 0.10 : 0.055)
                            )
                        )
                }
            }
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(isDark ? 0.26 : 0.18), lineWidth: 1)
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            Color.primary.opacity(
                                activeHover
                                    ? (isDark ? 0.22 : 0.14)
                                    : (isDark ? 0.15 : 0.09)
                            ),
                            lineWidth: 1
                        )
                }
            }
            .shadow(
                color: selected ? Color.black.opacity(isDark ? 0.24 : 0.12) : .clear,
                radius: 3,
                y: 1
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .brightness(configuration.isPressed ? -0.06 : 0)
            .onHover { isHovering = $0 && isEnabled }
            .onChange(of: isEnabled) { enabled in
                if !enabled { isHovering = false }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: activeHover)
    }
}
