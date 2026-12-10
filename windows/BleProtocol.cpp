#include "BleProtocol.h"
#include <windows.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Data.Json.h>
#include <algorithm>
#include <cmath>

namespace
{
    constexpr std::string_view names[]{ "AUTH", "STATE", "SOURCE", "VOLUME", "MUTE", "BACKLIGHT", "PING" };
    bool IsSource(int value) { return value == 29 || value == 23 || value == 24 || value == 30; }
}

wchar_t const* Ble::StatusText(Status status)
{
    switch (status)
    {
    case Status::Unavailable: return L"蓝牙不可用";
    case Status::PoweredOff: return L"蓝牙已关闭";
    case Status::PermissionDenied: return L"未授权蓝牙访问";
    case Status::Scanning: return L"正在搜索显示器";
    case Status::Connecting: return L"正在连接显示器";
    case Status::Authenticating: return L"正在验证 Token";
    case Status::Ready: return L"蓝牙已连接";
    case Status::Retrying: return L"等待蓝牙重连";
    case Status::AuthFailed: return L"蓝牙 Token 验证失败";
    case Status::InvalidToken: return L"蓝牙 Token 格式无效";
    default: return L"等待蓝牙";
    }
}

std::wstring Ble::Detail(Status status, Error error, Command command)
{
    if (error == Error::Unsupported) return L"显示器不支持此蓝牙操作";
    if (error == Error::Unfinished) return L"蓝牙指令未完成";
    auto name = names[static_cast<size_t>(command)];
    std::wstring wide(name.begin(), name.end());
    if (error == Error::NotApplied) return L"显示器未应用 " + wide;
    if (error == Error::Failed) return L"蓝牙指令失败（" + wide + L"）";
    return StatusText(status);
}

std::optional<std::string> Ble::AuthLine(std::wstring_view token)
{
    if (token.empty() || token.size() > 113) return std::nullopt;
    char bytes[113];
    int length = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, token.data(),
        static_cast<int>(token.size()), bytes, sizeof(bytes), nullptr, nullptr);
    if (!length || std::any_of(bytes, bytes + length, [](unsigned char c) { return c < 32 || c == 127; }))
        return std::nullopt;
    return "AUTH " + std::string(bytes, length) + '\n';
}

std::optional<std::string> Ble::CommandLine(Command command, int value)
{
    if (command == Command::Auth || (command == Command::Source && !IsSource(value)) ||
        (command == Command::Volume && (value < 0 || value > 100)) ||
        (command == Command::Backlight && (value < 1 || value > 100))) return std::nullopt;
    std::string line(names[static_cast<size_t>(command)]);
    if (command == Command::Source || command == Command::Volume || command == Command::Backlight)
        line += ' ' + std::to_string(value);
    return line + '\n';
}

std::optional<Ble::Response> Ble::Decode(std::string_view json)
{
    using namespace winrt::Windows::Data::Json;
    try
    {
        auto object = JsonObject::Parse(winrt::to_hstring(json));
        auto name = winrt::to_string(object.GetNamedString(L"cmd"));
        auto command = std::find(std::begin(names), std::end(names), name);
        if (command == std::end(names)) return std::nullopt;
        Response reply{};
        reply.command = static_cast<Command>(command - std::begin(names));
        reply.ok = object.GetNamedBoolean(L"ok");
        auto field = [&](wchar_t const* key) -> IJsonValue {
            if (!object.HasKey(key)) return nullptr;
            auto value = object.GetNamedValue(key);
            return value.ValueType() == JsonValueType::Null ? nullptr : value;
        };
        auto error = field(L"err");
        if (reply.ok == static_cast<bool>(error)) return std::nullopt;
        if (error)
        {
            auto value = error.GetString();
            if (value.empty()) return std::nullopt;
            reply.error = value == L"unsupported" ? Error::Unsupported :
                value == L"not_applied" ? Error::NotApplied : Error::Failed;
        }
        auto integer = [&](wchar_t const* key, int low, int high) -> std::optional<int> {
            auto value = field(key);
            if (!value) return std::nullopt;
            double number = value.GetNumber();
            if (!std::isfinite(number) || number < low || number > high || std::trunc(number) != number)
                throw winrt::hresult_invalid_argument();
            return static_cast<int>(number);
        };
        reply.source = integer(L"source", 23, 30);
        if (reply.source && !IsSource(*reply.source)) return std::nullopt;
        reply.volume = integer(L"volume", 0, 100);
        reply.volumeMax = integer(L"volumeMax", 100, 100);
        reply.backlight = integer(L"backlight", 1, 100);
        if (auto value = field(L"muted")) reply.muted = value.GetBoolean();
        return reply;
    }
    catch (winrt::hresult_error const&) { return std::nullopt; }
}

bool Ble::LineBuffer::Append(uint8_t const* bytes, size_t size, std::vector<std::string>& lines)
{
    for (size_t i = 0; i < size; ++i)
    {
        if (bytes[i] == '\n') lines.emplace_back(std::exchange(m_pending, {}));
        else if (m_pending.size() < 512) m_pending.push_back(static_cast<char>(bytes[i]));
        else { m_pending.clear(); return false; }
    }
    return true;
}
