import SwiftUI
import AppKit

// MARK: - 面板（.window 样式：点按钮不收起，可连点音量）

struct PanelContent: View {
    @ObservedObject var state: AppState
    @State private var sliderValue: Double = 0
    @State private var dragging = false
    @State private var backlightSlider: Double = 1
    @State private var backlightDragging = false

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
                                    .font(.caption.weight(.semibold))
                                    .opacity(selected ? 1 : 0)
                            }
                            .font(.callout.weight(.medium))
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
                controlHeading("背光", value: state.online ? "\(Int(backlightSlider.rounded()))%" : "—")
                HStack(spacing: 10) {
                    Image(systemName: backlightIcon)
                        .foregroundColor(.secondary)
                        .frame(width: 20)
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
                controlHeading("音量", value: state.online ? "\(Int(sliderValue.rounded()))" : "—")
                HStack(spacing: 10) {
                    Button {
                        state.toggleMute()
                    } label: {
                        Image(systemName: volumeIcon)
                            .foregroundColor(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .modifier(SubtleHoverFeedback(cornerRadius: 5))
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
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                }
                .modifier(SubtleHoverFeedback(cornerRadius: 6))
                Spacer()
                Button { state.refresh() } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 24, height: 24)
                }
                .modifier(SubtleHoverFeedback(cornerRadius: 6))
                .accessibilityLabel("刷新连接状态")
                .help("刷新连接状态")
                Button { NSApplication.shared.terminate(nil) } label: {
                    Text("退出")
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                }
                .modifier(SubtleHoverFeedback(cornerRadius: 6))
                .padding(.leading, 4)
            }
            .buttonStyle(.borderless)
            .foregroundColor(.secondary)
            .controlSize(.small)
        }
        .padding(16)
        .frame(width: 340)
    }

    private var headerView: some View {
        HStack(spacing: 10) {
            Image(systemName: "display")
                .font(.system(size: 20))
                .foregroundColor(.accentColor)
                .frame(width: 36, height: 36)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                Text("Redmi G Pro 27U")
                    .font(.headline)
                Text(statusDetail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(statusDetail)
            }
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Circle()
                    .fill(state.online ? Color.green : Color.secondary)
                    .frame(width: 6, height: 6)
                Text(state.online ? "已连接" : "未连接")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .fixedSize()
        }
    }

    private var statusDetail: String {
        if state.adbMissing {
            return "未找到 adb，请安装 platform-tools"
        } else if !state.configured {
            return "请在设置中填写显示器地址"
        }
        return Config.deviceAddress ?? ""
    }

    private func controlHeading(_ title: String, value: String) -> some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            Text(value)
                .font(.callout.monospacedDigit())
                .foregroundColor(.secondary)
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

/// 只调整背景明暗；不缩放控件，且遵循禁用状态与系统的减少动态效果设置。
private struct SubtleHoverFeedback: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.primary.opacity(isEnabled && isHovering ? 0.055 : 0))
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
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
        configuration.label
            .foregroundColor(selected ? .accentColor : .primary)
            .modifier(SubtleHoverFeedback(cornerRadius: 9))
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.06))
            }
            .brightness(configuration.isPressed ? -0.05 : 0)
    }
}
