#include "pch.h"
#include "SettingsWindow.h"

#include <cmath>
#include <limits>
#include <microsoft.ui.xaml.window.h>

#include "Config.h"
#include "Startup.h"
#include "UiTheme.h"

using namespace winrt;
using namespace winrt::Microsoft::UI::Windowing;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using namespace winrt::Microsoft::UI::Xaml::Input;
using namespace winrt::Microsoft::UI::Xaml::Media;

SettingsWindow::SettingsWindow()
{
    m_window = Window();
    m_window.SystemBackdrop(DesktopAcrylicBackdrop());
    check_hresult(m_window.as<IWindowNative>()->get_WindowHandle(&m_hwnd));
    m_appWindow = m_window.AppWindow();
    m_appWindow.Title(L"设置 · MonitorSwitch");
    if (auto presenter = m_appWindow.Presenter().try_as<OverlappedPresenter>())
    {
        presenter.IsResizable(false);
        presenter.IsMaximizable(false);
        presenter.IsMinimizable(false);
    }
    m_appWindow.Closing([this](auto const&, AppWindowClosingEventArgs const& args) {
        args.Cancel(true);
        Hide();
    });
    BuildUi();
    ApplyTheme();
    m_root.ActualThemeChanged([this](auto const&, auto const&) { ApplyTheme(); });
    m_root.Loaded([this](auto const&, auto const&) {
        ResizeToContent();
        FocusConnection();
        if (auto xamlRoot = m_root.XamlRoot())
        {
            xamlRoot.Changed([this](auto const&, auto const&) { ResizeToContent(); });
        }
    });
}

void SettingsWindow::BuildUi()
{
    m_root = Grid();
    m_root.Padding(Thickness{ 24, 24, 24, 24 });
    auto content = StackPanel();
    content.Spacing(20);
    ScrollViewer scroll;
    scroll.HorizontalScrollBarVisibility(ScrollBarVisibility::Disabled);
    scroll.VerticalScrollBarVisibility(ScrollBarVisibility::Auto);
    scroll.Content(content);
    m_root.Children().Append(scroll);

    auto heading = StackPanel();
    heading.Spacing(8);
    TextBlock title;
    title.Text(L"设置");
    title.FontSize(24);
    title.FontWeight(winrt::Windows::UI::Text::FontWeights::SemiBold());
    heading.Children().Append(title);
    TextBlock description;
    description.Text(L"选择控制 Redmi G Pro 27U 的连接方式。");
    description.FontSize(14);
    description.TextWrapping(TextWrapping::Wrap);
    heading.Children().Append(description);
    content.Children().Append(heading);

    m_mode = ComboBox();
    m_mode.Header(box_value(L"连接方式"));
    m_mode.HorizontalAlignment(HorizontalAlignment::Stretch);
    m_mode.Items().Append(box_value(L"蓝牙"));
    m_mode.Items().Append(box_value(L"无线 ADB"));
    content.Children().Append(m_mode);
    m_adbSection = StackPanel();
    auto inputSection = m_adbSection;
    inputSection.Spacing(8);
    m_addressField = TextBox();
    m_addressField.Header(box_value(L"设备地址"));
    m_addressField.PlaceholderText(L"例如 192.168.1.100:5555");
    m_addressField.MaxLength(64);
    m_addressField.IsSpellCheckEnabled(false);
    m_addressField.IsTextPredictionEnabled(false);
    m_addressField.HorizontalAlignment(HorizontalAlignment::Stretch);
    Automation::AutomationProperties::SetName(m_addressField, L"显示器 ADB 地址");
    m_addressField.TextChanged([this](auto const&, auto const&) { ClearError(); });
    inputSection.Children().Append(m_addressField);
    TextBlock hint;
    hint.Text(L"在显示器上开启网络 ADB 调试，并连接同一局域网。端口默认 5555，首次连接请在显示器上授权。");
    hint.FontSize(12);
    hint.TextWrapping(TextWrapping::Wrap);
    hint.Foreground(Application::Current().Resources().Lookup(box_value(L"TextFillColorSecondaryBrush")).as<Brush>());
    inputSection.Children().Append(hint);
    content.Children().Append(inputSection);

    m_bleSection = StackPanel();
    m_bleSection.Spacing(8);
    m_tokenField = PasswordBox();
    m_tokenField.Header(box_value(L"蓝牙 Token"));
    m_tokenField.PlaceholderText(L"在显示器端应用中查看");
    m_tokenField.MaxLength(113);
    Automation::AutomationProperties::SetName(m_tokenField, L"蓝牙 Token");
    m_tokenField.PasswordChanged([this](auto const&, auto const&) { ClearError(); });
    m_bleSection.Children().Append(m_tokenField);
    TextBlock bleHint;
    bleHint.Text(L"在显示器上安装并打开 MonitorSwitch BLE，允许蓝牙权限。连接成功后，显示器可关闭 Wi-Fi。");
    bleHint.FontSize(12);
    bleHint.TextWrapping(TextWrapping::Wrap);
    bleHint.Foreground(hint.Foreground());
    m_bleSection.Children().Append(bleHint);
    Grid bleStatusRow;
    bleStatusRow.ColumnSpacing(12);
    ColumnDefinition statusColumn, buttonColumn;
    statusColumn.Width(GridLength{ 1, GridUnitType::Star });
    buttonColumn.Width(GridLength{ 0, GridUnitType::Auto });
    bleStatusRow.ColumnDefinitions().Append(statusColumn);
    bleStatusRow.ColumnDefinitions().Append(buttonColumn);
    m_bleDetail = TextBlock();
    m_bleDetail.TextWrapping(TextWrapping::Wrap);
    m_bleDetail.VerticalAlignment(VerticalAlignment::Center);
    m_bleDetail.Foreground(hint.Foreground());
    Automation::AutomationProperties::SetLiveSetting(m_bleDetail, Automation::Peers::AutomationLiveSetting::Polite);
    Button reconnect;
    reconnect.Content(box_value(L"重连"));
    reconnect.Click([this](auto const&, auto const&) { Save(false); });
    Grid::SetColumn(reconnect, 1);
    bleStatusRow.Children().Append(m_bleDetail);
    bleStatusRow.Children().Append(reconnect);
    m_bleSection.Children().Append(bleStatusRow);
    content.Children().Append(m_bleSection);

    m_errorInfo = InfoBar();
    m_errorInfo.Severity(InfoBarSeverity::Error);
    m_errorInfo.IsClosable(false);
    m_errorInfo.Message(L"请输入有效的 IPv4 地址，端口范围为 1–65535。");
    m_errorInfo.IsOpen(false);
    content.Children().Append(m_errorInfo);

    auto startupSection = StackPanel();
    startupSection.Spacing(8);
    m_startupSwitch = ToggleSwitch();
    m_startupSwitch.Header(box_value(L"开机自启"));
    Automation::AutomationProperties::SetName(m_startupSwitch, L"开机自启");
    m_startupSwitch.Toggled([this](auto const&, auto const&) { ChangeStartup(); });
    startupSection.Children().Append(m_startupSwitch);
    TextBlock startupHint;
    startupHint.Text(L"登录 Windows 后自动启动并驻留托盘，切换立即生效。");
    startupHint.FontSize(12);
    startupHint.TextWrapping(TextWrapping::Wrap);
    startupHint.Foreground(Application::Current().Resources().Lookup(box_value(L"TextFillColorSecondaryBrush")).as<Brush>());
    startupSection.Children().Append(startupHint);
    m_startupError = InfoBar();
    m_startupError.Severity(InfoBarSeverity::Error);
    m_startupError.IsClosable(false);
    m_startupError.IsOpen(false);
    startupSection.Children().Append(m_startupError);
    content.Children().Append(startupSection);

    auto volumeKeysSection = StackPanel();
    volumeKeysSection.Spacing(8);
    m_volumeKeySwitch = ToggleSwitch();
    m_volumeKeySwitch.Header(box_value(L"接管键盘音量键"));
    Automation::AutomationProperties::SetName(m_volumeKeySwitch, L"接管键盘音量键");
    m_volumeKeySwitch.Toggled([this](auto const&, auto const&) { ChangeVolumeKeys(); });
    volumeKeysSection.Children().Append(m_volumeKeySwitch);
    TextBlock volumeKeysHint;
    volumeKeysHint.Text(L"在线时用音量±和静音键控制显示器，离线时控制系统。按住 Alt 可临时调节系统音量；慢按 ±1，连按或长按加速至 ±2 / ±5。切换立即生效。");
    volumeKeysHint.FontSize(12);
    volumeKeysHint.TextWrapping(TextWrapping::Wrap);
    volumeKeysHint.Foreground(Application::Current().Resources().Lookup(box_value(L"TextFillColorSecondaryBrush")).as<Brush>());
    volumeKeysSection.Children().Append(volumeKeysHint);
    m_volumeKeyError = InfoBar();
    m_volumeKeyError.Severity(InfoBarSeverity::Error);
    m_volumeKeyError.IsClosable(false);
    m_volumeKeyError.IsOpen(false);
    volumeKeysSection.Children().Append(m_volumeKeyError);
    content.Children().Append(volumeKeysSection);

    auto buttons = StackPanel();
    buttons.Orientation(Orientation::Horizontal);
    buttons.HorizontalAlignment(HorizontalAlignment::Right);
    buttons.Spacing(8);
    Button cancel;
    cancel.Content(box_value(L"关闭"));
    cancel.MinWidth(88);
    cancel.Click([this](auto const&, auto const&) { Hide(); });
    buttons.Children().Append(cancel);
    m_save = Button();
    m_save.MinWidth(88);
    m_save.Style(Application::Current().Resources().Lookup(box_value(L"AccentButtonStyle")).as<Style>());
    m_save.Click([this](auto const&, auto const&) { Save(); });
    buttons.Children().Append(m_save);
    content.Children().Append(buttons);
    m_mode.SelectionChanged([this](auto const&, auto const&) { ChangeMode(); });
    m_mode.SelectedIndex(Config::Mode() == Config::ConnectionMode::Bluetooth ? 0 : 1);

    m_root.KeyDown([this](auto const&, KeyRoutedEventArgs const& args) {
        if (args.Key() == winrt::Windows::System::VirtualKey::Escape)
        {
            Hide();
            args.Handled(true);
        }
        else if (args.Key() == winrt::Windows::System::VirtualKey::Enter &&
            (m_addressField.FocusState() != FocusState::Unfocused || m_tokenField.FocusState() != FocusState::Unfocused))
        {
            Save();
            args.Handled(true);
        }
    });
    m_window.Content(m_root);
}

void SettingsWindow::ApplyTheme()
{
    m_root.Background(Ui::Brush(Ui::Rgba(0, 0, 0, 0)));
    BOOL dark = m_root.ActualTheme() == ElementTheme::Dark;
    DwmSetWindowAttribute(m_hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
}

void SettingsWindow::ClearError()
{
    if (m_errorInfo && m_errorInfo.IsOpen())
    {
        m_errorInfo.IsOpen(false);
        ResizeToContent();
    }
}

void SettingsWindow::ChangeMode()
{
    bool bluetooth = m_mode.SelectedIndex() == 0;
    m_bleSection.Visibility(bluetooth ? Visibility::Visible : Visibility::Collapsed);
    m_adbSection.Visibility(bluetooth ? Visibility::Collapsed : Visibility::Visible);
    m_save.Content(box_value(bluetooth ? L"保存" : L"保存地址"));
    m_errorInfo.IsOpen(false);
    ResizeToContent();
}

void SettingsWindow::ApplyState(TrayProtocol::Snapshot const& state)
{
    auto detail = state.bluetooth ? Ble::Detail(state.bleStatus, state.bleError, state.bleCommand) : L"蓝牙未启用";
    if (m_bleDetail.Text() != detail)
    {
        m_bleDetail.Text(detail);
        if (IsVisible() && m_mode.SelectedIndex() == 0) ResizeToContent();
    }
}

void SettingsWindow::FocusConnection()
{
    if (m_mode.SelectedIndex() == 0) m_tokenField.Focus(FocusState::Programmatic);
    else
    {
        m_addressField.Focus(FocusState::Programmatic);
        m_addressField.SelectAll();
    }
}

void SettingsWindow::Save(bool close)
{
    auto error = [this](wchar_t const* message) {
        m_errorInfo.Message(message);
        m_errorInfo.IsOpen(true);
        ResizeToContent();
    };
    bool bluetooth = m_mode.SelectedIndex() == 0;
    bool saved;
    if (bluetooth)
    {
        std::wstring token(m_tokenField.Password());
        if (!Ble::AuthLine(token)) { error(L"Token 需为 1–113 个 UTF-8 字节，且不能包含控制字符。"); FocusConnection(); return; }
        saved = Config::SetBleToken(token) && Config::SetMode(Config::ConnectionMode::Bluetooth);
    }
    else
    {
        auto address = Config::Normalize(std::wstring(m_addressField.Text()));
        if (!address) { error(L"请输入有效的 IPv4 地址，端口范围为 1–65535。"); FocusConnection(); return; }
        saved = Config::SetDeviceAddress(*address) && Config::SetMode(Config::ConnectionMode::Adb);
    }
    if (!saved)
    {
        error(L"无法保存设置，请稍后重试。");
        return;
    }
    if (OnSaved) OnSaved();
    if (close) Hide();
}

void SettingsWindow::SyncStartupSwitch()
{
    auto enabled = Startup::IsEnabled();
    m_syncingStartup = true;
    m_startupSwitch.IsOn(enabled.value_or(false));
    m_startupSwitch.IsEnabled(enabled.has_value());
    m_syncingStartup = false;
    m_startupError.Message(L"无法读取 Windows 启动项，请检查权限后重新打开设置。");
    m_startupError.IsOpen(!enabled.has_value());
}

void SettingsWindow::ChangeStartup()
{
    if (m_syncingStartup) return;
    bool enabled = m_startupSwitch.IsOn();
    if (Startup::SetEnabled(enabled))
    {
        m_startupError.IsOpen(false);
    }
    else
    {
        m_syncingStartup = true;
        m_startupSwitch.IsOn(!enabled);
        m_syncingStartup = false;
        m_startupError.Message(L"无法更改开机自启设置，请检查启动项权限或应用路径长度后重试。");
        m_startupError.IsOpen(true);
    }
    ResizeToContent();
}

void SettingsWindow::Show()
{
    SyncStartupSwitch();
    SyncVolumeKeySwitch();
    // 重复唤出时保留正在编辑的内容。
    if (!m_appWindow.IsVisible())
    {
        m_addressField.Text(Config::DeviceAddress().value_or(L""));
        m_tokenField.Password(Config::BleToken());
        m_mode.SelectedIndex(Config::Mode() == Config::ConnectionMode::Bluetooth ? 0 : 1);
        m_errorInfo.IsOpen(false);
        ResizeToContent();
        CenterOnScreen();
    }
    m_appWindow.Show();
    m_window.Activate();
    SetForegroundWindow(m_hwnd);
    ResizeToContent();
    FocusConnection();
}

void SettingsWindow::Hide()
{
    m_appWindow.Hide();
}

void SettingsWindow::ResizeToContent()
{
    // 设置客户区大小，避免标题栏或不可见边框挤占内容。
    constexpr float widthDip = 460;
    m_root.Measure({ widthDip, std::numeric_limits<float>::infinity() });
    double scale = static_cast<double>(GetDpiForWindow(m_hwnd)) / 96.0;
    auto height = std::max(300.0f, m_root.DesiredSize().Height);
    MONITORINFO monitor{ sizeof(monitor) };
    if (GetMonitorInfoW(MonitorFromWindow(m_hwnd, MONITOR_DEFAULTTONEAREST), &monitor))
        height = std::min(height, static_cast<float>((monitor.rcWork.bottom - monitor.rcWork.top) / scale - 80));
    m_appWindow.ResizeClient({ static_cast<int>(std::ceil(widthDip * scale)), static_cast<int>(std::ceil(height * scale)) });
}

void SettingsWindow::CenterOnScreen()
{
    POINT cursor{};
    GetCursorPos(&cursor);
    MONITORINFO info{ sizeof(info) };
    if (!GetMonitorInfoW(MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST), &info)) return;
    auto size = m_appWindow.Size();
    int x = info.rcWork.left + (info.rcWork.right - info.rcWork.left - size.Width) / 2;
    int y = info.rcWork.top + (info.rcWork.bottom - info.rcWork.top - size.Height) / 2;
    m_appWindow.Move({ x, y });
}

void SettingsWindow::SyncVolumeKeySwitch()
{
    auto enabled = Config::CaptureVolumeKeys();
    m_syncingVolumeKeys = true;
    m_volumeKeySwitch.IsOn(enabled.value_or(false));
    m_volumeKeySwitch.IsEnabled(enabled.has_value());
    m_syncingVolumeKeys = false;
    bool active = enabled && (!*enabled || (OnCaptureChanged && OnCaptureChanged(true)));
    m_volumeKeyError.Message(enabled ? L"无法启用音量键监听，请关闭开关后重新开启。" : L"无法读取音量键设置，请检查权限后重新打开设置。");
    m_volumeKeyError.IsOpen(!active);
}

void SettingsWindow::ChangeVolumeKeys()
{
    if (m_syncingVolumeKeys) return;
    bool enabled = m_volumeKeySwitch.IsOn();
    bool applied = OnCaptureChanged && OnCaptureChanged(enabled);
    if (applied && Config::SetCaptureVolumeKeys(enabled))
    {
        m_volumeKeyError.IsOpen(false);
    }
    else
    {
        if (applied && OnCaptureChanged) OnCaptureChanged(!enabled);
        m_syncingVolumeKeys = true;
        m_volumeKeySwitch.IsOn(!enabled);
        m_syncingVolumeKeys = false;
        m_volumeKeyError.Message(L"无法保存设置或启用音量键监听，请稍后重试。");
        m_volumeKeyError.IsOpen(true);
    }
    ResizeToContent();
}
