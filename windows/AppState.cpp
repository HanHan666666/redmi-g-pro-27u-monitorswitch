#include "pch.h"

#include "AppState.h"
#include "Adb.h"
#include "Config.h"
#include "Device.h"
#include "Util.h"

#include <algorithm>
#include <cmath>

namespace
{
    constexpr auto kVolumeHoldAfterRelease = std::chrono::milliseconds(1500);
    constexpr auto kVolumeHoldAfterApply = std::chrono::milliseconds(1200);
    constexpr auto kBacklightHoldAfterSet = std::chrono::milliseconds(1500);

}

AppState::AppState(Dispatch dispatch) : m_dispatch(std::move(dispatch)) {}

TrayProtocol::Snapshot AppState::Snapshot() const
{
    return { m_currentSource.value_or(-1), static_cast<int>(m_volume), static_cast<int>(m_volumeMax),
        static_cast<int>(m_backlight), m_online, m_adbMissing, m_configured, m_muted };
}

void AppState::CancelDrags()
{
    if (m_draggingVolume) m_volumeHoldUntil = {};
    if (m_draggingBacklight) m_backlightHoldUntil = {};
    m_draggingVolume = m_draggingBacklight = false;
}

AppState::~AppState() = default;

void AppState::AddChangeHandler(std::function<void()> handler)
{
    if (handler)
    {
        m_handlers.push_back(std::move(handler));
    }
}

std::wstring AppState::CurrentSourceName() const
{
    return SourceName(m_currentSource.value_or(-1));
}

void AppState::Post(std::function<void()> callback)
{
    m_dispatch(std::move(callback));
}

void AppState::Notify()
{
    for (auto const& handler : m_handlers)
    {
        handler();
    }
}

void AppState::Refresh(bool fromTimer)
{
    if (fromTimer && (m_draggingVolume || (m_volumeQueue && m_volumeQueue->Busy()))) return;
    // 轮询不重叠：设备忙时跳过这一次，避免排队堆积
    if (m_polling.exchange(true))
    {
        return;
    }
    bool needDeploy = !m_jarReady;
    auto volumeRevision = m_volumeRevision;
    auto self = shared_from_this();
    try
    {
        std::thread([self, needDeploy, volumeRevision] { self->PollOnce(needDeploy, volumeRevision); }).detach();
    }
    catch (...)
    {
        m_polling = false;
    }
}

void AppState::PollOnce(bool needDeploy, uint64_t volumeRevision)
{
    std::optional<std::wstring> address;
    bool adbFound = false;
    bool online = false;
    std::optional<int> source;
    std::optional<std::pair<int, int>> volume;
    std::optional<int> backlight;

    try
    {
        address = Config::DeviceAddress();
        adbFound = Adb::Binary().has_value();
        if (address && adbFound)
        {
            online = Adb::Connect();
            if (online)
            {
                if (auto raw = Adb::Shell(L"settings get global mitv.tvplayer.hdmi.last.source"))
                {
                    source = Util::ParseInt(*raw);
                }
                volume = QueryVolume();
                if (auto raw = Adb::Shell(L"settings get global picture_backlight"))
                {
                    backlight = Util::ParseInt(*raw);
                }
                // 首次连上：部署寄存器/音量直写工具并读一次真实背光校准
                if (needDeploy)
                {
                    Mtk::DeployJar();
                    VolDirect::DeployJar();
                    if (auto real = Mtk::ReadBacklight())
                    {
                        backlight = real;
                    }
                }
            }
        }
    }
    catch (...)
    {
        // adb 层已保证不抛异常，这里只兜底
    }

    auto self = shared_from_this();
    Post([self, address, adbFound, online, source, volume, backlight, needDeploy, volumeRevision] {
        if (Config::DeviceAddress() != address)
        {
            self->m_polling = false;
            self->Refresh();
            return;
        }
        auto now = std::chrono::steady_clock::now();
        self->m_configured = address.has_value();
        self->m_adbMissing = !adbFound;
        self->m_online = online;
        if (!online)
        {
            self->m_volumeAccelerator.Reset();
            if (self->m_volumeQueue) self->m_volumeQueue->Cancel();
        }
        self->m_currentSource = source;

        if (backlight && now >= self->m_backlightHoldUntil)
        {
            self->m_backlight = *backlight;
            self->m_lastKnownBacklight = *backlight;
        }
        if (volume)
        {
            self->m_volumeMax = volume->second > 0 ? volume->second : 100;
            // 拖动期间及发送后短时间内不回写轮询值，避免滑块被设备端的旧值拉回
            if (volumeRevision == self->m_volumeRevision && !self->m_draggingVolume &&
                (!self->m_volumeQueue || !self->m_volumeQueue->Busy()) && now >= self->m_volumeHoldUntil)
            {
                if (volume->first > 0) self->m_muted = false;
                self->m_volume = volume->first;
                self->m_lastKnownVolume = volume->first;
            }
        }
        if (online && needDeploy)
        {
            self->m_jarReady = true;
        }
        self->m_polling = false;
        self->Notify();
    });
}

void AppState::SwitchSource(int sourceId)
{
    auto self = shared_from_this();
    try
    {
        std::thread([self, sourceId] {
            try
            {
                if (!Adb::Connect())
                {
                    self->Post([self] {
                        self->m_online = false;
                        self->Notify();
                    });
                    return;
                }
                // 与 Toolbox 相同的顺序：先停播放器再拉起目标源，避免停在原 Activity 上
                Adb::Shell(L"am force-stop com.xiaomi.mitv.tvplayer");
                Adb::Shell(std::wstring(L"am start -a com.xiaomi.mitv.tvplayer.EXTSRC_PLAY "
                                        L"-n com.xiaomi.mitv.tvplayer/.ExternalSourceActivity "
                                        L"--ei input ") +
                           std::to_wstring(sourceId) + L" -f 0x10000000");
                std::this_thread::sleep_for(std::chrono::milliseconds(1000)); // 等系统把 last.source 写完

                auto raw = Adb::Shell(L"settings get global mitv.tvplayer.hdmi.last.source");
                auto parsed = raw ? Util::ParseInt(*raw) : std::nullopt;
                self->Post([self, parsed, sourceId] {
                    self->m_currentSource = parsed.value_or(sourceId);
                    self->Notify();
                });
            }
            catch (...)
            {
            }
        }).detach();
    }
    catch (...)
    {
    }
}

void AppState::DeviceChanged()
{
    if (m_volumeQueue) m_volumeQueue->Cancel();
    ++m_volumeRevision;
    m_volumeAccelerator.Reset();
    m_online = false;
    m_jarReady = false;
    m_lastKnownVolume = -1;
    m_muted = false;
    Notify();
    Refresh();
}

void AppState::BeginVolumeDrag()
{
    m_draggingVolume = true;
    ++m_volumeRevision;
    if (m_volumeQueue) m_volumeQueue->Cancel();
    m_volumeHoldUntil = std::chrono::steady_clock::time_point::max();
}

void AppState::SetVolume(int target)
{
    m_draggingVolume = false;
    m_volumeAccelerator.Reset();
    m_volumeHoldUntil = std::chrono::steady_clock::now() + kVolumeHoldAfterRelease;
    ApplyVolume(target);
}

void AppState::HandleVolumeKey(VolumeKeyAction action)
{
    if (!CanCaptureVolumeKeys()) return;
    if (action.key == VolumeKey::Mute)
    {
        m_volumeAccelerator.Reset();
        ToggleMute();
    }
    else
    {
        int direction = action.key == VolumeKey::Up ? 1 : -1;
        double now = std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
        auto step = m_volumeAccelerator.Next(direction, action.repeat, now);
        if (!step) return;
        int current = m_muted ? m_restoreVolume : m_lastKnownVolume;
        ApplyVolume(current + direction * *step, std::chrono::milliseconds(350));
    }
    if (OnVolumeKeyFeedback) OnVolumeKeyFeedback();
}

void AppState::ApplyVolume(int target, std::chrono::milliseconds debounce)
{
    if (m_lastKnownVolume < 0) return;
    int maximum = std::max(1, static_cast<int>(std::lround(m_volumeMax)));
    int predicted = std::clamp(target, 0, maximum);
    m_muted = false;
    m_lastKnownVolume = predicted;
    m_volume = predicted;
    m_volumeHoldUntil = std::chrono::steady_clock::now() + kVolumeHoldAfterApply;
    EnqueueVolume(predicted, debounce);
    Notify();
}

void AppState::EnqueueVolume(int target, std::chrono::milliseconds debounce)
{
    if (!m_volumeQueue)
    {
        auto weak = weak_from_this();
        auto dispatch = m_dispatch;
        m_volumeQueue = std::make_unique<VolumeSyncQueue>(VolumeSyncBackend{
            [](int value) { VolDirect::Set(value); },
            []() -> std::optional<int> {
                auto result = QueryVolume();
                return result ? std::optional<int>(result->first) : std::nullopt;
            },
            [](int delta) {
                if (delta == 0) return;
                std::wstring command = L"input keyevent";
                for (int i = 0; i < std::min(std::abs(delta), 200); ++i)
                    command += delta > 0 ? L" 24" : L" 25";
                Adb::Exec({ L"shell", command }, 15000);
            }
        }, [weak, dispatch](uint64_t generation, std::optional<int> corrected) {
            dispatch([weak, generation, corrected] {
                auto self = weak.lock();
                if (!self || !self->m_volumeQueue->IsCurrent(generation) || self->m_draggingVolume) return;
                if (corrected)
                {
                    self->m_lastKnownVolume = *corrected;
                    self->m_volume = *corrected;
                    if (*corrected > 0) self->m_muted = false;
                }
                self->m_volumeHoldUntil = std::chrono::steady_clock::now() + kVolumeHoldAfterRelease;
                self->Notify();
            });
        });
    }
    ++m_volumeRevision;
    m_volumeQueue->Enqueue(target, debounce);
}

void AppState::BeginBacklightDrag()
{
    m_draggingBacklight = true;
    m_backlightHoldUntil = std::chrono::steady_clock::time_point::max();
}

void AppState::SetBacklight(int target)
{
    m_draggingBacklight = false;
    m_backlightHoldUntil = std::chrono::steady_clock::now() + kBacklightHoldAfterSet;
    if (m_lastKnownBacklight < 0 || target == m_lastKnownBacklight)
    {
        return;
    }

    int predicted = std::clamp(target, 1, 100); // 工具箱下限是 1：0 可能黑屏
    m_lastKnownBacklight = predicted;
    m_backlight = predicted;
    Notify();

    auto self = shared_from_this();
    try
    {
        std::thread([self, predicted] {
            try
            {
                Mtk::SetBacklight(predicted); // ① 寄存器直写，真正生效
                Mtk::RefreshPQ();             // ② 画质管线刷新
                Adb::Shell(L"settings put global picture_backlight " + std::to_wstring(predicted)); // ③ 记账
                Adb::Shell(L"settings put global xiaomi_picture_backlight " + std::to_wstring(predicted));
            }
            catch (...)
            {
            }
        }).detach();
    }
    catch (...)
    {
    }
}

void AppState::ToggleMute()
{
    if (m_lastKnownVolume < 0) return;
    m_volumeAccelerator.Reset();
    // 同一条绝对音量队列执行静音/恢复，避免缓冲中的旧写入把静音重新打开。
    // 保存静音前的音量，再次按静音键恢复；不依赖固件不可查询的 mute 标志。
    m_muted = !m_muted;
    if (m_muted) m_restoreVolume = std::max(1, m_lastKnownVolume);
    int target = m_muted ? 0 : std::min(m_restoreVolume, std::max(1, static_cast<int>(m_volumeMax)));
    m_lastKnownVolume = target;
    m_volume = target;
    m_volumeHoldUntil = std::chrono::steady_clock::now() + kVolumeHoldAfterRelease;
    EnqueueVolume(target, {});
    Notify();
}
