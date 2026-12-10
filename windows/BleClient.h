#pragma once

#include "BleProtocol.h"
#include <chrono>
#include <functional>
#include <memory>

namespace Ble
{
    struct Peer
    {
        uint64_t address{};
        int addressType{ 2 }; // Public, Random, or Unspecified (Windows BluetoothAddressType).
        bool operator==(Peer const& other) const { return address == other.address && addressType == other.addressType; }
    };

    // Owned by the tray. Only Windows Bluetooth/WinRT services are activated here.
    // All events and asynchronous completions are marshalled to the tray thread.
    class Client : public std::enable_shared_from_this<Client>
    {
    public:
        using Dispatch = std::function<void(std::function<void()>)>;
        using Completion = std::function<void(std::optional<Response>)>;
        using Clock = std::chrono::steady_clock;
        explicit Client(Dispatch dispatch);
        ~Client();
        void Start(std::wstring_view token, std::optional<Peer> preferred);
        void Stop();
        void Send(Command command, int value, Completion completion);
        void Tick();
        Clock::time_point Deadline() const;
        std::function<void()> OnDeadlineChanged;
        std::function<void(Status)> OnStatus;
        std::function<void(Peer)> OnRemember;
        std::function<void(Response const&)> OnState;

    private:
        struct Impl;
        std::unique_ptr<Impl> m_impl;
    };
}
