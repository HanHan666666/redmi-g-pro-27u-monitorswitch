#pragma once
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <mutex>
#include <optional>
#include <thread>

struct VolumeSyncBackend
{
    std::function<void(int)> setDirect;
    std::function<std::optional<int>()> query;
    std::function<void(int)> step;
};
struct VolumeSyncTiming
{
    std::chrono::milliseconds verifyWait{ 500 };
    int verifyAttempts{ 3 };
    std::chrono::milliseconds fallbackWait{ 400 };
};

// 单一写入线程，尾次合并。校验等待可被新目标打断，旧结果不回写 UI。
class VolumeSyncQueue
{
public:
    using Settled = std::function<void(uint64_t, std::optional<int>)>;
    VolumeSyncQueue(VolumeSyncBackend backend, Settled settled, VolumeSyncTiming timing = {});
    ~VolumeSyncQueue();
    uint64_t Enqueue(int target, std::chrono::milliseconds debounce);
    bool Busy() const;
    bool IsCurrent(uint64_t generation) const;
    void Cancel();
private:
    struct Job { int target; uint64_t generation; std::chrono::steady_clock::time_point ready; };
    void Run();
    bool Interrupted(uint64_t generation, std::chrono::milliseconds wait = {});
    VolumeSyncBackend m_backend;
    Settled m_settled;
    VolumeSyncTiming m_timing;
    mutable std::mutex m_mutex;
    std::condition_variable m_changed;
    std::optional<Job> m_pending;
    uint64_t m_generation{ 0 };
    bool m_running{ false };
    bool m_stopping{ false };
    std::thread m_worker;
};
