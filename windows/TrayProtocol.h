#pragma once

#include <windows.h>
#include "BleProtocol.h"

// The tray is the sole owner of device state. Only fixed-size values cross
// the process boundary. Window handles below identify the current UI session.
namespace TrayProtocol
{
    constexpr UINT Ready = WM_APP + 110;
    constexpr UINT Retire = WM_APP + 111;
    constexpr UINT Present = WM_APP + 112;
    constexpr UINT StateChanged = WM_APP + 113;
    constexpr ULONG_PTR SnapshotId = 1;

    enum class View { TogglePanel, Panel, Settings, Hud, PreviewHud };
    enum class Command : UINT
    {
        Refresh = WM_APP + 120, SwitchSource, BeginVolumeDrag, SetVolume,
        BeginBacklightDrag, SetBacklight, ToggleMute, DeviceChanged, SetCapture, Exit
    };

    struct Snapshot
    {
        int source{ -1 };
        int volume{};
        int maximum{ 100 };
        int backlight{};
        bool online{};
        bool adbMissing{};
        bool configured{};
        bool muted{};
        bool bluetooth{};
        Ble::Status bleStatus{};
        Ble::Error bleError{};
        Ble::Command bleCommand{};
    };
}
