#include "pch.h"
#include "App.h"
#include "Crash.h"
#include "TrayIcon.h"
#include "Log.h"
#include <string_view>

int RunTray();

namespace
{
    void CALLBACK OnTrayExit(PTP_CALLBACK_INSTANCE, void*, PTP_WAIT, TP_WAIT_RESULT)
    {
        TerminateProcess(GetCurrentProcess(), 0);
    }

    void CloseTrayWatch(PTP_WAIT wait)
    {
        SetThreadpoolWait(wait, nullptr, nullptr);
        WaitForThreadpoolWaitCallbacks(wait, TRUE);
        CloseThreadpoolWait(wait);
    }
}

int APIENTRY wWinMain(HINSTANCE, HINSTANCE, LPWSTR arguments, int)
{
    Crash::Install();
    std::wstring_view command(arguments);
    if (command.substr(0, 5) != L"--ui ") return RunTray();

    HWND tray = FindWindowW(kTrayWindowClass, nullptr);
    DWORD pid{};
    if (!tray || !GetWindowThreadProcessId(tray, &pid) || command.substr(5) != std::to_wstring(pid)) return 1;
    winrt::handle parent{ OpenProcess(SYNCHRONIZE, FALSE, pid) };
    if (!parent) return 1;
    // Monitor the tray independently of the XAML message loop, which can hang.
    std::unique_ptr<TP_WAIT, decltype(&CloseTrayWatch)> trayWatch{
        CreateThreadpoolWait(OnTrayExit, nullptr, nullptr), CloseTrayWatch };
    if (!trayWatch)
    {
        Log::Line(L"Unable to watch the tray process: " + std::to_wstring(GetLastError()));
        return 1;
    }
    SetThreadpoolWait(trayWatch.get(), parent.get(), nullptr);

    // The SDK's self-contained initializer loads this module before main.
    // Defer the same registration-free activation until a UI is requested.
    if (!LoadLibraryExW(L"Microsoft.WindowsAppRuntime.dll", nullptr,
        LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32))
    {
        Log::Line(L"Unable to load the WinUI runtime: " + std::to_wstring(GetLastError()));
        return 1;
    }
    winrt::init_apartment(winrt::apartment_type::single_threaded);
    winrt::Microsoft::UI::Xaml::Application::Start([tray](auto&&) { winrt::make<App>(tray); });
    return 0;
}
