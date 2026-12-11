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
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        VStack(alignment: .leading, spacing: 8) {
            Label("G Pro 27U", systemImage: "display")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Image(systemName: symbolName)
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 24)
                    .accessibilityHidden(true)

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(contrast == .increased ? 0.40 : 0.20))
                        Capsule()
                            .fill(model.isMuted ? Color.secondary : Color.primary)
                            .frame(width: geometry.size.width * progress)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: progress)
                    }
                }
                .frame(height: 6)
                .accessibilityHidden(true)

                Text(model.isMuted ? "静音" : "\(model.volume)")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 32, alignment: .trailing)
                    .accessibilityLabel(model.isMuted ? "静音" : "音量 \(model.volume)")
            }
            .foregroundStyle(.primary)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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

        let size = NSSize(width: 248, height: 72)
        let cornerRadius: CGFloat = 25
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
        newPanel.hasShadow = false
        newPanel.ignoresMouseEvents = true
        newPanel.hidesOnDeactivate = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let hosting = NSHostingView(rootView: VolumeHUDView(model: model))
        #if SUPPORTS_LIQUID_GLASS
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.contentView = hosting
            newPanel.contentView = glass
            panel = newPanel
            return newPanel
        }
        #endif

        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        // maskImage 也会裁剪由窗口合成器处理的窗后模糊。
        blur.maskImage = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }

        hosting.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: blur.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])

        newPanel.contentView = blur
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
