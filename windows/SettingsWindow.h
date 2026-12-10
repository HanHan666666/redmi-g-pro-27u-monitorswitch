#pragma once

#include <functional>
#include <winrt/Microsoft.UI.Windowing.h>
#include <winrt/Microsoft.UI.Xaml.Controls.h>
#include "TrayProtocol.h"

// 原生 WinUI 3 TextBox 提供系统编辑、输入法及辅助功能行为。
class SettingsWindow
{
public:
    SettingsWindow();
    ~SettingsWindow() = default;
    SettingsWindow(SettingsWindow const&) = delete;
    SettingsWindow& operator=(SettingsWindow const&) = delete;
    void Show();
    void Hide();
    void ApplyState(TrayProtocol::Snapshot const& state);
    std::function<void()> OnSaved;
    std::function<bool(bool)> OnCaptureChanged;

    bool IsVisible() const { return IsWindowVisible(m_hwnd) != FALSE; }
private:
    void BuildUi();
    void Save(bool close = true);
    void ChangeMode();
    void FocusConnection();
    void ClearError();
    void ResizeToContent();
    void CenterOnScreen();
    void ApplyTheme();
    void SyncStartupSwitch();
    void ChangeStartup();
    void SyncVolumeKeySwitch();
    void ChangeVolumeKeys();
    winrt::Microsoft::UI::Xaml::Window m_window{ nullptr };
    winrt::Microsoft::UI::Windowing::AppWindow m_appWindow{ nullptr };
    HWND m_hwnd{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::Grid m_root{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::TextBox m_addressField{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::PasswordBox m_tokenField{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::ComboBox m_mode{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::StackPanel m_adbSection{ nullptr }, m_bleSection{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::TextBlock m_bleDetail{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::Button m_save{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::InfoBar m_errorInfo{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::ToggleSwitch m_startupSwitch{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::InfoBar m_startupError{ nullptr };
    bool m_syncingStartup{ false };
    winrt::Microsoft::UI::Xaml::Controls::ToggleSwitch m_volumeKeySwitch{ nullptr };
    winrt::Microsoft::UI::Xaml::Controls::InfoBar m_volumeKeyError{ nullptr };
    bool m_syncingVolumeKeys{ false };
};
