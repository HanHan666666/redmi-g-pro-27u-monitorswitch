# MonitorSwitch — Redmi 显示器 G Pro 27U 控制工具（macOS 菜单栏 / Windows 托盘）

| macOS 菜单栏 | Windows 托盘 |
| :---: | :---: |
| <img src="screenshot-macos-v1.2.0.png" alt="MonitorSwitch 1.2.0 macOS 菜单栏面板" width="360"> | <img src="screenshot-windows.png" alt="MonitorSwitch Windows 11 托盘面板" width="360"> |

> A lightweight macOS menu bar app and Windows system-tray app for the **Redmi G Pro 27U smart monitor** (2025 & 2026): switch input sources, adjust backlight and volume over wireless ADB — nothing needs to be installed on the monitor.

在 macOS 菜单栏 / Windows 桌面托盘中一键切换 Redmi G Pro 27U 智能显示器的**信号源**（DP / HDMI 1 / HDMI 2 / USB-C）、调节**背光**和**音量**。显示器端无需安装任何应用，走无线 ADB。

| 平台 | 实现 | 入口 |
|---|---|---|
| macOS | SwiftUI 菜单栏应用（`macos/Sources/`，按 Core / App 分层） | 菜单栏图标 |
| Windows | **C++ / C++/WinRT + WinUI 3** 原生桌面应用 | 桌面右下角托盘图标 |

## 兼容性

| 机型 | 状态 |
|---|---|
| Redmi G Pro 27U **2025 款**（XMI27B3 / MiTV-MFFU1，出厂 HyperOS 2） | ✅ 已实测（开发与日常使用机） |
| Redmi G Pro 27U **2026 款**（XMI3009，出厂 HyperOS 3） | 🔶 理论可用（命令集提取自 [Mimonitor_Toolbox](https://github.com/YiHoooong/Mimonitor_Toolbox)，其在 2026 款 + HyperOS 3.0.112.0 上验证通过） |

**两款理论上都可以使用**：核心通道是小米电视系通用的（`EXTSRC_PLAY` 信号源意图、`settings` 键值、MTK 寄存器）。如果你在 2026 款上使用遇到差异，欢迎提 issue 反馈。

## 功能

macOS 与 Windows 两端功能对齐：

- 🖥 一键切换信号源：DP / HDMI 1 / HDMI 2 / USB-C，当前源实时打勾
- 🔆 背光拖动条（1–100）——寄存器直写 `g_disp__disp_back_light` + `PIC_MODE_CHANGED` 广播刷新 + settings 记账，松手即时生效（与 Mimonitor_Toolbox 同款三步）
- 🔊 音量拖动条（0–100）+ 静音按钮——**一步到位**：自研 `VolDirectTool` 经 TvService 以 system 身份直调 `AudioManager.setStreamVolume`（与小爱同学同一条生效路径），瞬时生效；异常时自动回退 keyevent 步进
- ⌨️ 可选接管键盘音量键：在线时控制显示器、离线时回退系统，支持连按 / 长按加速与音量浮层；macOS 用 Option、Windows 用 Alt 临时调节系统音量
- ● 连接状态轮询（10s）+ 自动重连，掉线时图标变为划线显示器
- 首次连接自动向显示器部署内嵌的 `MtkDirectTool.jar`（5KB，MIT）并读寄存器校准真实背光
- 首次运行设置设备地址，配置不写死

Windows 版额外的桌面平台适配：

- 托盘图标四态（在线 / 离线 / 未配置 / 未找到 adb），按任务栏明暗自动反色
- 左键托盘图标开合面板；右键菜单：打开面板 / 刷新 / 设置… / 退出
- 设置中的「开机自启」开关：默认关闭，切换立即生效；登录 Windows 后自动驻留托盘，无需管理员权限
- 无边框 WinUI 3 弹出面板，固定在托盘所在屏幕的任务栏边缘，点击别处自动收起
- 单实例运行，重复启动会唤出已有实例的面板
- 配置存注册表 `HKCU\Software\Wuhan\MonitorSwitch`（对应 macOS 的 UserDefaults）

## 要求

### macOS

- macOS 13+（发布包适用于 Apple Silicon / arm64）
- 本机装有 adb（`brew install android-platform-tools`，或 Android SDK platform-tools）

### Windows

- Windows 10 1809（17763）或更高 / Windows 11，x64
- 本机装有 adb（Android platform-tools）。程序会自动在 PATH、`%LOCALAPPDATA%\Android\Sdk\platform-tools`、Scoop、Chocolatey、WinGet、`C:\platform-tools` 等位置查找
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

> 提示：如果开启了「接管键盘音量键」并频繁本地重新编译安装，可在「钥匙串访问」中创建一个名为 `MonitorSwitch Dev` 的本地自签名代码签名证书；`build.sh` 会自动使用它签名，覆盖安装后不再需要反复重新勾选辅助功能权限。

macOS 版本号由根目录的 `VERSION.txt` 管理。推送 `macos-v1.2.0` 这样的标签会自动构建并发布 macOS ZIP 与校验文件，标签版本须与 `VERSION.txt` 一致。

### Windows

从 [Releases](https://github.com/HanHan666666/redmi-g-pro-27u-monitorswitch/releases) 下载 `MonitorSwitch-*-Windows-x64-Setup.exe` 安装。安装程序按当前用户安装，创建开始菜单入口，并支持卸载；无需管理员权限。也可下载 `Windows-x64.zip`，解压后运行 `MonitorSwitch.exe`。

安装包和便携包均包含 Windows App SDK 与 Visual C++ 运行库。ADB 仍需单独安装（见「要求」）。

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

GitHub Actions 在推送 `main`、提交 Windows 相关 PR 或手动运行时自动构建，包可从 Actions 的 Artifacts 下载。推送 `windows-v1.1.0` 这样的标签会自动创建 Windows Release；`v*` 标签同时触发原有 macOS 发布流程。

应用图标由 `python windows\tools\make_icon.py` 生成（仓库已包含生成好的 `AppIcon.ico`，只有想改图标时才需要重跑）。

## 使用

1. 显示器上开启「网络 ADB 调试」（设置 → 账号与安全 → ADB 调试），电脑与显示器同一局域网
2. 首次启动会弹出 ADB 设置面板，填入显示器的 ADB 地址（如 `192.168.1.100:5555`，端口可省略）
3. 首次连接时显示器会弹出授权对话框，用遥控器选「始终允许」
4. macOS 点击菜单栏图标、Windows 左键点击托盘图标即可打开面板；Windows 右键托盘图标还有快捷菜单

## 目录结构

```
macos/                     macOS 版（SwiftUI，Core / App 分层）
  Sources/Core/            无 UI 核心模块：Config / Adb / Device / 步进加速 / 音量键策略 / 尾次合并写入队列
  Sources/App/             应用层：MonitorSwitchApp / @MainActor AppState / EventTap / HUD / 面板与设置
  Tests/                   macOS Core 单元测试（零依赖，仅需 CommandLineTools）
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

切源命令与信号源 ID 映射提取自 [YiHoooong/Mimonitor_Toolbox](https://github.com/YiHoooong/Mimonitor_Toolbox)（MIT License），寄存器读写内嵌其 `MtkDirectTool.jar`：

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

注意：这台固件上存在「写账不动物件」的坑——`media_session --set` 返回成功但**不会真正改音量**（假成功；shell 直写通道被阉，连借 system uid 走 `cmd` 也会因 AppOps 包归属校验抛异常）；背光只写 `settings put` 也**不会改变实际亮度**，必须走寄存器直写。本项目已替你踩过这些坑。

音量的解法是自研 [`VolDirectTool`](Assets/VolDirectTool.java)（约 60 行，源码随仓库）：经 TvService 的 `app_process` 以 system 身份运行，`Looper.prepareMainLooper()` + `ActivityThread.systemMain()` 拿到 system context 后直调 `AudioManager.setStreamVolume`——这正是小爱同学设音量的同一条路，一次调用瞬时生效。构建它只需 `javac` + Google Maven 的 r8.jar（d8），无需 Android SDK。

Windows 版完全复用同一套设备命令；与 macOS 版的实现差异主要在宿主层：用 `CreateProcessW` + 双管道并发读取 + 超时强杀代替 `Process`，用互斥量串行化设备 I/O（等价于 macOS 的串行 `DispatchQueue`），用注册表代替 `UserDefaults`，用 Win32 托盘 + WinUI 3 无边框窗口代替 `MenuBarExtra`。

## 许可

[MIT](LICENSE)。内嵌的 `MtkDirectTool.jar` 来自 [Mimonitor_Toolbox](https://github.com/YiHoooong/Mimonitor_Toolbox)（MIT）。
