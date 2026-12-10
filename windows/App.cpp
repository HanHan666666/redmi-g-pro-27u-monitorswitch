#include "pch.h"
#include "App.h"
#include "Log.h"
#include "TrayIcon.h"

using namespace winrt;
using namespace winrt::Microsoft::UI::Dispatching;
using namespace winrt::Microsoft::UI::Xaml;
using namespace TrayProtocol;

App::App(HWND tray) : m_tray(tray)
{
    UnhandledException([](IInspectable const&, UnhandledExceptionEventArgs const& args) {
        // 这段代码运行在 XAML 的异常处理路径上，任何一次失败的 ABI 调用都会
        // 直接带走整个进程，所以整体包一层 try/catch，只记录最必要的信息。
        try
        {
            wchar_t code[16]{};
            swprintf_s(code, L"%08X", static_cast<uint32_t>(static_cast<int32_t>(args.Exception())));
            Log::Line(std::wstring(L"UnhandledException hr=0x") + code);

            BSTR description = nullptr;
            BSTR restricted = nullptr;
            BSTR capability = nullptr;
            IRestrictedErrorInfo* raw = nullptr;
            HRESULT inner = S_OK;
            if (SUCCEEDED(GetRestrictedErrorInfo(&raw)) && raw != nullptr &&
                SUCCEEDED(raw->GetErrorDetails(&description, &inner, &restricted, &capability)) &&
                description != nullptr)
            {
                Log::Line(std::wstring(L"UnhandledException detail=") + description);
            }
            SysFreeString(description);
            SysFreeString(restricted);
            SysFreeString(capability);
            if (raw != nullptr)
            {
                raw->Release();
            }

            // 尽量让当前界面继续运行。托盘与设备控制由另一进程维护。
            args.Handled(true);
        }
        catch (...)
        {
            Log::Line(L"UnhandledException handler threw");
        }
    });
}

winrt::Microsoft::UI::Xaml::Markup::IXamlType App::GetXamlType(winrt::Windows::UI::Xaml::Interop::TypeName const& type)
{
    return m_metadataProvider.GetXamlType(type);
}

winrt::Microsoft::UI::Xaml::Markup::IXamlType App::GetXamlType(winrt::hstring const& name)
{
    return m_metadataProvider.GetXamlType(name);
}

winrt::com_array<winrt::Microsoft::UI::Xaml::Markup::XmlnsDefinition> App::GetXmlnsDefinitions()
{
    return m_metadataProvider.GetXmlnsDefinitions();
}

void App::OnLaunched(LaunchActivatedEventArgs const&)
{
    WNDCLASSW wc{};
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"MonitorSwitchUiMessages";
    wc.lpfnWndProc = &App::MessageProc;
    if (!RegisterClassW(&wc)) throw_last_error();
    m_endpoint = CreateWindowExW(0, wc.lpszClassName, nullptr, 0, 0, 0, 0, 0,
        HWND_MESSAGE, nullptr, wc.hInstance, nullptr);
    if (!m_endpoint) throw_last_error();
    SetWindowLongPtrW(m_endpoint, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
    Resources().MergedDictionaries().Append(Controls::XamlControlsResources());
    m_lifetime = DispatcherQueue::GetForCurrentThread().CreateTimer();
    m_lifetime.Interval(std::chrono::milliseconds(500));
    m_lifetime.Tick([this](auto const&, auto const&) { CheckLifetime(); });
    if (!Request(Ready))
    {
        TerminateProcess(GetCurrentProcess(), ERROR_CANCELLED);
        return;
    }
    m_lifetime.Start();
}

LRESULT App::Request(UINT message, LPARAM value)
{
    DWORD_PTR result{};
    if (!SendMessageTimeoutW(m_tray, message, reinterpret_cast<WPARAM>(m_endpoint), value,
        SMTO_ABORTIFHUNG, 1000, &result)) return 0;
    return static_cast<LRESULT>(result);
}

LRESULT CALLBACK App::MessageProc(HWND hwnd, UINT message, WPARAM w, LPARAM l)
{
    auto self = reinterpret_cast<App*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (!self) return DefWindowProcW(hwnd, message, w, l);
    if (message == WM_COPYDATA)
    {
        auto data = reinterpret_cast<COPYDATASTRUCT const*>(l);
        if (reinterpret_cast<HWND>(w) != self->m_tray || !data || data->dwData != SnapshotId ||
            data->cbData != sizeof(Snapshot) || !data->lpData) return FALSE;
        memcpy(&self->m_state, data->lpData, sizeof(Snapshot));
        if (!self->m_updateQueued) self->m_updateQueued = PostMessageW(hwnd, StateChanged, 0, 0) != FALSE;
        return TRUE;
    }
    try
    {
        if (message == Present)
        {
            self->m_serial = static_cast<UINT_PTR>(l);
            self->m_hiddenSince = 0;
            self->Show(static_cast<View>(w));
            return 0;
        }
        if (message == StateChanged)
        {
            self->m_updateQueued = false;
            if (self->m_panel && self->m_panel->IsVisible()) self->m_panel->ApplyState();
            if (self->m_settings && self->m_settings->IsVisible()) self->m_settings->ApplyState(self->m_state);
            if (self->m_state.bluetooth && self->m_state.online && self->m_hud && !self->m_hudPreview && self->m_hud->IsVisible())
                self->m_hud->Update(self->m_state.volume, self->m_state.maximum, self->m_state.muted);
            return 0;
        }
    }
    catch (hresult_error const& error) { Log::Line(L"WinUI window error: " + std::wstring(error.message())); }
    return DefWindowProcW(hwnd, message, w, l);
}

void App::Show(View view)
{
    switch (view)
    {
    case View::Panel:
    case View::TogglePanel:
        if (!m_panel)
        {
            m_panel = std::make_unique<MainWindow>(m_state, [this](Command cmd, int value) {
                PostMessageW(m_tray, UINT(cmd), reinterpret_cast<WPARAM>(m_endpoint), value);
            });
            m_panel->SetTrayRectProvider([this](RECT& rect) { return TrayIcon::GetIconRect(m_tray, rect); });
            m_panel->OnOpenSettings = [this] { Show(View::Settings); };
            m_panel->OnExit = [this] { Request(UINT(Command::Exit)); };
            Log::Line(L"panel created");
        }
        if (view == View::Panel) m_panel->ShowPanel();
        else m_panel->TogglePanel();
        break;
    case View::Settings:
        if (!m_settings)
        {
            m_settings = std::make_unique<SettingsWindow>();
            m_settings->OnCaptureChanged = [this](bool enabled) { return Request(UINT(Command::SetCapture), enabled) != 0; };
            m_settings->OnSaved = [this] { Request(UINT(Command::DeviceChanged)); };
        }
        m_settings->ApplyState(m_state);
        m_settings->Show();
        break;
    case View::Hud:
    case View::PreviewHud:
        if (!m_hud) m_hud = std::make_unique<VolumeHud>();
        m_hudPreview = view == View::PreviewHud;
        if (view == View::PreviewHud)
        {
            m_hud->Show(37, 100, false);
            Log::Line(L"volume HUD preview created");
        }
        else m_hud->Show(m_state.volume, m_state.maximum, m_state.muted);
        break;
    }
}

void App::CheckLifetime()
{
    if (!m_serial || (m_panel && m_panel->IsVisible()) || (m_settings && m_settings->IsVisible()) ||
        (m_hud && m_hud->IsVisible()))
    {
        m_hiddenSince = 0;
        return;
    }
    // Allow back-to-back presses and pending slider commits to reuse this UI.
    auto now = GetTickCount64();
    if (!m_hiddenSince) m_hiddenSince = now;
    // Queue retirement behind any slider/device commands posted by this UI.
    if (now - m_hiddenSince >= 1000)
        PostMessageW(m_tray, Retire, reinterpret_cast<WPARAM>(m_endpoint), static_cast<LPARAM>(m_serial));
}
