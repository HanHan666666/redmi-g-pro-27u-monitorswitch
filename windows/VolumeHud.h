#pragma once
#include <winrt/Microsoft.UI.Dispatching.h>
#include <winrt/Microsoft.UI.Windowing.h>
#include <winrt/Microsoft.UI.Xaml.Controls.h>
#include <winrt/Microsoft.UI.Composition.SystemBackdrops.h>

// 延迟创建，不激活、不拦截鼠标的 Windows 风格音量浮层。
class VolumeHud
{
public:
    VolumeHud();
    ~VolumeHud();
    void Show(int volume, int maximum, bool muted);
    void Update(int volume, int maximum, bool muted);
    bool IsVisible() const { return IsWindowVisible(m_hwnd) != FALSE; }
private:
    static LRESULT CALLBACK FrameProc(HWND, UINT, WPARAM, LPARAM, UINT_PTR, DWORD_PTR);
    winrt::Microsoft::UI::Xaml::Window m_window{ nullptr };
    winrt::Microsoft::UI::Windowing::AppWindow m_appWindow{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::FontIcon m_icon{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::TextBlock m_value{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::Slider m_slider{ nullptr };
    winrt::Microsoft::UI::Composition::SystemBackdrops::DesktopAcrylicController m_backdrop{ nullptr };
    winrt::Microsoft::UI::Composition::SystemBackdrops::SystemBackdropConfiguration m_backdropConfig{ nullptr };
    winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer m_hideTimer{ nullptr };
    HWND m_hwnd{ nullptr };
    bool m_preview{ false };
};
