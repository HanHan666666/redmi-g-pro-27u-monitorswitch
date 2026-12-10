# MonitorSwitch for Windows

Redmi 显示器 G Pro 27U 的 Windows 托盘控制工具：通过蓝牙 BLE 或无线 ADB 切换信号源、调节背光和音量。蓝牙模式复用 macOS 版的显示器端 APK，显示器可以关闭 Wi-Fi。

这是 macOS 版的原生复刻，使用 **C++ / C++/WinRT + WinUI 3**，以桌面右下角托盘图标 + 弹出面板的形式运行。

## 功能对照

| 功能 | macOS 版 | Windows 版 |
|---|---|---|
| 托盘 / 菜单栏图标状态 | ✅ | ✅ 动态绘制，随任务栏明暗反色 |
| 弹出面板 | MenuBarExtra(.window) | WinUI 3 无边框窗口，贴托盘图标弹出 |
| 信号源切换 + 当前源打勾 | ✅ | ✅ |
| 背光 1–100（寄存器 → 广播 → 记账） | ✅ | ✅ |
| 音量 0–100（VolDirectTool 直写 + keyevent 回退） | ✅ | ✅ |
| 静音 | ✅ | ✅ |
| 接管键盘音量键 | 设置中开启 | ✅ 离线回退系统、Alt 临时调系统、连按加速和音量浮层 |
| 蓝牙离线控制、Token 鉴权、自动重连 | ✅ | ✅ |
| 无线 ADB 10 秒轮询与自动重连 | ✅ | ✅ |
| 首次连接部署 jar + 读寄存器校准背光 | ✅ | ✅ |
| ADB 地址设置（自动补 `:5555`） | ✅ | ✅ |
| 配置存储 | UserDefaults | `HKCU\Software\Wuhan\MonitorSwitch` |
| 单实例 | 系统保证 | 命名互斥量 + 托盘窗口消息 |
| 开机自启 | — | 设置中开启，登录后自动驻留托盘 |
| 托盘右键菜单 | — | 打开面板 / 刷新 / 设置… / 退出 |

## 要求

- Windows 10 1809（17763）或更高 / Windows 11，x64
- 蓝牙模式：电脑有支持 BLE 的适配器，显示器安装 `MonitorSwitchBLE-*.apk`，无需安装 adb。
- 无线 ADB 模式：显示器开启网络 ADB 调试，电脑与显示器在同一局域网，电脑安装 Android platform-tools。

## 下载安装

从 [GitHub Releases](https://github.com/HanHan666666/redmi-g-pro-27u-monitorswitch/releases) 下载 `MonitorSwitch-*-Windows-x64-Setup.exe`，按向导安装即可。程序安装到当前用户的 `%LOCALAPPDATA%\Programs\MonitorSwitch`，无需管理员权限；可通过开始菜单打开，在 Windows「已安装的应用」中卸载。

便携版为 `MonitorSwitch-*-Windows-x64.zip`，解压后运行 `MonitorSwitch.exe`。安装包和便携包均附带 Windows App SDK 与 Visual C++ 运行库。

升级或卸载前，请从托盘右键菜单退出 MonitorSwitch。卸载保留显示器地址配置，重新安装后可继续使用。

## 从源码构建

需要 Visual Studio 2022（「使用 C++ 的桌面开发」工作负载）+ Windows 11 SDK 10.0.22621。首次构建会从 nuget.org 还原 Windows App SDK 1.8（约 300 MB，仅一次）。

```powershell
cd windows
.\build.ps1                    # Release x64
.\build.ps1 -Configuration Debug
```

产物在 `windows\build\<Configuration>\`，包含 Windows App SDK 运行时。用于分发时请运行打包脚本，以一并附带 Visual C++ 运行库。

安装 [Inno Setup 6.3+](https://jrsoftware.org/isdl.php)，使用 PowerShell 7 打包：

```powershell
.\package.ps1                    # 读取 VERSION.txt 中的版本号
.\package.ps1 -Version 1.1.0
```

`windows\dist\` 会生成安装程序、便携 ZIP 和 SHA-256 校验文件。`-IsccPath` 可指定 `ISCC.exe` 的路径。

## 自动打包与发布

`.github/workflows/release-windows.yml` 在推送 `main`、Windows 相关 PR、手动运行时自动构建并上传安装包。非标签构建的包版本带 `-dev.<run number>`。流程会实际测试安装、覆盖安装与卸载，并检查面板、设置与音量浮层全部关闭后 WinUI 进程是否退出、托盘的私有工作集是否低于 10 MiB。

发布 Windows 版本时推送标签：

```powershell
git tag windows-v1.4.0
git push origin windows-v1.4.0
```

构建与安装测试通过后，安装包、便携包和校验文件会自动出现在 GitHub Releases。后续版本更新 `VERSION.txt`，并使用新的标签；无需修改工作流。

应用图标：

```powershell
python tools\make_icon.py      # 生成 Assets\AppIcon.ico（仓库已包含，改图标时才需要）
```

## 使用

1. 左键托盘图标打开面板；右键可直接进入「设置」。没有配置过的新用户默认选择蓝牙，已有 ADB 地址的用户继续使用 ADB，直到手动切换。
2. **蓝牙**：在显示器上安装并打开 [Releases](https://github.com/HanHan666666/redmi-g-pro-27u-monitorswitch/releases) 中的 `MonitorSwitchBLE-*.apk`，允许蓝牙权限。在 Windows 打开系统蓝牙，在 MonitorSwitch 设置中选择「蓝牙」，输入 APK 显示的 Token 并保存，或点击「重连」并查看状态。连接成功后可关闭显示器 Wi-Fi。
3. **无线 ADB**：显示器开启「网络 ADB 调试」。设置中选择「无线 ADB」，填入显示器 IP（端口默认 `5555`），首次连接时在显示器上授权。
4. 「开机自启」与「接管键盘音量键」开关立即生效。显示器在线且音量已读回时，音量±和静音键控制显示器；离线或按住 Alt 时控制系统。连按 / 长按会加速，并在停手 350ms 后合并发送最终音量。

## 实现说明

- **Adb.cpp**：`CreateProcessW` + `CREATE_NO_WINDOW` + stdout/stderr 双管道并发读取（避免 64KB 管道写满死锁）+ 超时强杀；所有设备 I/O 用互斥量串行化，等价于 macOS 版的串行 `DispatchQueue`。`tvServiceRun` 保留 `${IFS}` 字面量编码约定。
- **Device.cpp**：Mtk（寄存器背光）与 VolDirect（音量直写）通道与 macOS 版逐条对齐；jar 从 exe 同目录（或 `Assets\` 子目录）push 到设备。
- **AppState.cpp** 在托盘线程管理设备状态。后台 ADB 工作通过 Win32 消息队列回传结果。调节音量或背光后暂时忽略设备返回的旧值，避免滑块跳回。
- **BleClient.cpp** 使用 Windows BLE API 扫描、连接并订阅同一个显示器端 GATT 服务。托盘进程持有连接，一次只发送一条命令，并用显示器回复校准状态；显示器断线后优先尝试上次的地址，再扫描并退避重试。
- **TrayIcon.cpp**：`Shell_NotifyIcon` + 隐藏消息窗口；图标用 GDI+ 以 32bpp ARGB 绘制（display / display-slash / ? / !），响应 `TaskbarCreated` 与主题切换。
- **MainWindow**：`OverlappedPresenter` 去边框/标题栏、置顶、不进 Alt+Tab；Win11 用 `DWMWA_WINDOW_CORNER_PREFERENCE` 圆角，Win10 用 `SetWindowRgn` 兜底；面板位置由 `Shell_NotifyIconGetRect` 计算，点击别处（窗口失活）自动收起。
- **App**：纯 C++ 界面通过 `IXamlMetadataProvider` 转交 WinUI 控件元数据，并合并 `XamlControlsResources`，使用系统 Fluent 控件模板。
- **SettingsWindow**：原生 WinUI 3 `TextBox` + `InfoBar` + 强调按钮，支持选择、复制粘贴、输入法、回车保存 / Esc 取消；校验 IPv4 地址和端口，保存失败时就地提示。
- **VolumeKeys / VolumeKeyPolicy**：专用消息线程通过 `WH_KEYBOARD_LL` 拦截音量±和静音键，钩子中只分类并投递动作；其他按键全部放行。纯状态机配对按下/松开，防止在线状态或修饰键变化时路由混乱，长按静音只触发一次。
- **VolumeSyncQueue**：滑块、音量键和静音共用单个写入线程；350ms 尾次合并、三轮延迟校验后才回退 keyevent，旧目标的校验可中断，旧结果不会覆盖新目标。
- **VolumeHud**：首次调节音量时才创建的 WinUI 3 浮层，标明正在控制的显示器，采用原生 Slider、系统强调色、Fluent 音量图标和 DWM 圆角阴影。独立 Base Acrylic 控制器保持不抢焦点时的亚克力材质；关闭透明效果或高对比度模式由系统回退。浮层位于当前屏幕底部，不激活、不拦截鼠标，1.4 秒后隐藏。
- **Startup**：原生 `ToggleSwitch` 管理当前用户 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` 中的 `MonitorSwitch` 启动项，路径带引号；读取失败时禁用开关，写入失败时恢复原状态。安装升级保留启动偏好，卸载仅移除指向当前安装目录的启动项。
- **布局**：托盘面板采用快捷设置式信号源磁贴；背光与音量滑块对齐，左侧扬声器按钮用于静音。窗口按客户区测量和缩放，避免底栏被非客户区边框裁切。
- **窗口边缘与位置**：整个面板使用客户区绘制，Windows 11 的圆角和阴影由 DWM 统一处理。打开时按托盘所在屏幕的任务栏边缘定位，并固定本次显示的锚点；展开或收起隐藏图标抽屉、轮询刷新、操作滑块都不会让面板跟随图标跳动。
- **背景材质**：面板与设置窗口使用系统 `DesktopAcrylicBackdrop`；内容背景透明，保留系统亚克力的模糊、透色和噪点，面板底栏仅增加轻微分层。材质深浅与关闭透明效果时的纯色回退由系统管理。
- **常驻开销**：托盘、轮询和键盘监听在 Win32 消息循环中运行。打开面板、设置或音量提示时，托盘按需启动 WinUI 界面进程。所有窗口隐藏约 1–2 秒后，托盘回收该进程，释放 XAML、亚克力与图形资源。设备命令和轮询继续由托盘进程处理。
