#pragma once

#include <optional>
#include <cstdint>
#include <string>

// 设备地址配置。macOS 版本存 UserDefaults，Windows 版存
// HKCU\Software\Wuhan\MonitorSwitch（DeviceAddress），代码里不写死任何地址。
namespace Config
{
    enum class ConnectionMode { Bluetooth, Adb };
    ConnectionMode Mode();
    bool HasSavedMode();
    bool SetMode(ConnectionMode mode);
    std::wstring BleToken();
    bool SetBleToken(std::wstring const& token);
    struct BlePeer { uint64_t address; int type; };
    std::optional<BlePeer> RememberedBlePeer();
    void RememberBlePeer(BlePeer peer);

    std::optional<std::wstring> DeviceAddress();
    bool SetDeviceAddress(std::optional<std::wstring> const& address);
    std::optional<bool> CaptureVolumeKeys();
    bool SetCaptureVolumeKeys(bool enabled);

    // 允许输入裸 IP，自动补 :5555；非法输入返回 nullopt
    std::optional<std::wstring> Normalize(std::wstring const& raw);
}
