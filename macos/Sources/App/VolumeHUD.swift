import SwiftUI
import AppKit

// MARK: - 原生风格音量 HUD（不抢焦点、零延迟反馈）

@MainActor
private final class VolumeHUDModel: ObservableObject {
    @Published var volume: Int = 0
    @Published var maxVolume: Int = 100
    @Published var isMuted: Bool = false
}

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct VolumeHUDView: View {
    @ObservedObject var model: VolumeHUDModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDark: Bool { colorScheme == .dark }

    private var progress: CGFloat {
        guard model.maxVolume > 0 else { return 0 }
        return min(max(CGFloat(model.volume) / CGFloat(model.maxVolume), 0), 1)
    }

    private var symbolName: String {
        if model.isMuted || model.volume <= 0 { return "speaker.slash.fill" }
        if progress < 0.34 { return "speaker.wave.1.fill" }
        if progress < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "display")
                    .font(.system(size: 10, weight: .semibold))
                Text("G Pro 27U")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Color.primary.opacity(isDark ? 0.72 : 0.60))
            .padding(.top, 16)

            Spacer(minLength: 8)

            Image(systemName: symbolName)
                .font(.system(size: 52, weight: .regular))
                .foregroundColor(model.isMuted ? .secondary : .primary)
                .frame(height: 62)

            Text(model.isMuted ? "静音" : "\(model.volume)")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundColor(model.isMuted ? .secondary : .primary)
                .padding(.top, 4)

            Spacer(minLength: 10)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(isDark ? 0.22 : 0.16))
                    .frame(width: 142, height: 6)
                Capsule()
                    .fill(model.isMuted ? Color.secondary.opacity(0.35) : Color.primary.opacity(0.88))
                    .frame(width: max(0, 142 * progress), height: 6)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: progress)
            }
            .padding(.bottom, 20)
        }
        .frame(width: 184, height: 184)
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(isDark ? 0.18 : 0.12), lineWidth: 1)
        }
    }
}

@MainActor
final class VolumeHUDController {
    static let shared = VolumeHUDController()

    private let model = VolumeHUDModel()
    private var panel: HUDPanel?
    private var hideWorkItem: DispatchWorkItem?
    private var fadeGeneration: Int = 0

    func show(volume: Int, maxVolume: Int, isMuted: Bool) {
        model.volume = volume
        model.maxVolume = max(maxVolume, 1)
        model.isMuted = isMuted

        let panel = ensurePanel()
        position(panel)

        fadeGeneration &+= 1
        hideWorkItem?.cancel()

        // 若正在淡出，立刻拉回满不透明度
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        panel.animator().alphaValue = 1
        NSAnimationContext.endGrouping()
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        let currentGen = fadeGeneration
        let item = DispatchWorkItem { [weak self] in
            self?.fadeOut(expectedGeneration: currentGen)
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: item)
    }

    private func ensurePanel() -> HUDPanel {
        if let panel { return panel }

        let size = NSSize(width: 184, height: 184)
        let newPanel = HUDPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .statusBar
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.ignoresMouseEvents = true
        newPanel.hidesOnDeactivate = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 22
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true

        let hosting = NSHostingView(rootView: VolumeHUDView(model: model))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: blur.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])

        newPanel.contentView = blur
        newPanel.invalidateShadow()
        panel = newPanel
        return newPanel
    }

    private func position(_ panel: HUDPanel) {
        let mouseScreen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        guard let screen = NSScreen.main ?? mouseScreen ?? NSScreen.screens.first else { return }
        let frame = screen.frame
        let size = panel.frame.size
        let x = round(frame.midX - size.width / 2)
        let y = round(frame.minY + max(110, frame.height * 0.14))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func fadeOut(expectedGeneration: Int) {
        guard let panel, fadeGeneration == expectedGeneration else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, self.fadeGeneration == expectedGeneration else { return }
                panel?.orderOut(nil)
            }
        })
    }
}
