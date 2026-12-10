#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace Ble
{
    enum class Status : uint8_t
    {
        Waiting, Unavailable, PoweredOff, PermissionDenied, Scanning, Connecting,
        Authenticating, Ready, Retrying, AuthFailed, InvalidToken
    };
    enum class Error : uint8_t { None, Unfinished, Unsupported, NotApplied, Failed };
    enum class Command : uint8_t { Auth, State, Source, Volume, Mute, Backlight, Ping };

    wchar_t const* StatusText(Status status);
    std::wstring Detail(Status status, Error error, Command command);
    std::optional<std::string> AuthLine(std::wstring_view token);
    std::optional<std::string> CommandLine(Command command, int value = 0);

    struct Response
    {
        bool ok{};
        Command command{};
        Error error{};
        std::optional<int> source, volume, volumeMax, backlight;
        std::optional<bool> muted;
    };
    std::optional<Response> Decode(std::string_view json);

    class LineBuffer
    {
    public:
        // A message can span any number of notifications, and a notification can end several messages.
        bool Append(uint8_t const* bytes, size_t size, std::vector<std::string>& lines);
    private:
        std::string m_pending;
    };
}
