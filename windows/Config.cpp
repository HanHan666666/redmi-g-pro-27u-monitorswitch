#include "pch.h"

#include "Config.h"
#include "Util.h"

namespace
{
    constexpr wchar_t kRegistryPath[] = L"Software\\Wuhan\\MonitorSwitch";
    constexpr wchar_t kValueName[] = L"DeviceAddress";
    std::optional<std::wstring> ReadString(wchar_t const* name)
    {
        wchar_t buffer[1024]{};
        DWORD size = sizeof(buffer);
        if (RegGetValueW(HKEY_CURRENT_USER, kRegistryPath, name, RRF_RT_REG_SZ, nullptr, buffer, &size) != ERROR_SUCCESS)
            return std::nullopt;
        std::wstring value(buffer, size / sizeof(wchar_t));
        while (!value.empty() && value.back() == L'\0') value.pop_back();
        if (value.empty()) return std::nullopt;
        return value;
    }

    bool WriteString(wchar_t const* name, std::optional<std::wstring> const& value)
    {
        if (value)
            return RegSetKeyValueW(HKEY_CURRENT_USER, kRegistryPath, name, REG_SZ, value->c_str(),
                static_cast<DWORD>((value->size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
        auto status = RegDeleteKeyValueW(HKEY_CURRENT_USER, kRegistryPath, name);
        return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND;
    }
}

std::optional<std::wstring> Config::DeviceAddress() { return ReadString(kValueName); }
bool Config::SetDeviceAddress(std::optional<std::wstring> const& address) { return WriteString(kValueName, address); }

Config::ConnectionMode Config::Mode()
{
    auto mode = ReadString(L"ConnectionMode");
    if (mode == L"bluetooth") return ConnectionMode::Bluetooth;
    if (mode == L"adb") return ConnectionMode::Adb;
    return DeviceAddress() ? ConnectionMode::Adb : ConnectionMode::Bluetooth;
}

bool Config::HasSavedMode()
{
    auto mode = ReadString(L"ConnectionMode");
    return mode == L"bluetooth" || mode == L"adb";
}

bool Config::SetMode(ConnectionMode mode)
{
    return WriteString(L"ConnectionMode", mode == ConnectionMode::Bluetooth ? L"bluetooth" : L"adb");
}

std::wstring Config::BleToken() { return ReadString(L"BleToken").value_or(L"MonitorSwitchBLE"); }
bool Config::SetBleToken(std::wstring const& token) { return WriteString(L"BleToken", token); }

std::optional<Config::BlePeer> Config::RememberedBlePeer()
{
    uint64_t value{};
    DWORD size = sizeof(value);
    if (RegGetValueW(HKEY_CURRENT_USER, kRegistryPath, L"BlePeer", RRF_RT_REG_QWORD, nullptr, &value, &size) != ERROR_SUCCESS)
        return std::nullopt;
    constexpr uint64_t addressMask = (uint64_t{ 1 } << 48) - 1;
    if ((value >> 48) > 2 || !(value & addressMask)) return std::nullopt;
    return BlePeer{ value & addressMask, static_cast<int>(value >> 48) };
}

void Config::RememberBlePeer(BlePeer peer)
{
    auto current = RememberedBlePeer();
    if (current && current->address == peer.address && current->type == peer.type) return;
    uint64_t value = peer.address | (static_cast<uint64_t>(peer.type) << 48);
    RegSetKeyValueW(HKEY_CURRENT_USER, kRegistryPath, L"BlePeer", REG_QWORD, &value, sizeof(value));
}

std::optional<std::wstring> Config::Normalize(std::wstring const& raw)
{
    auto address = Util::Trim(raw);
    // 此设备使用 IPv4 网络 ADB；整串检查，避免粘贴的垃圾字符被静默忽略。
    auto colon = address.find(L':');
    auto host = address.substr(0, colon);
    auto portText = colon == std::wstring::npos ? L"5555" : address.substr(colon + 1);
    auto digits = [](std::wstring const& text) {
        return !text.empty() && text.find_first_not_of(L"0123456789") == std::wstring::npos;
    };
    if (!digits(portText) || portText.size() > 5) return std::nullopt;
    auto port = Util::ParseInt(portText);
    if (!port || *port < 1 || *port > 65535) return std::nullopt;

    size_t begin = 0;
    std::wstring normalized;
    for (int octet = 0; octet < 4; ++octet)
    {
        auto end = host.find(L'.', begin);
        if ((octet < 3) != (end != std::wstring::npos)) return std::nullopt;
        auto part = host.substr(begin, end == std::wstring::npos ? end : end - begin);
        if (!digits(part) || part.size() > 3) return std::nullopt;
        auto value = Util::ParseInt(part);
        if (!value || *value > 255) return std::nullopt;
        if (octet != 0) normalized += L'.';
        normalized += std::to_wstring(*value);
        begin = end + 1;
    }
    return normalized + L":" + std::to_wstring(*port);
}

std::optional<bool> Config::CaptureVolumeKeys()
{
    DWORD value = 0, size = sizeof(value);
    auto status = RegGetValueW(HKEY_CURRENT_USER, kRegistryPath, L"CaptureVolumeKeys",
        RRF_RT_REG_DWORD, nullptr, &value, &size);
    if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return false;
    if (status != ERROR_SUCCESS) return std::nullopt;
    return value != 0;
}

bool Config::SetCaptureVolumeKeys(bool enabled)
{
    HKEY key = nullptr;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, kRegistryPath, 0, nullptr, 0,
        KEY_SET_VALUE, nullptr, &key, nullptr) != ERROR_SUCCESS) return false;
    DWORD value = enabled ? 1 : 0;
    auto status = RegSetValueExW(key, L"CaptureVolumeKeys", 0, REG_DWORD,
        reinterpret_cast<BYTE const*>(&value), sizeof(value));
    RegCloseKey(key);
    return status == ERROR_SUCCESS;
}
