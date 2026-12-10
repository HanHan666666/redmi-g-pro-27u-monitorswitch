#pragma once

#include <memory>

#include <winrt/Microsoft.UI.Dispatching.h>
#include <winrt/Microsoft.UI.Xaml.h>
#include <winrt/Microsoft.UI.Xaml.Markup.h>
#include <winrt/Microsoft.UI.Xaml.XamlTypeInfo.h>

#include "MainWindow.h"
#include "SettingsWindow.h"
#include "VolumeHud.h"
#include "TrayProtocol.h"

class App : public winrt::Microsoft::UI::Xaml::ApplicationT<App, winrt::Microsoft::UI::Xaml::Markup::IXamlMetadataProvider>
{
public:
    explicit App(HWND tray);

    winrt::Microsoft::UI::Xaml::Markup::IXamlType GetXamlType(winrt::Windows::UI::Xaml::Interop::TypeName const& type);
    winrt::Microsoft::UI::Xaml::Markup::IXamlType GetXamlType(winrt::hstring const& name);
    winrt::com_array<winrt::Microsoft::UI::Xaml::Markup::XmlnsDefinition> GetXmlnsDefinitions();

    void OnLaunched(winrt::Microsoft::UI::Xaml::LaunchActivatedEventArgs const&);

private:
    winrt::Microsoft::UI::Xaml::XamlTypeInfo::XamlControlsXamlMetaDataProvider m_metadataProvider;
    static LRESULT CALLBACK MessageProc(HWND, UINT, WPARAM, LPARAM);
    LRESULT Request(UINT message, LPARAM value = 0);
    void Show(TrayProtocol::View view);
    void CheckLifetime();

    HWND m_tray{};
    HWND m_endpoint{};
    UINT_PTR m_serial{};
    ULONGLONG m_hiddenSince{};
    bool m_updateQueued{};
    TrayProtocol::Snapshot m_state;
    std::unique_ptr<MainWindow> m_panel;
    std::unique_ptr<SettingsWindow> m_settings;
    std::unique_ptr<VolumeHud> m_hud;
    bool m_hudPreview{};
    winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer m_lifetime{ nullptr };
};
