// MonitorSwitch — Redmi G Pro 27U 信号源切换菜单栏工具
// 原理与命令提取自 YiHoooong/Mimonitor_Toolbox（MIT）：
//   切源: am start -a com.xiaomi.mitv.tvplayer.EXTSRC_PLAY
//         -n com.xiaomi.mitv.tvplayer/.ExternalSourceActivity --ei input <ID> -f 0x10000000
//   读源: settings get global mitv.tvplayer.hdmi.last.source
//   ID:   23=HDMI1 24=HDMI2 29=DP 30=USB-C
import SwiftUI
import AppKit

@main
struct MonitorSwitchApp: App {
    @StateObject private var state = AppState()

    init() {
        // 锁定为附加应用（无 Dock 图标）：Info.plist 的 LSUIElement 已声明，
        // 但弹出设置面板时 AppKit 可能临时提升为常规应用，这里显式固定
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            PanelContent(state: state)
        } label: {
            if state.adbMissing {
                Image(systemName: "exclamationmark.circle")
            } else if !state.configured {
                Image(systemName: "questionmark.circle")
            } else {
                Image(systemName: state.online ? "display" : "display.slash")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
