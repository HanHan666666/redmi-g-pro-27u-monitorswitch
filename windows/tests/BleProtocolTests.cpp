#include <windows.h>
#include <winrt/base.h>
#include "../BleProtocol.h"
#include <iostream>
#include <stdexcept>
#include <utility>

namespace
{
    void Require(bool result, char const* message)
    {
        if (!result) throw std::runtime_error(message);
    }

    void TestCommands()
    {
        using Ble::Command;
        Require(Ble::AuthLine(L"MonitorSwitchBLE") == "AUTH MonitorSwitchBLE\n", "APK default token");
        Require(Ble::AuthLine(std::wstring(113, L'x')).value_or("").size() == 119, "Maximum APK line size");
        Require(!Ble::AuthLine(std::wstring(114, L'x')), "Reject oversized ASCII token");
        Require(Ble::AuthLine(std::wstring(37, L'蓝')).value_or("").size() == 117, "Length is counted in UTF-8 bytes");
        Require(!Ble::AuthLine(std::wstring(38, L'蓝')) && !Ble::AuthLine(L"bad\nSTATE") && !Ble::AuthLine(L""), "Reject malformed tokens");
        Require(Ble::CommandLine(Command::State) == "STATE\n" && Ble::CommandLine(Command::Mute) == "MUTE\n", "Argument-free commands");
        Require(Ble::CommandLine(Command::Source, 29) == "SOURCE 29\n" && !Ble::CommandLine(Command::Source, 25), "APK source IDs");
        Require(Ble::CommandLine(Command::Volume, 0) == "VOLUME 0\n" && !Ble::CommandLine(Command::Volume, 101), "Volume bounds");
        Require(Ble::CommandLine(Command::Backlight, 1) == "BACKLIGHT 1\n" && !Ble::CommandLine(Command::Backlight, 0), "Backlight bounds");
    }

    void TestNotifications()
    {
        using Ble::Command;
        auto feed = [](Ble::LineBuffer& buffer, std::string_view chunk, std::vector<std::string>& lines) {
            return buffer.Append(reinterpret_cast<uint8_t const*>(chunk.data()), chunk.size(), lines);
        };
        Ble::LineBuffer buffer;
        std::vector<std::string> lines;
        Require(feed(buffer, R"({"ok":true,"cmd":"ST)", lines) && lines.empty(), "Wait for the whole notification line");
        std::string rest = R"(ATE","source":24,"volume":0,"volumeMax":100,"muted":false,"backlight":33})";
        rest += "\n{\"ok\":false,\"cmd\":\"AUTH\",\"err\":\"unauthorized\"}\n";
        Require(feed(buffer, rest, lines) && lines.size() == 2, "Split and combined notifications");
        auto state = Ble::Decode(lines[0]);
        auto auth = Ble::Decode(lines[1]);
        Require(state && state->ok && state->command == Command::State && state->source == 24 && state->volume == 0 &&
            state->volumeMax == 100 && state->muted == false && state->backlight == 33, "Decode real state including zero and false");
        Require(auth && !auth->ok && auth->command == Command::Auth, "Decode authentication rejection");
        auto rejected = Ble::Decode(R"({"ok":false,"cmd":"VOLUME","err":"not_applied","volume":6})");
        Require(rejected && rejected->error == Ble::Error::NotApplied && rejected->volume == 6, "Preserve reported state on rejected writes");
        for (auto input : { R"({"ok":true,"cmd":"STATE","source":27})", R"({"ok":true,"cmd":"STATE","volume":0.5})",
            R"({"ok":true,"cmd":"STATE","volumeMax":15})", R"({"ok":true,"cmd":"STATE","muted":0})",
            R"({"ok":false,"cmd":"STATE"})", R"({"ok":true,"cmd":"STATE","err":"err"})", R"({"ok":true,"cmd":"UNKNOWN"})" })
            Require(!Ble::Decode(input), "Reject invalid APK reply");
        lines.clear();
        Require(!feed(buffer, std::string(513, 'x'), lines), "Reject oversized response line");
    }
}

int main()
{
    winrt::init_apartment();
    try { TestCommands(); TestNotifications(); }
    catch (std::exception const& error) { std::cerr << error.what() << '\n'; return 1; }
    winrt::uninit_apartment();
    std::cout << "BLE protocol tests passed\n";
}
