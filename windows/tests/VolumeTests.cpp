#include "../VolumeKeyPolicy.h"
#include "../VolumeSyncQueue.h"
#include "../VolumeKeys.h"
#include <atomic>
#include <condition_variable>
#include <iostream>
#include <mutex>
#include <stdexcept>
#include <vector>

using namespace std::chrono_literals;
namespace
{
    void Require(bool value, char const* message)
    {
        if (!value) throw std::runtime_error(message);
    }
    void TestPolicy()
    {
        VolumeKeyPolicy policy;
        auto down = policy.Decide(VolumeKey::Up, true, false, true);
        Require(down.consume && down.action && !down.action->repeat, "Capture initial media key");
        auto repeat = policy.Decide(VolumeKey::Up, true, false, true);
        Require(repeat.consume && repeat.action && repeat.action->repeat, "Identify held key repeat");
        auto offline = policy.Decide(VolumeKey::Up, true, false, false);
        Require(offline.consume && !offline.action, "Stop actions after disconnect, preserve press routing");
        Require(policy.Decide(VolumeKey::Up, false, false, false).consume, "Consume matching key-up after disconnect");
        Require(!policy.Decide(VolumeKey::Up, true, false, false).consume, "Next press offline goes to system");
        Require(!policy.Decide(VolumeKey::Up, false, false, true).consume, "Pair system key-up after reconnect");
        Require(!policy.Decide(VolumeKey::Down, true, true, true).consume, "Modified media key goes to system");
        Require(!policy.Decide(VolumeKey::Down, true, false, true).consume, "Releasing modifier during hold preserves system route");
        Require(!policy.Decide(VolumeKey::Down, false, false, true).consume, "Pass modified press key-up");
        Require(policy.Decide(VolumeKey::Mute, true, false, true).action.has_value(), "Mute key fires once");
        auto muteRepeat = policy.Decide(VolumeKey::Mute, true, false, true);
        Require(muteRepeat.consume && !muteRepeat.action, "Mute repeat does not toggle repeatedly");
        Require(policy.Decide(VolumeKey::Mute, false, true, false).consume, "Mute key-up paired across changes");
    }
    void TestAcceleration()
    {
        VolumeStepAccelerator accelerator;
        Require(accelerator.Next(1, false, 10) == 1, "Slow first press is one step");
        Require(accelerator.Next(1, false, 10.15) == 2, "Second quick press accelerates to two");
        Require(accelerator.Next(1, false, 10.30) == 5, "Third quick press accelerates to five");
        Require(accelerator.Next(-1, false, 10.40) == 1, "Direction change resets acceleration");
        Require(accelerator.Next(-1, false, 11.00) == 1, "Pause resets acceleration");
        accelerator.Reset();
        Require(accelerator.Next(1, false, 20) == 1, "Reset accelerator");
        Require(accelerator.Next(1, true, 20.50) == 2, "First repeat survives keyboard delay");
        Require(!accelerator.Next(1, true, 20.52), "Throttle high repeat rate");
        Require(accelerator.Next(1, true, 20.61) == 2, "Second accepted repeat");
        Require(accelerator.Next(1, true, 20.72) == 5, "Sustained repeat accelerates");
    }

    void TestHookLifecycle()
    {
        VolumeKeys keys;
        Require(keys.Start([](VolumeKeyAction) {}), "Install native keyboard hook on its message thread");
        Require(keys.Running(), "Hook thread is running");
        Require(keys.Start([](VolumeKeyAction) {}), "Starting an active listener is idempotent");
        keys.SetCapture(false); // Never redirect real keyboard input during automated tests.
        keys.Stop();
        Require(!keys.Running(), "Stop unhooks and joins message thread");
        Require(keys.Start([](VolumeKeyAction) {}), "Restart native keyboard listener");
        keys.Stop();
    }

    struct FakeDevice
    {
        std::mutex mutex;
        std::condition_variable changed;
        std::vector<int> writes;
        int queries{ 0 }, fallbacks{ 0 }, settled{ 0 }, actual{ 20 };
        bool blockFirst{ false }, firstEntered{ false }, releaseFirst{ false };
        bool delayed{ false }, directFails{ false }, unreadable{ false };
        VolumeSyncBackend Backend()
        {
            return {
                [this](int target) {
                    std::unique_lock<std::mutex> lock(mutex);
                    writes.push_back(target);
                    if (blockFirst && writes.size() == 1)
                    {
                        firstEntered = true;
                        changed.notify_all();
                        changed.wait(lock, [this] { return releaseFirst; });
                    }
                    if (!delayed && !directFails) actual = target;
                    changed.notify_all();
                },
                [this]() -> std::optional<int> {
                    std::lock_guard<std::mutex> lock(mutex);
                    ++queries;
                    if (unreadable) return std::nullopt;
                    if (delayed && queries == 3) actual = writes.back();
                    return actual;
                },
                [this](int delta) {
                    std::lock_guard<std::mutex> lock(mutex);
                    ++fallbacks;
                    actual += delta;
                }
            };
        }
        VolumeSyncQueue::Settled Callback()
        {
            return [this](uint64_t, std::optional<int>) {
                std::lock_guard<std::mutex> lock(mutex);
                ++settled;
                changed.notify_all();
            };
        }
        void WaitFor(std::function<bool()> predicate)
        {
            std::unique_lock<std::mutex> lock(mutex);
            Require(changed.wait_for(lock, 3s, predicate), "Timed out waiting for volume worker");
        }
    };
    void TestQueue()
    {
        {
            FakeDevice device;
            VolumeSyncQueue queue(device.Backend(), device.Callback(), { 1ms, 3, 1ms });
            queue.Enqueue(21, 1h);
            queue.Enqueue(23, 1h);
            queue.Enqueue(28, 20ms);
            Require(queue.Busy(), "Debounced writes count as busy");
            device.WaitFor([&] { return device.settled == 1; });
            Require(device.writes == std::vector<int>{28} && device.fallbacks == 0, "Trailing debounce sends only final target");
        }
        {
            FakeDevice device;
            device.blockFirst = true;
            VolumeSyncQueue queue(device.Backend(), device.Callback(), { 1ms, 3, 1ms });
            queue.Enqueue(30, 0ms);
            device.WaitFor([&] { return device.firstEntered; });
            auto old = queue.Enqueue(40, 1h);
            auto current = queue.Enqueue(50, 0ms);
            Require(!queue.IsCurrent(old) && queue.IsCurrent(current), "Superseded revisions cannot update UI");
            {
                std::lock_guard<std::mutex> lock(device.mutex);
                device.releaseFirst = true;
            }
            device.changed.notify_all();
            device.WaitFor([&] { return device.settled == 1; });
            Require(device.writes == std::vector<int>({30, 50}) && device.actual == 50 && device.fallbacks == 0,
                "Busy worker coalesces latest target without stale fallback");
        }
        {
            FakeDevice device;
            device.delayed = true;
            VolumeSyncQueue queue(device.Backend(), device.Callback(), { 1ms, 3, 1ms });
            queue.Enqueue(35, 0ms);
            device.WaitFor([&] { return device.settled == 1; });
            Require(device.queries == 3 && device.fallbacks == 0 && device.actual == 35,
                "Delayed device write gets multiple checks before fallback");
        }
        {
            FakeDevice device;
            device.directFails = true;
            VolumeSyncQueue queue(device.Backend(), device.Callback(), { 1ms, 3, 1ms });
            queue.Enqueue(32, 0ms);
            device.WaitFor([&] { return device.settled == 1; });
            Require(device.queries == 4 && device.fallbacks == 1 && device.actual == 32,
                "Confirmed direct failure falls back from actual device value");
        }
        {
            FakeDevice device;
            VolumeSyncQueue queue(device.Backend(), device.Callback(), { 1ms, 3, 1ms });
            auto cancelled = queue.Enqueue(90, 1h);
            queue.Cancel();
            Require(!queue.Busy() && !queue.IsCurrent(cancelled), "Cancel drops pending device writes");
        }
    }
}
int main()
{
    try
    {
        TestPolicy();
        TestAcceleration();
        TestHookLifecycle();
        TestQueue();
        std::cout << "Volume key policy, acceleration and sync queue tests passed.\n";
    }
    catch (std::exception const& error)
    {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
