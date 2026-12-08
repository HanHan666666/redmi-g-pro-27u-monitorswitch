#include "VolumeSyncQueue.h"
#include <algorithm>
#include <utility>

VolumeSyncQueue::VolumeSyncQueue(VolumeSyncBackend backend, Settled settled, VolumeSyncTiming timing)
    : m_backend(std::move(backend)), m_settled(std::move(settled)), m_timing(timing), m_worker([this] { Run(); }) {}

VolumeSyncQueue::~VolumeSyncQueue()
{
    {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_stopping = true;
        m_pending.reset();
    }
    m_changed.notify_one();
    m_worker.join();
}

uint64_t VolumeSyncQueue::Enqueue(int target, std::chrono::milliseconds debounce)
{
    std::lock_guard<std::mutex> lock(m_mutex);
    auto generation = ++m_generation;
    m_pending = Job{ target, generation, std::chrono::steady_clock::now() + debounce };
    m_changed.notify_one();
    return generation;
}

void VolumeSyncQueue::Cancel()
{
    std::lock_guard<std::mutex> lock(m_mutex);
    ++m_generation;
    m_pending.reset();
    m_changed.notify_one();
}

bool VolumeSyncQueue::Busy() const
{
    std::lock_guard<std::mutex> lock(m_mutex);
    return m_pending.has_value() || m_running;
}

bool VolumeSyncQueue::IsCurrent(uint64_t generation) const
{
    std::lock_guard<std::mutex> lock(m_mutex);
    return !m_stopping && generation == m_generation;
}

bool VolumeSyncQueue::Interrupted(uint64_t generation, std::chrono::milliseconds wait)
{
    std::unique_lock<std::mutex> lock(m_mutex);
    auto changed = [this, generation] { return m_stopping || generation != m_generation; };
    if (wait.count() <= 0) return changed();
    return m_changed.wait_for(lock, wait, changed);
}

void VolumeSyncQueue::Run()
{
    std::unique_lock<std::mutex> lock(m_mutex);
    while (!m_stopping)
    {
        m_changed.wait(lock, [this] { return m_stopping || m_pending.has_value(); });
        if (m_stopping) break;
        auto job = *m_pending;
        if (m_changed.wait_until(lock, job.ready, [this, job] {
            return m_stopping || job.generation != m_generation;
        })) continue;
        m_pending.reset();
        m_running = true;
        lock.unlock();
        try
        {
            if (!Interrupted(job.generation))
            {
                m_backend.setDirect(job.target);
                std::optional<int> actual;
                bool matched = false;
                for (int attempt = 0; attempt < std::max(1, m_timing.verifyAttempts); ++attempt)
                {
                    if (Interrupted(job.generation, m_timing.verifyWait)) break;
                    if (auto queried = m_backend.query()) actual = queried;
                    if (actual && *actual == job.target) { matched = true; break; }
                }
                if (!Interrupted(job.generation))
                {
                    if (matched) m_settled(job.generation, std::nullopt);
                    else if (actual)
                    {
                        m_backend.step(job.target - *actual);
                        if (!Interrupted(job.generation, m_timing.fallbackWait))
                        {
                            auto corrected = m_backend.query();
                            if (!Interrupted(job.generation)) m_settled(job.generation, corrected);
                        }
                    }
                }
            }
        }
        catch (...) {} // 单次设备错误不能终止后续写入。
        lock.lock();
        m_running = false;
    }
}
