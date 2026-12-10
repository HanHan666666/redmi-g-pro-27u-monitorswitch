#include "pch.h"
#include "VolumeHud.h"
#include "UiTheme.h"
#include <commctrl.h>
#include <microsoft.ui.xaml.window.h>

using namespace winrt;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using namespace winrt::Microsoft::UI::Windowing;

VolumeHud::VolumeHud()
{
    m_window = Window();
    m_window.Title(L"显示器音量 · MonitorSwitch");
    check_hresult(m_window.as<IWindowNative>()->get_WindowHandle(&m_hwnd));
    m_appWindow = m_window.AppWindow();
    wchar_t preview[8]{};
    m_preview = GetEnvironmentVariableW(L"MONITORSWITCH_PREVIEW_HUD", preview, 8) > 0 && preview[0] == L'1';
    if (auto presenter = m_appWindow.Presenter().try_as<OverlappedPresenter>())
    {
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsResizable(false);
        presenter.IsMaximizable(false);
        presenter.IsMinimizable(false);
        presenter.IsAlwaysOnTop(true);
    }
    auto style = GetWindowLongPtrW(m_hwnd, GWL_EXSTYLE);
    SetWindowLongPtrW(m_hwnd, GWL_EXSTYLE, (style | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT) & ~WS_EX_APPWINDOW);
    if (m_preview)
        SetWindowLongPtrW(m_hwnd, GWL_EXSTYLE, (style | WS_EX_APPWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT) & ~WS_EX_TOOLWINDOW);
    SetWindowSubclass(m_hwnd, &VolumeHud::FrameProc, 1, 0);
    SetWindowPos(m_hwnd, nullptr, 0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    DWM_WINDOW_CORNER_PREFERENCE corner = DWMWCP_ROUND;
    DwmSetWindowAttribute(m_hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner, sizeof(corner));
    COLORREF borderColor = DWMWA_COLOR_NONE;
    DwmSetWindowAttribute(m_hwnd, DWMWA_BORDER_COLOR, &borderColor, sizeof(borderColor));

    StackPanel root;
    root.Padding({ 20, 0, 20, 0 });
    root.Background(Ui::Brush(Ui::Rgba(0, 0, 0, 0)));
    root.VerticalAlignment(VerticalAlignment::Center);
    root.Spacing(4);

    TextBlock label;
    label.Text(L"G Pro 27U · 显示器音量");
    label.FontSize(12);
    label.FontWeight(winrt::Windows::UI::Text::FontWeights::SemiBold());
    root.Children().Append(label);

    Grid volumeRow;
    volumeRow.ColumnSpacing(16);
    for (auto width : { GridLength{ 24, GridUnitType::Pixel }, GridLength{ 1, GridUnitType::Star }, GridLength{ 28, GridUnitType::Pixel } })
    {
        ColumnDefinition column;
        column.Width(width);
        volumeRow.ColumnDefinitions().Append(column);
    }
    m_icon = FontIcon();
    m_icon.FontSize(22);
    m_icon.FontFamily(Media::FontFamily(L"Segoe Fluent Icons"));
    m_icon.VerticalAlignment(VerticalAlignment::Center);
    volumeRow.Children().Append(m_icon);
    m_slider = Slider();
    m_slider.Minimum(0);
    m_slider.StepFrequency(1);
    m_slider.IsThumbToolTipEnabled(false);
    m_slider.IsTabStop(false);
    m_slider.IsHitTestVisible(false);
    m_slider.VerticalAlignment(VerticalAlignment::Center);
    Automation::AutomationProperties::SetName(m_slider, L"G Pro 27U 显示器音量");
    Grid::SetColumn(m_slider, 1);
    volumeRow.Children().Append(m_slider);
    m_value = TextBlock();
    m_value.FontSize(14);
    m_value.TextAlignment(TextAlignment::Right);
    m_value.VerticalAlignment(VerticalAlignment::Center);
    Grid::SetColumn(m_value, 2);
    volumeRow.Children().Append(m_value);
    root.Children().Append(volumeRow);
    Grid surface;
    surface.Children().Append(root);
    m_window.Content(surface);

    using namespace winrt::Microsoft::UI::Composition::SystemBackdrops;
    if (DesktopAcrylicController::IsSupported())
    {
        m_window.DispatcherQueue().EnsureSystemDispatcherQueue();
        m_backdropConfig = SystemBackdropConfiguration();
        // HUD 永不获取键盘焦点，但仍需要瞬态浮层的亚克力，不能因未激活回退成白底。
        m_backdropConfig.IsInputActive(true);
        m_backdrop = DesktopAcrylicController();
        m_backdrop.Kind(DesktopAcrylicKind::Base);
        m_backdrop.SetSystemBackdropConfiguration(m_backdropConfig);
        m_backdrop.AddSystemBackdropTarget(m_window.as<winrt::Microsoft::UI::Composition::ICompositionSupportsSystemBackdrop>());
    }
    auto theme = [this](Grid const& content) {
        BOOL dark = content.ActualTheme() == ElementTheme::Dark;
        DwmSetWindowAttribute(m_hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
        if (m_backdropConfig)
            m_backdropConfig.Theme(dark ? SystemBackdropTheme::Dark : SystemBackdropTheme::Light);
        if (!m_backdrop)
            content.Background(Application::Current().Resources().Lookup(box_value(L"SolidBackgroundFillColorBaseBrush")).as<Media::Brush>());
    };
    surface.ActualThemeChanged([theme](auto const& sender, auto const&) { theme(sender.template as<Grid>()); });
    theme(surface);
    m_hideTimer = Microsoft::UI::Dispatching::DispatcherQueue::GetForCurrentThread().CreateTimer();
    m_hideTimer.Interval(std::chrono::milliseconds(1400));
    m_hideTimer.IsRepeating(false);
    m_hideTimer.Tick([this](auto const&, auto const&) { m_appWindow.Hide(); });
}

VolumeHud::~VolumeHud()
{
    if (m_hideTimer) m_hideTimer.Stop();
    if (m_backdrop) m_backdrop.Close();
    if (m_hwnd) RemoveWindowSubclass(m_hwnd, &VolumeHud::FrameProc, 1);
}

LRESULT CALLBACK VolumeHud::FrameProc(HWND window, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR)
{
    if (message == WM_NCCALCSIZE) return 0;
    if (message == WM_MOUSEACTIVATE) return MA_NOACTIVATE;
    if (message == WM_NCHITTEST) return HTTRANSPARENT;
    return DefSubclassProc(window, message, wParam, lParam);
}

void VolumeHud::Update(int volume, int maximum, bool muted)
{
    double ratio = static_cast<double>(volume) / std::max(1, maximum);
    m_icon.Glyph(muted || volume == 0 ? L"\uE74F" : ratio < 0.34 ? L"\uE993" : ratio < 0.67 ? L"\uE994" : L"\uE995");
    m_value.Text(hstring(std::to_wstring(muted ? 0 : volume)));
    m_slider.Maximum(std::max(1, maximum));
    m_slider.Value(muted ? 0 : volume);
}

void VolumeHud::Show(int volume, int maximum, bool muted)
{
    Update(volume, maximum, muted);
    HWND foreground = GetForegroundWindow();
    MONITORINFO info{ sizeof(info) };
    if (GetMonitorInfoW(MonitorFromWindow(foreground, MONITOR_DEFAULTTOPRIMARY), &info))
    {
        double scale = static_cast<double>(GetDpiForWindow(m_hwnd)) / 96.0;
        int width = static_cast<int>(304 * scale), height = static_cast<int>(76 * scale);
        int x = info.rcWork.left + (info.rcWork.right - info.rcWork.left - width) / 2;
        int y = info.rcWork.bottom - height - static_cast<int>(24 * scale);
        m_appWindow.MoveAndResize({ x, y, width, height });
    }
    m_appWindow.Show(false);
    SetWindowPos(m_hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
    m_hideTimer.Stop();
    if (!m_preview) m_hideTimer.Start();
}
