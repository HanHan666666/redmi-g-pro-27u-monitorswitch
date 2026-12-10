#include "pch.h"

#include "AppState.h"
#include "Config.h"
#include "Device.h"
#include "Log.h"
#include "TrayIcon.h"
#include "TrayProtocol.h"
#include "VolumeKeys.h"
#include <commctrl.h>

namespace
{
    using namespace TrayProtocol;
    constexpr UINT RunCallbacks = WM_APP + 140;
    constexpr UINT PublishState = WM_APP + 141;
    constexpr UINT_PTR PollTimer = 1;
    constexpr UINT_PTR FirstRunTimer = 2;
    constexpr UINT_PTR PublishRetryTimer = 3;
    constexpr UINT_PTR UiExitTimer = 4;
    constexpr UINT_PTR BluetoothTimer = 5;
    constexpr ULONGLONG UiStartupTimeoutMs = 15000;


    // Workers can finish during shutdown. The shared queue owns their callbacks
    // until the tray thread drains them or disconnects the window.
    struct CallbackQueue
    {
        std::mutex lock;
        HWND window{};
        std::vector<std::function<void()>> pending;

        void Post(std::function<void()> callback)
        {
            std::lock_guard guard(lock);
            if (!window) return;
            if (pending.empty() && !PostMessageW(window, RunCallbacks, 0, 0)) return;
            pending.push_back(std::move(callback));
        }

        void Drain()
        {
            std::vector<std::function<void()>> batch;
            {
                std::lock_guard guard(lock);
                pending.swap(batch);
            }
            for (auto& callback : batch) callback();
        }

        void Close()
        {
            std::lock_guard guard(lock);
            window = nullptr;
            pending.clear();
        }
    };

    class TrayHost
    {
    public:
        int Run()
        {
            if (!tray.Install([this] { Show(View::TogglePanel); }, [this](int command) {
                switch (command)
                {
                case 1: Show(View::Panel); break;
                case 2: state->Refresh(); break;
                case 3: Show(View::Settings); break;
                case 4: PostQuitMessage(0); break;
                }
            })) return 1;
            if (!SetWindowSubclass(tray.Window(), WindowProc, 1, reinterpret_cast<DWORD_PTR>(this))) return 1;
            callbacks->window = tray.Window();
            state = std::make_shared<AppState>([queue = callbacks](auto callback) { queue->Post(std::move(callback)); });
            state->AddChangeHandler([this] { Changed(); });
            state->OnVolumeKeyFeedback = [this] { Show(View::Hud); };
            state->OnBluetoothDeadlineChanged = [this] { ArmBluetoothTimer(); };
            if (Config::CaptureVolumeKeys().value_or(false) && !SetCapture(true))
                Log::Line(L"Volume key listener could not start");
            SetTimer(tray.Window(), PollTimer, 10000, nullptr);
            if (!Config::DeviceAddress() && !Config::HasSavedMode()) SetTimer(tray.Window(), FirstRunTimer, 800, nullptr);
            state->DeviceChanged();
            Log::Line(L"tray installed");

            if (PreviewEnabled(L"MONITORSWITCH_NO_AUTO_HIDE")) Show(View::Panel);
            if (PreviewEnabled(L"MONITORSWITCH_PREVIEW_SETTINGS")) Show(View::Settings);
            if (PreviewEnabled(L"MONITORSWITCH_PREVIEW_HUD") || PreviewEnabled(L"MONITORSWITCH_PREVIEW_HUD", L'2'))
                Show(View::PreviewHud);

            MSG msg{};
            while (GetMessageW(&msg, nullptr, 0, 0) > 0)
            {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
            keys.Stop();
            state->StopBluetooth();
            callbacks->Close();
            if (child)
            {
                // Only the tray owns device operations. The renderer must not
                // keep the executable in use after the user exits the tray.
                TerminateProcess(child.get(), 0);
                WaitForSingleObject(child.get(), 1000);
            }
            RemoveWindowSubclass(tray.Window(), WindowProc, 1);
            return 0;
        }

    private:
        static bool PreviewEnabled(wchar_t const* name, wchar_t expected = L'1')
        {
            wchar_t value[8]{};
            return GetEnvironmentVariableW(name, value, 8) == 1 && value[0] == expected;
        }

        static LRESULT CALLBACK WindowProc(HWND hwnd, UINT msg, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR data)
        {
            auto& host = *reinterpret_cast<TrayHost*>(data);
            if (msg == RunCallbacks) { host.callbacks->Drain(); return 0; }
            if (msg == WM_CLOSE || (msg == WM_ENDSESSION && w)) { PostQuitMessage(0); return 0; }
            if (msg == PublishState)
            {
                host.publishQueued = false;
                if (!host.endpoint) return 0;
                if (!host.SendSnapshot())
                {
                    SetTimer(hwnd, PublishRetryTimer, 500, nullptr);
                    return 0;
                }
                size_t sent = 0;
                while (sent < host.pendingViews.size() && host.Deliver(host.pendingViews[sent])) ++sent;
                host.pendingViews.erase(host.pendingViews.begin(), host.pendingViews.begin() + sent);
                if (!host.pendingViews.empty()) SetTimer(hwnd, PublishRetryTimer, 500, nullptr);
                return 0;
            }
            if (msg == WM_TIMER && w == UiExitTimer)
            {
                host.CollectUi();
                return 0;
            }
            if (msg == WM_TIMER && w == PollTimer)
            {
                host.CollectUi();
                if (host.child && !host.endpoint && !host.retiring &&
                    GetTickCount64() - host.uiStartedAt >= UiStartupTimeoutMs)
                {
                    Log::Line(L"WinUI process did not signal readiness");
                    host.pendingViews.clear();
                    host.StopUi(ERROR_TIMEOUT);
                }
                host.state->Refresh(true);
                return 0;
            }
            if (msg == WM_TIMER && w == BluetoothTimer)
            {
                KillTimer(hwnd, BluetoothTimer);
                host.state->TickBluetooth();
                return 0;
            }
            if (msg == WM_TIMER && w == FirstRunTimer)
            {
                KillTimer(hwnd, FirstRunTimer);
                if (!Config::DeviceAddress() && !Config::HasSavedMode()) host.Show(View::Settings);
                return 0;
            }
            if (msg == WM_TIMER && w == PublishRetryTimer)
            {
                KillTimer(hwnd, PublishRetryTimer);
                host.QueuePublish();
                return 0;
            }
            HWND sender = reinterpret_cast<HWND>(w);
            if (msg == Ready)
            {
                DWORD pid{};
                GetWindowThreadProcessId(sender, &pid);
                if (!host.child || host.retiring || pid != GetProcessId(host.child.get()) || host.endpoint) return 0;
                host.endpoint = sender;
                // Finish the synchronous handshake before sending any state or views.
                host.QueuePublish();
                return 1;
            }
            if (msg == Retire)
            {
                if (!sender || sender != host.endpoint || !host.pendingViews.empty() ||
                    static_cast<UINT_PTR>(l) != host.serial) return 0;
                return host.StopUi(0);
            }
            if (msg >= UINT(Command::Refresh) && msg <= UINT(Command::Exit))
                return sender && sender == host.endpoint ? host.CommandFromUi(Command(msg), static_cast<int>(l)) : 0;
            return DefSubclassProc(hwnd, msg, w, l);
        }

        LRESULT CommandFromUi(Command command, int value)
        {
            switch (command)
            {
            case Command::Refresh: state->Refresh(); break;
            case Command::SwitchSource:
                for (auto const& source : kSourceItems)
                    if (source.id == value) state->SwitchSource(value);
                break;
            case Command::BeginVolumeDrag: state->BeginVolumeDrag(); break;
            case Command::SetVolume: state->SetVolume(value); break;
            case Command::BeginBacklightDrag: state->BeginBacklightDrag(); break;
            case Command::SetBacklight: state->SetBacklight(value); break;
            case Command::ToggleMute: state->ToggleMute(); break;
            case Command::DeviceChanged: state->DeviceChanged(); break;
            case Command::SetCapture: return SetCapture(value != 0);
            case Command::Exit: PostQuitMessage(0); break;
            }
            return 1;
        }

        bool SetCapture(bool enabled)
        {
            if (enabled && !keys.Start([this, queue = callbacks](VolumeKeyAction action) {
                queue->Post([this, action] { if (capture) state->HandleVolumeKey(action); });
            })) return false;
            capture = enabled;
            keys.SetCapture(enabled && state->CanCaptureVolumeKeys());
            if (!enabled)
            {
                keys.Stop();
                state->ResetVolumeAcceleration();
            }
            return true;
        }

        void Changed()
        {
            keys.SetCapture(capture && state->CanCaptureVolumeKeys());
            TrayVisualState visual = TrayVisualState::NotConfigured;
            std::wstring tooltip = L"MonitorSwitch · 未配置设备地址";
            if (state->Bluetooth())
            {
                auto snapshot = state->Snapshot();
                visual = snapshot.online ? TrayVisualState::Online : TrayVisualState::Offline;
                tooltip = L"MonitorSwitch · " + Ble::Detail(snapshot.bleStatus, snapshot.bleError, snapshot.bleCommand);
                if (snapshot.online) tooltip += L" · 当前: " + state->CurrentSourceName();
            }
            else if (state->AdbMissing())
            {
                visual = TrayVisualState::AdbMissing;
                tooltip = L"MonitorSwitch · 未找到 adb，请安装 platform-tools";
            }
            else if (state->Configured())
            {
                visual = state->Online() ? TrayVisualState::Online : TrayVisualState::Offline;
                tooltip = state->Online() ? L"MonitorSwitch · 已连接 " : L"MonitorSwitch · 未连接 ";
                tooltip += Config::DeviceAddress().value_or(L"");
                if (state->Online()) tooltip += L" · 当前: " + state->CurrentSourceName();
            }
            tray.SetVisualState(visual, tooltip);
            QueuePublish();
        }

        void ArmBluetoothTimer()
        {
            auto due = state->BluetoothDeadline();
            if (due == Ble::Client::Clock::time_point::max()) KillTimer(tray.Window(), BluetoothTimer);
            else
            {
                auto delay = std::chrono::ceil<std::chrono::milliseconds>(due - Ble::Client::Clock::now()).count();
                SetTimer(tray.Window(), BluetoothTimer, static_cast<UINT>(std::max<int64_t>(1, delay)), nullptr);
            }
        }

        void QueuePublish()
        {
            if (endpoint && !publishQueued) publishQueued = PostMessageW(tray.Window(), PublishState, 0, 0) != FALSE;
        }

        bool SendSnapshot()
        {
            auto snapshot = state->Snapshot();
            COPYDATASTRUCT data{ SnapshotId, sizeof(snapshot), &snapshot };
            // The receiving procedure only copies this POD, then posts its XAML
            // update. A stuck renderer must not hold the keyboard or device queue.
            DWORD_PTR result{};
            return SendMessageTimeoutW(endpoint, WM_COPYDATA, reinterpret_cast<WPARAM>(tray.Window()),
                reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG, 150, &result) && result;
        }

        bool StopUi(DWORD exitCode)
        {
            // Retire only after all UI is hidden and the tray has received prior
            // device commands. Reclaim this disposable process without relying
            // on asynchronous XAML, Desktop Acrylic, or TextBox teardown.
            if (!TerminateProcess(child.get(), exitCode) && WaitForSingleObject(child.get(), 0) != WAIT_OBJECT_0)
                return false;
            retiring = true;
            endpoint = nullptr;
            KillTimer(tray.Window(), PublishRetryTimer);
            SetTimer(tray.Window(), UiExitTimer, 50, nullptr);
            return true;
        }

        void CollectUi()
        {
            if (!child || WaitForSingleObject(child.get(), 0) != WAIT_OBJECT_0) return;
            child.close();
            endpoint = nullptr;
            KillTimer(tray.Window(), PublishRetryTimer);
            KillTimer(tray.Window(), UiExitTimer);
            state->CancelDrags();
            if (!retiring) pendingViews.clear(); // Do not replay requests after a crash.
            retiring = false;
            if (!pendingViews.empty() && !StartUi()) pendingViews.clear();
        }

        bool Deliver(View view)
        {
            if (view != View::Hud && view != View::PreviewHud) AllowSetForegroundWindow(GetProcessId(child.get()));
            if (!PostMessageW(endpoint, Present, static_cast<WPARAM>(view), serial + 1)) return false;
            ++serial;
            return true;
        }

        bool StartUi()
        {
            wchar_t path[32768]{};
            auto length = GetModuleFileNameW(nullptr, path, static_cast<DWORD>(std::size(path)));
            if (!length || length >= std::size(path)) return false;
            std::wstring args = L"\"" + std::wstring(path, length) + L"\" --ui " + std::to_wstring(GetCurrentProcessId());
            STARTUPINFOW startup{ sizeof(startup) };
            PROCESS_INFORMATION info{};
            if (!CreateProcessW(path, args.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &startup, &info))
            {
                Log::Line(L"Unable to start WinUI process: " + std::to_wstring(GetLastError()));
                return false;
            }
            CloseHandle(info.hThread);
            child.attach(info.hProcess);
            uiStartedAt = GetTickCount64();
            return true;
        }

        void Show(View view)
        {
            CollectUi();
            if (!child && !StartUi()) return;
            // If the previous renderer is still exiting, CollectUi will start
            // its replacement only once the process handle is signaled.
            if (view != View::Hud || pendingViews.empty() || pendingViews.back() != view)
                pendingViews.push_back(view);
            QueuePublish();
        }

        TrayIcon tray;
        std::shared_ptr<CallbackQueue> callbacks = std::make_shared<CallbackQueue>();
        std::shared_ptr<AppState> state;
        VolumeKeys keys;
        bool capture{};
        winrt::handle child;
        HWND endpoint{};
        UINT_PTR serial{};
        ULONGLONG uiStartedAt{};
        bool publishQueued{};
        bool retiring{};
        std::vector<View> pendingViews;
    };
}

int RunTray()
{
    HANDLE instance = CreateMutexW(nullptr, FALSE, L"Local\\MonitorSwitch.Tray.SingleInstance");
    if (!instance) return 1;
    if (GetLastError() == ERROR_ALREADY_EXISTS)
    {
        HWND window{};
        for (int i = 0; !window && i < 50; ++i)
        {
            window = FindWindowW(kTrayWindowClass, nullptr);
            if (!window) Sleep(20);
        }
        if (window)
        {
            DWORD pid{};
            GetWindowThreadProcessId(window, &pid);
            AllowSetForegroundWindow(pid);
            PostMessageW(window, kTrayShowPanelMessage, 0, 0);
        }
        CloseHandle(instance);
        return window ? 0 : 1;
    }
    int result = TrayHost().Run();
    CloseHandle(instance);
    return result;
}
