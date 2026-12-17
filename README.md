# MonitorSwitch — Redmi 显示器 G Pro 27U 控制工具（macOS 菜单栏 / Windows 托盘）

| macOS 菜单栏 | Windows 托盘 |
| :---: | :---: |
| <img src="screenshot-macos-v1.2.0.png" alt="MonitorSwitch 1.2.0 macOS 菜单栏面板" width="360"> | <img src="screenshot-windows.png" alt="MonitorSwitch Windows 11 托盘面板" width="360"> |

> A lightweight macOS menu bar app and Windows system-tray app for the **Redmi G Pro 27U smart monitor** (2025 & 2026): switch input sources, adjust backlight and volume over **Bluetooth (BLE) offline mode** (with the companion APK on the monitor) or **wireless ADB** (zero monitor-side installation).

在 macOS 菜单栏 / Windows 桌面托盘中一键切换 Redmi G Pro 27U 智能显示器的**信号源**（DP / HDMI 1 / HDMI 2 / USB-C）、调节**背光**和**音量**。两端都支持**低功耗蓝牙（BLE）断网控制**（配合显示器端 APK），也都可以使用免装显示器端应用的**无线 ADB**。

> **推荐优先使用蓝牙模式**：通过 BLE 长连接直接控制显示器，调节音量和切源时无需启动 `adb`，显示器的 Wi-Fi 可以保持关闭。

| 平台 | 实现 | 入口 / 角色 |
|---|---|---|
| macOS | SwiftUI 菜单栏应用（`macos/Sources/`，按 Core / App 分层） | 菜单栏图标（支持蓝牙 BLE / 无线 ADB 双通道） |
| Windows | **C++ / C++/WinRT + WinUI 3** 原生桌面应用 | 桌面右下角托盘图标（支持蓝牙 BLE / 无线 ADB 双通道） |
| Android（显示器端） | 纯 Java 轻量侧载 APK（`android/`，包名 `com.monitorswitch.ble`，零第三方依赖） | BLE GATT 后台服务（供 macOS 和 Windows 直连） |

## 兼容性

| 机型 | 状态 |
|---|---|
| Redmi G Pro 27U **2025 款**（XMI27B3 / MiTV-MFFU1，出厂 HyperOS 2） | ✅ 已实测（开发与日常使用机） |
| Redmi G Pro 27U **2026 款**（XMI3009，出厂 HyperOS 3） | 🔶 理论可用（命令集提取自 [Mimonitor_Toolbox](https://github.com/YiHoooong/Mimonitor_Toolbox)，其在 2026 款 + HyperOS 3.0.112.0 上验证通过） |

**两款理论上都可以使用**：核心通道是小米电视系通用的（`EXTSRC_PLAY` 信号源意图、`settings` 键值、MTK 寄存器）。如果你在 2026 款上使用遇到差异，欢迎提 issue 反馈。

## 功能

macOS 与 Windows 两端功能对齐：

- 🔵 **蓝牙（BLE）断网控制**：macOS 用 Core Bluetooth，Windows 用系统 BLE GATT API。两端都直连同一个 `MonitorSwitchBLE.apk`，使用 Token 鉴权和自动重连，无需预先在系统蓝牙设置中配对。可在应用设置中随时切回无线 ADB。
- 🖥 一键切换信号源：DP / HDMI 1 / HDMI 2 / USB-C，当前源实时打勾
- 🔆 背光拖动条（1–100）——寄存器直写 `g_disp__disp_back_light` + `PIC_MODE_CHANGED` 广播刷新 + settings 记账，松手即时生效（与 Mimonitor_Toolbox 同款三步）
- 🔊 音量拖动条（0–100）+ 静音按钮——**一步到位**：蓝牙模式优先本机 `AudioManager` 直调、异常回退 `VolDirectTool`；ADB 模式经自研 `VolDirectTool` 以 system 身份直调 `AudioManager.setStreamVolume`（与小爱同学同一条生效路径），瞬时生效，异常时自动回退 keyevent 步进
- ⌨️ 可选接管键盘音量键：在线时控制显示器、离线时回退系统，支持连按 / 长按加速与音量浮层；macOS 用 Option、Windows 用 Alt 临时调节系统音量
- 设置中的「开机自启」默认关闭，切换立即生效。登录后自动驻留在 Mac 菜单栏或 Windows 托盘。
- ● 连接状态同步与自动重连，掉线时图标变为划线显示器
- 内置 `MtkDirectTool.jar`（MIT）与 `VolDirectTool.jar`，蓝牙 APK 自带部署、ADB 模式首次连接自动部署

Windows 版额外的桌面平台适配：

- 托盘图标四态（在线 / 离线 / 未配置 / 未找到 adb），按任务栏明暗自动反色
- 左键托盘图标开合面板；右键菜单：打开面板 / 刷新 / 设置… / 退出
- 无边框 WinUI 3 弹出面板，固定在托盘所在屏幕的任务栏边缘，点击别处自动收起
- 单实例运行，重复启动会唤出已有实例的面板
- 配置存注册表 `HKCU\Software\Wuhan\MonitorSwitch`（对应 macOS 的 UserDefaults）

## 要求

### macOS

- macOS 13+（发布包适用于 Apple Silicon / arm64）
- **蓝牙模式**：显示器端安装 Releases 中附带的 `MonitorSwitchBLE-*.apk` 即可，Mac 端**不需要**安装 `adb`，显示器也不需要联网
- **无线 ADB 模式**：本机装有 `adb`（`brew install android-platform-tools`，或 Android SDK platform-tools）

### 显示器端蓝牙 APK（Android，可选）

- 仅在使用蓝牙模式时需要；可直接在 [Releases](https://github.com/HanHan666666/redmi-g-pro-27u-monitorswitch/releases) 下载预编译签名包 `MonitorSwitchBLE-*.apk`
- 从源码自行构建需要 JDK 21 + Android SDK 命令行工具（`platforms;android-34`、`build-tools;34.0.0`），无需 Android Studio 或 Gradle

### Windows

- Windows 10 1809（17763）或更高 / Windows 11，x64
- **蓝牙模式**：电脑有支持 BLE 的蓝牙适配器，显示器端装有上述 APK；电脑无需安装 `adb`。
- **无线 ADB 模式**：电脑装有 `adb`（Android platform-tools）。程序会自动在 PATH、`%LOCALAPPDATA%\Android\Sdk\platform-tools`、Scoop、Chocolatey、WinGet、`C:\platform-tools` 等位置查找。
- 运行**不需要**安装 Windows App SDK 运行时（构建产物为自包含部署）
- 从源码构建需要 Visual Studio 2022（「使用 C++ 的桌面开发」工作负载）+ Windows 11 SDK 10.0.22621

## 构建与安装

### macOS

从 [Releases](https://github.com/HanHan666666/redmi-g-pro-27u-monitorswitch/releases) 下载 `MonitorSwitch-*-macOS.zip`，解压后将 `MonitorSwitch.app` 拖入「应用程序」文件夹。发布页同时提供 SHA-256 校验文件。

从源码构建与测试：

```bash
./test.sh           # 运行 macOS Core 单元测试（无需 Xcode）
./build.sh          # 产出 build/MonitorSwitch.app（默认自动用本机 "MonitorSwitch Dev" 证书，无则回退 ad-hoc 签名）
./install.sh        # 构建并安装到 /Applications，然后启动
```

开启「接管键盘音量键」后，点「打开系统设置」。macOS 27.3 起，在「隐私与安全性 → 系统与 App 保护覆盖」里点「＋」添加正在运行的 MonitorSwitch。可用「在访达中显示」定位。较早版本请查看「辅助功能」。仅在信任应用时授权，拒绝后仍可使用菜单栏调节音量。若更新后权限失效，请核对列表中的旧项并重新添加。

本地构建可用 `CODESIGN_IDENTITY` 指定固定的代码签名证书。GitHub Actions 发布可配置 `MACOS_CERTIFICATE_BASE64`（Developer ID Application 的 p12 文件经 Base64 编码）和 `MACOS_CERTIFICATE_PASSWORD`。保持签名身份和应用标识一致有助于保留授权。未配置时使用临时签名，更新后可能需要重新授权。

macOS 版本号由根目录的 `VERSION.txt` 管理。推送 `macos-v1.3.1` 这样的标签会自动构建并发布 macOS ZIP、显示器端 `MonitorSwitchBLE-*.apk` 及对应 SHA-256 校验文件，标签版本须与 `VERSION.txt` 一致。

### 显示器端蓝牙 APK（Android）

推荐直接从 [Releases](https://github.com/HanHan666666/redmi-g-pro-27u-monitorswitch/releases) 下载 `MonitorSwitchBLE-*.apk`，使用 U 盘、文件管理器或任意电视安装工具安装到显示器。

从源码构建与（可选）ADB 一键安装：

```bash
./android/build-apk.sh                    # 产出签名包 android/build/MonitorSwitchBLE.apk（自动打入 MtkDirectTool / VolDirectTool）
./android/install-apk.sh <显示器IP> [Token]  # 可选：经 ADB 一次性完成安装、权限授予、省电白名单与无障碍保活开启
```

### Windows

从 [Releases](https://github.com/HanHan666666/redmi-g-pro-27u-monitorswitch/releases) 下载 `MonitorSwitch-*-Windows-x64-Setup.exe` 安装。安装程序按当前用户安装，创建开始菜单入口，并支持卸载；无需管理员权限。也可下载 `Windows-x64.zip`，解压后运行 `MonitorSwitch.exe`。

安装包和便携包均包含 Windows App SDK 与 Visual C++ 运行库。仅在使用无线 ADB 模式时需要另装 `adb`。

从源码构建：

```powershell
cd windows
.\build.ps1                 # Release x64
# 或 .\build.ps1 -Configuration Debug
```

产物：`windows\build\Release\MonitorSwitch.exe`，同目录下的 DLL / jar 需一起拷贝（整个 `Release` 目录即可使用）。

使用 PowerShell 7 和 [Inno Setup 6.3+](https://jrsoftware.org/isdl.php) 生成安装包：

```powershell
.\windows\package.ps1
# 或指定版本：.\windows\package.ps1 -Version 1.1.0
```

打包产物位于 `windows\dist\`：安装程序、便携 ZIP、SHA-256 校验文件。发布流程会验证安装、覆盖安装、WinUI 面板启动与卸载。

GitHub Actions 在 Windows 相关变更推送到 `main`、提交 PR 或手动运行时自动构建。推送与 `windows/VERSION.txt` 匹配的标签（如 `windows-v1.4.0`）会单独发布 Windows 安装包。

应用图标由 `python windows\tools\make_icon.py` 生成（仓库已包含生成好的 `AppIcon.ico`，只有想改图标时才需要重跑）。

## 使用

### 方式一：蓝牙断网模式（推荐，macOS / Windows）

1. 从 [Releases](https://github.com/HanHan666666/redmi-g-pro-27u-monitorswitch/releases) 下载 `MonitorSwitchBLE-*.apk`，用 U 盘或任意侧载工具安装到显示器；
2. 在显示器上打开一次 **MonitorSwitch BLE**，用遥控器允许蓝牙权限（界面会显示服务状态与默认 Token：`MonitorSwitchBLE`；界面也内置了无障碍保活与电池优化快捷入口，可按需开启增强待机保活，或改用 `./android/install-apk.sh <显示器IP>` 一次性自动配置）；
3. 切回电脑，在 MonitorSwitch「设置…」中选择 **蓝牙**，填入显示器上看到的 Token，点击「保存」或「重连」。Windows 需要打开系统蓝牙；macOS 如提示蓝牙权限，请允许；
4. 连接成功后可以直接**关闭显示器 Wi-Fi 彻底断网**，日常全部走低功耗蓝牙控制。

### 方式二：无线 ADB 模式（macOS / Windows，免装显示器端应用）

1. 显示器上开启「网络 ADB 调试」（设置 → 账号与安全 → ADB 调试），电脑与显示器同一局域网
2. 首次启动打开设置面板（macOS 选择 ADB 模式），填入显示器的 ADB 地址（如 `192.168.1.100:5555`，端口可省略）
3. 首次连接时显示器会弹出授权对话框，用遥控器选「始终允许」
4. macOS 点击菜单栏图标、Windows 左键点击托盘图标即可打开面板；Windows 右键托盘图标还有快捷菜单

## 目录结构

```
macos/                     macOS 版（SwiftUI，Core / App 分层）
  Sources/Core/            无 UI 核心模块：Config / BleProtocol / BleClient / Adb / Device / 步进加速 / 音量键策略 / 尾次合并写入队列
  Sources/App/             应用层：MonitorSwitchApp / @MainActor AppState / EventTap / HUD / 面板与设置
  Tests/                   macOS Core 单元测试（零依赖，仅需 CommandLineTools）
android/                   显示器端蓝牙服务 APK（纯 Java，零第三方依赖，com.monitorswitch.ble）
  src/.../BleControlService.java        BLE GATT Server、Token 鉴权、前台服务与唤醒恢复
  src/.../MonitorController.java        本机切源、背光直写、音量/静音与 JAR 部署
  src/.../TvServiceBridge.java          本机 TvService Binder 调用封装
  src/.../KeepAliveAccessibilityService.java / BootReceiver.java  无障碍与 STR/开机保活
  src/.../MainActivity.java             首次启动权限引导、状态与 Token 展示页
  build-apk.sh / install-apk.sh         纯 Android SDK CLI 构建脚本与可选 ADB 一键部署脚本
build.sh / test.sh / install.sh  macOS 构建 / 测试 / 安装脚本
windows/                   Windows 版（C++/WinUI 3）
  MonitorSwitch.vcxproj    项目文件（NuGet：Microsoft.WindowsAppSDK 1.8）
  App.h / App.cpp         应用入口：轮询定时器、托盘图标、单实例
  MainWindow.h / .cpp      托盘弹出面板（信号源 / 背光 / 音量）
  SettingsWindow.h / .cpp  ADB 地址设置窗口
  Adb.cpp                  adb 进程封装：参数转义、管道并发读取、超时强杀、串行化
  Device.cpp               Mtk / VolDirect 通道与音量解析
  AppState.cpp             状态机、轮询、设备动作（音量直写 + keyevent 回退）
  TrayIcon.cpp             Shell_NotifyIcon + GDI+ 动态绘制图标
  Config.cpp               注册表读写、地址规范化
  Assets/                  内嵌设备端 jar 与应用图标
  build.ps1                构建脚本
  package.ps1              安装包 / 便携包 / 校验文件打包脚本
  installer/               Inno Setup 安装程序定义
```

## 原理与致谢

本项目在底层设备控制与显示器端保活上多处借鉴并感谢开源项目 **[YiHoooong/Mimonitor_Toolbox](https://github.com/YiHoooong/Mimonitor_Toolbox)**（MIT License）：

- 切源命令（`EXTSRC_PLAY`）、信号源 ID 映射与寄存器直写背光三步流程；
- 内嵌其开源的寄存器读写工具 `MtkDirectTool.jar`（MIT）；
- 借系统 `TvService`（`mitv.internal.ITvService`）执行本机系统命令的 `${IFS}` 空格编码约定；
- 蓝牙伴侣 APK 的电视端保活与休眠恢复机制借鉴了其 `AdbGuardian` 的实践经验（空壳 `AccessibilityService` 提升进程优先级、`mitv.action.STR_BOOT_COMPLETED` 监听小米电视 STR 待机唤醒、`persist.appcontrol_w_mask` 待机保护位与 `AlarmManager` 兜底检查）。

核心设备控制路径如下：

```
# 切信号源（ID: 23=HDMI1  24=HDMI2  29=DP  30=USB-C）
am start -a com.xiaomi.mitv.tvplayer.EXTSRC_PLAY \
  -n com.xiaomi.mitv.tvplayer/.ExternalSourceActivity --ei input <ID> -f 0x10000000

# 当前源读取
settings get global mitv.tvplayer.hdmi.last.source
# 背光三步：寄存器直写 → 广播刷新 → settings 记账
#   MtkDirectTool set g_disp__disp_back_light <N>
#   am broadcast -a com.xiaomi.mitv.action.PIC_MODE_CHANGED --ei picmode 7
#   settings put global picture_backlight / xiaomi_picture_backlight <N>
```

**蓝牙断网链路**：macOS 和 Windows 扫描同一个 GATT 服务（`7E3A0001-9B4C-4F12-A8D5-6C1E2B3A4D00`），通过 `AUTH <token>` 鉴权后下发单行指令；显示器端 APK（`com.monitorswitch.ble`）用本机 Android API 完成切源、背光和音量操作，再经 GATT Notify 返回实际状态，全程无需局域网和 Wi-Fi。

注意：这台固件上存在「写账不动物件」的坑——`media_session --set` 返回成功但**不会真正改音量**（假成功；shell 直写通道被阉，连借 system uid 走 `cmd` 也会因 AppOps 包归属校验抛异常）；背光只写 `settings put` 也**不会改变实际亮度**，必须走寄存器直写。本项目已替你踩过这些坑。

音量的解法是自研 [`VolDirectTool`](Assets/VolDirectTool.java)（约 60 行，源码随仓库）：经 TvService 的 `app_process` 以 system 身份运行，`Looper.prepareMainLooper()` + `ActivityThread.systemMain()` 拿到 system context 后直调 `AudioManager.setStreamVolume`——这正是小爱同学设音量的同一条路，一次调用瞬时生效。构建它只需 `javac` + Google Maven 的 r8.jar（d8），无需 Android SDK。

Windows 版完全复用同一套设备命令；与 macOS 版的实现差异主要在宿主层：用 `CreateProcessW` + 双管道并发读取 + 超时强杀代替 `Process`，用互斥量串行化设备 I/O（等价于 macOS 的串行 `DispatchQueue`），用注册表代替 `UserDefaults`，用 Win32 托盘 + WinUI 3 无边框窗口代替 `MenuBarExtra`。

## 许可

[MIT](LICENSE)。内嵌的 `MtkDirectTool.jar` 来自 [YiHoooong/Mimonitor_Toolbox](https://github.com/YiHoooong/Mimonitor_Toolbox)（MIT），显示器端保活思路亦致谢其 `AdbGuardian`。
