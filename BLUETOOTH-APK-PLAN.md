# Redmi G Pro 27U 蓝牙断网控制方案（最终架构）

## 1. 目标与边界

用低功耗蓝牙（BLE）取代日常无线 ADB，实现显示器关闭 Wi-Fi 彻底断网后的稳定控制：

- **首次部署**：通过一次 ADB 脚本安装显示器端侧载 APK 并完成权限/白名单/无障碍保活配置。
- **日常使用**：Mac 端 `MonitorSwitch` 通过 Core Bluetooth 直连显示器端 APK 的 BLE GATT 服务，完成信号源切换、背光调节、音量调节、静音与状态同步。
- **范围控制**：
  - 仅实现 `android/`（显示器端 APK + 构建/安装脚本）与 `macos/`（Core Bluetooth 通道与最小设置项接入）。
  - 保留原有 ADB 通道作为可切换备选，不删除现有 ADB 代码。
  - **不改动** `windows/`、`VERSION.txt`、`Assets/` 内已有 jar 文件，**不引入** Gradle / AndroidX / Kotlin / CocoaPods / 第三方依赖，**不扩展**未列出的额外画质/灯效功能。

---

## 2. 整体链路

```text
Mac (MonitorSwitch / Core Bluetooth)
   │  BLE GATT（自定义 Service UUID + 无系统弹窗直连 + 应用层 Token 鉴权）
   ▼
显示器侧载 APK (com.monitorswitch.ble)
   │  1) 复用 AdbGuardian 同款保活（无障碍服务 + STR/开机/亮屏唤醒 + 60s Alarm 兜底 + 休眠保护位）
   │  2) 本机直调 AudioManager / Settings.Global
   │  3) 本机 Binder 直调系统 TvService (mitv.internal.ITvService, tx=3)
   ▼
硬件执行（MtkDirectTool.jar 背光直写 / VolDirectTool.jar 音量直写 / am start EXTSRC_PLAY 切源）
```

> 真机实测前提已确认（`MiTV_MFFU1`，Android 14 / API 34，SELinux Enforcing）：
> 1. 硬件完整支持 BLE 外设广播与 GATT Server（`max_advt_instances = 20`）；
> 2. 普通侧载 APK 可直接通过 `ServiceManager.getService("TvService")` + `IBinder.transact(3, ...)` 执行本机系统命令（与 `Mimonitor_Toolbox` 中的 `AdbGuardian` 相同）。

---

## 3. 显示器端 APK 设计（`android/`）

- **包名**：`com.monitorswitch.ble`
- **构建方式**：纯 Java + 原生 Android SDK 命令行工具（`android/build-apk.sh`，使用本机 JDK 21 + `aapt2` / `javac` / `d8` / `zipalign` / `apksigner`，零第三方依赖）。
- **内置资产**：构建时直接从仓库根目录 `Assets/MtkDirectTool.jar` 和 `Assets/VolDirectTool.jar` 打包进 APK `assets/`，运行时由 APK 自行释放并通过 `TvService` 拷贝至 `/data/data/mitv.service/cache/`（不依赖桌面端 `adb push`）。

### 3.1 本机控制执行器
- **TvServiceBridge**：反射调用 `android.os.ServiceManager.getService("TvService")`，写入接口描述 `mitv.internal.ITvService` 与 `sh -c eval...`（`${IFS}` 编码空格），执行 `IBinder.transact(3, data, reply, 0)`。
- **切源**：经 `TvService` 串行执行 `am force-stop com.xiaomi.mitv.tvplayer` 后拉起 `com.xiaomi.mitv.tvplayer/.ExternalSourceActivity`（`EXTSRC_PLAY`，`input` = `23/24/29/30`，`-f 0x10000000`）；当前源直接从 `Settings.Global("mitv.tvplayer.hdmi.last.source")` 读取。
- **音量与静音**：
  - 首选本机 `AudioManager.setStreamVolume(STREAM_MUSIC, value, FLAG_SHOW_UI)` / `getStreamVolume` / `getStreamMaxVolume` / `adjustStreamVolume(..., ADJUST_TOGGLE_MUTE, FLAG_SHOW_UI)`；
  - 若写入后读回值未生效，自动回退经 `TvService` 调 `VolDirectTool.jar`。
- **背光（1–100）**：
  - 经 `TvService` 执行 `MtkDirectTool.jar set g_disp__disp_back_light <N> 3`；
  - 发送 `com.xiaomi.mitv.action.PIC_MODE_CHANGED`（`picmode=7`）刷新画质管线；
  - 写入 `Settings.Global` 的 `picture_backlight` 与 `xiaomi_picture_backlight`；
  - 状态读取优先取缓存/`Settings.Global`，首次启动经 `MtkDirectTool.jar get` 校准一次真实寄存器值。

### 3.2 后台保活与休眠唤醒（复用 `AdbGuardian` 已验证机制）
- **无障碍保活服务**：内置空壳 `KeepAliveAccessibilityService`，不拦截、不消费任何事件，仅用于提升进程优先级并在崩溃或重启后由系统拉起。
- **前台服务**：`BleControlService`（Android 14 `foregroundServiceType="connectedDevice"`），负责维护 GATT Server、BLE 广播与串行命令队列。
- **启动与唤醒监听**：
  - 静态广播 `BootReceiver`：`BOOT_COMPLETED`、`LOCKED_BOOT_COMPLETED`、`QUICKBOOT_POWERON`、`miui.intent.action.BOOT_COMPLETED`、`mitv.action.STR_BOOT_COMPLETED`、`MY_PACKAGE_REPLACED`、`com.monitorswitch.ble.ACTION_KEEP_ALIVE`。
  - 动态广播 `WakeReceiver`：`SCREEN_ON`、`USER_PRESENT`、`DREAMING_STOPPED`、`DOCK_IDLE_EXIT`，唤醒后检查 BLE 广播与 GATT 状态并在失效时自动恢复。
  - `AlarmManager` 60 秒低开销兜底检查（服务与广播正常时不重复重启）。
  - 启动时经 `TvService` 写入小米电视休眠保护位：`setprop persist.appcontrol_w_mask -134250497`。

### 3.3 一次性安装授权脚本（`android/install-apk.sh`）
输入显示器 ADB 地址，依次执行：
1. `adb install -r -d` 安装签名 APK；
2. 授予权限：`BLUETOOTH_ADVERTISE`、`BLUETOOTH_CONNECT`、`BLUETOOTH_SCAN`、`POST_NOTIFICATIONS`、`WRITE_SECURE_SETTINGS`；
3. 加入省电白名单：`cmd deviceidle whitelist +com.monitorswitch.ble`；
4. 将本包无障碍服务**追加**到 `settings secure enabled_accessibility_services`（保留已有条目，绝不覆盖清空），并设置 `accessibility_enabled 1`；
5. 启动应用/服务，写入默认或指定鉴权 Token（如通过 `am broadcast` / intent extra 或默认固定 Token），校验进程存活后输出配对信息。

---

## 4. BLE GATT 协议（固定规格）

无系统级配对弹窗，采用自定义 Service UUID 扫描直连 + 应用层 Token 鉴权：

- **Service UUID**：`7E3A0001-9B4C-4F12-A8D5-6C1E2B3A4D00`
- **Command Characteristic（Write / Write Without Response）**：`7E3A0002-9B4C-4F12-A8D5-6C1E2B3A4D00`
- **State / Response Characteristic（Read + Notify）**：`7E3A0003-9B4C-4F12-A8D5-6C1E2B3A4D00`

### 命令集（UTF-8 单行，以 `\n` 结尾，单包 < 120 字节）
- `AUTH <token>`：每次建立连接后的首条指令；未鉴权连接拒绝执行其他控制命令。
- `STATE`：读取当前状态。
- `SOURCE <id>`：`23`（HDMI 1）/ `24`（HDMI 2）/ `29`（DP）/ `30`（USB-C）。
- `VOLUME <0-100>`：设置音量。
- `MUTE`：切换静音。
- `BACKLIGHT <1-100>`：设置背光。
- `PING`：心跳检测。

### 应答与推送格式（UTF-8 单行 JSON，以 `\n` 结尾）
```json
{"ok":true,"cmd":"STATE","source":29,"volume":24,"volumeMax":100,"muted":false,"backlight":65}
```
错误时返回：
```json
{"ok":false,"cmd":"AUTH","err":"unauthorized"}
```

---

## 5. macOS 端集成设计（`macos/`）

- **协议层（`macos/Sources/Core/BleProtocol.swift`）**：定义 UUID 常量、命令编码与应答 JSON 解码，并在 `macos/Tests/` 中补充单元测试，保证 `./test.sh` 全绿。
- **蓝牙传输层（`macos/Sources/Core/BleClient.swift`）**：基于 `CoreBluetooth` 扫描目标 Service UUID、自动连接（优先重连上次记住的外设 UUID）、订阅 Notify、自动发送 `AUTH <token>` 并在断线后指数退避重连。
- **配置层（`macos/Sources/Core/Config.swift`）**：新增连接模式（`bluetooth` / `adb`）、BLE Token、已记住外设 UUID；原有 ADB 配置保持不变。
- **应用状态与设置（`AppState.swift` / `SettingsView.swift` / `PanelContent.swift` / `build.sh`）**：
  - `build.sh` 生成的 `Info.plist` 添加 `NSBluetoothAlwaysUsageDescription`；
  - `AppState` 按连接模式将刷新、切源、背光、音量与静音路由到 BLE 或 ADB，复用现有滑块逻辑、键盘音量键接管与悬浮 HUD；
  - `SettingsView` 仅增加连接方式切换（蓝牙 / ADB）与 BLE Token / 重连控制，不重构现有主面板样式。

---

## 6. 验收清单

1. `android/build-apk.sh` 可在当前机器成功产出签名 APK；
2. `./test.sh` 与 `./build.sh` 全部通过（macOS 单元测试 + `MonitorSwitch.app` 构建）；
3. 真机验证（用户连接显示器后执行）：
   - 运行 `android/install-apk.sh <ip>` 完成一次性部署；
   - 关闭显示器 Wi-Fi 彻底断网；
   - 验证 Mac 蓝牙自动连上、无需遥控器点配对弹窗；
   - 验证音量、静音、DP/HDMI 切源、背光 1–100 实际生效；
   - 验证显示器待机/唤醒或重启后自动恢复广播并重连。
