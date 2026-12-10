#include "pch.h"

#include "AppState.h"
#include "Adb.h"
#include "Config.h"
#include "Device.h"
#include "Log.h"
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
        static_cast<int>(m_backlight), m_online, m_adbMissing, m_configured, m_muted,
        m_bluetooth, m_bleStatus, m_bleError, m_bleCommand };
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
    if (m_bluetooth)
    {
        if (!fromTimer)
        {
            if (m_online) RefreshBluetooth();
            else StartBluetooth();
        }
        return;
    }
    if (fromTimer && (m_draggingVolume || (m_volumeQueue && m_volumeQueue->Busy()))) return;
    // 轮询不重叠：设备忙时跳过这一次，避免排队堆积
    if (m_polling.exchange(true))
    {
        return;
    }
    bool needDeploy = !m_jarReady;
    auto volumeRevision = m_volumeRevision;
    auto connection = m_connection.load();
    auto self = shared_from_this();
    try
    {
        std::thread([self, needDeploy, volumeRevision, connection] {
            self->PollOnce(needDeploy, volumeRevision, connection);
        }).detach();
    }
    catch (...)
    {
        m_polling = false;
    }
}

void AppState::PollOnce(bool needDeploy, uint64_t volumeRevision, uint64_t connection)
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
        if (connection == m_connection && address && adbFound)
        {
            online = Adb::Connect();
            if (online && connection == m_connection)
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
                if (needDeploy && connection == m_connection)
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
    Post([self, address, adbFound, online, source, volume, backlight, needDeploy, volumeRevision, connection] {
        if (connection != self->m_connection || Config::DeviceAddress() != address)
        {
            self->m_polling = false;
            if (!self->m_bluetooth) self->Refresh();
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
    if (m_bluetooth)
    {
        if (!m_online) return;
        SendBluetooth(Ble::Command::Source, sourceId, [this](auto reply) {
            if (!m_online || !reply) return;
            if (reply->source) m_currentSource = reply->source;
            RefreshBluetooth(m_bleError, Ble::Command::Source);
        });
        return;
    }
    auto self = shared_from_this();
    auto connection = m_connection.load();
    try
    {
        std::thread([self, sourceId, connection] {
            try
            {
                if (connection != self->m_connection) return;
                if (!Adb::Connect())
                {
                    self->Post([self, connection] {
                        if (connection != self->m_connection) return;
                        self->m_online = false;
                        self->Notify();
                    });
                    return;
                }
                if (connection != self->m_connection) return;
                // 与 Toolbox 相同的顺序：先停播放器再拉起目标源，避免停在原 Activity 上
                Adb::Shell(L"am force-stop com.xiaomi.mitv.tvplayer");
                Adb::Shell(std::wstring(L"am start -a com.xiaomi.mitv.tvplayer.EXTSRC_PLAY "
                                        L"-n com.xiaomi.mitv.tvplayer/.ExternalSourceActivity "
                                        L"--ei input ") +
                           std::to_wstring(sourceId) + L" -f 0x10000000");
                std::this_thread::sleep_for(std::chrono::milliseconds(1000)); // 等系统把 last.source 写完
                if (connection != self->m_connection) return;

                auto raw = Adb::Shell(L"settings get global mitv.tvplayer.hdmi.last.source");
                auto parsed = raw ? Util::ParseInt(*raw) : std::nullopt;
                self->Post([self, parsed, sourceId, connection] {
                    if (connection != self->m_connection) return;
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
    ++m_connection;
    StopBluetooth();
    m_bluetooth = Config::Mode() == Config::ConnectionMode::Bluetooth;
    if (m_volumeQueue) m_volumeQueue->Cancel();
    ++m_volumeRevision;
    m_volumeAccelerator.Reset();
    m_online = false;
    m_adbMissing = false;
    m_configured = m_bluetooth || Config::DeviceAddress().has_value();
    m_jarReady = false;
    m_lastKnownVolume = m_lastKnownBacklight = -1;
    m_currentSource.reset();
    m_volume = m_backlight = 0;
    m_volumeMax = 100;
    m_muted = false;
    m_bleStatus = Ble::Status::Waiting;
    m_bleError = Ble::Error::None;
    CancelDrags();
    m_volumeHoldUntil = m_backlightHoldUntil = {};
    Notify();
    Refresh();
}

void AppState::BeginVolumeDrag()
{
    m_draggingVolume = true;
    ++m_volumeRevision;
    if (m_volumeQueue) m_volumeQueue->Cancel();
    if (m_bluetooth) CancelBluetoothVolume();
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
        int current = !m_bluetooth && m_muted ? m_restoreVolume : m_lastKnownVolume;
        ApplyVolume(current + direction * *step, std::chrono::milliseconds(350));
    }
    if (OnVolumeKeyFeedback) OnVolumeKeyFeedback();
}

void AppState::ApplyVolume(int target, std::chrono::milliseconds debounce)
{
    if (m_lastKnownVolume < 0) return;
    int maximum = std::max(1, static_cast<int>(std::lround(m_volumeMax)));
    int predicted = std::clamp(target, 0, maximum);
    if (m_bluetooth)
    {
        if (!m_online) return;
        bool unmute = m_muted && (predicted > 0 || (debounce.count() && target > m_lastKnownVolume));
        if (predicted == m_lastKnownVolume && !unmute && !(m_muted && !debounce.count())) return;
        if (unmute) m_muted = false;
        m_lastKnownVolume = predicted;
        m_volume = predicted;
        m_pendingBleVolume = predicted;
        m_bleVolumeDue = Ble::Client::Clock::now() + debounce;
        ++m_bleAudioRevision;
        FlushBluetoothVolume();
        if (OnBluetoothDeadlineChanged) OnBluetoothDeadlineChanged();
        Notify();
        return;
    }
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
                if (!self || self->m_bluetooth || !self->m_volumeQueue->IsCurrent(generation) || self->m_draggingVolume) return;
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
    if (m_bluetooth)
    {
        if (!m_online) return;
        int predicted = std::clamp(target, 1, 100);
        auto revision = ++m_bleBacklightRevision;
        m_bleBacklightInFlight = true;
        m_backlight = predicted;
        SendBluetooth(Ble::Command::Backlight, predicted, [this, revision](auto response) {
            if (response && response->backlight) m_lastKnownBacklight = *response->backlight;
            if (revision != m_bleBacklightRevision) return;
            m_bleBacklightInFlight = false;
            if (!m_draggingBacklight) m_backlight = std::max(0, m_lastKnownBacklight);
        });
        Notify();
        return;
    }
    if (m_lastKnownBacklight < 0 || target == m_lastKnownBacklight)
    {
        return;
    }

    int predicted = std::clamp(target, 1, 100); // 工具箱下限是 1：0 可能黑屏
    m_lastKnownBacklight = predicted;
    m_backlight = predicted;
    Notify();

    auto self = shared_from_this();
    auto connection = m_connection.load();
    try
    {
        std::thread([self, predicted, connection] {
            try
            {
                if (connection != self->m_connection) return;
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
    if (m_bluetooth)
    {
        if (!m_online) return;
        CancelBluetoothVolume();
        m_muted = !m_muted;
        ++m_bleAudioRevision;
        ++m_bleMutePending;
        SendBluetooth(Ble::Command::Mute, 0, [this](auto reply) {
            --m_bleMutePending;
            RecordBluetoothAudio(reply);
            ReconcileBluetoothAudio();
        });
        Notify();
        return;
    }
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

void AppState::StartBluetooth()
{
    if (!m_ble)
    {
        m_ble = std::make_shared<Ble::Client>(m_dispatch);
        m_ble->OnDeadlineChanged = [this] { if (OnBluetoothDeadlineChanged) OnBluetoothDeadlineChanged(); };
        m_ble->OnStatus = [this](auto status) { BluetoothStatus(status); };
        m_ble->OnRemember = [](auto peer) { Config::RememberBlePeer({ peer.address, peer.addressType }); };
        m_ble->OnState = [this](auto const& reply) { ApplyBluetoothState(reply); Notify(); };
    }
    auto remembered = Config::RememberedBlePeer();
    m_ble->Start(Config::BleToken(), remembered ? std::optional<Ble::Peer>({ remembered->address, remembered->type }) : std::nullopt);
}

void AppState::StopBluetooth()
{
    if (auto ble = std::exchange(m_ble, nullptr))
    {
        m_online = false;
        ble->OnStatus = {};
        ble->Stop();
        ble->OnDeadlineChanged = {};
    }
    m_bleVolumeInFlight = m_bleStateInFlight = m_bleBacklightInFlight = false;
    m_bleMutePending = 0;
    m_confirmedBleVolume.reset();
    m_confirmedBleMuted = false;
    CancelBluetoothVolume();
}

void AppState::BluetoothStatus(Ble::Status status)
{
    Log::Line(std::wstring(L"BLE: ") + Ble::StatusText(status));
    m_bleStatus = status;
    m_bleError = Ble::Error::None;
    m_online = status == Ble::Status::Ready;
    if (m_online) RefreshBluetooth();
    else
    {
        CancelBluetoothVolume();
        m_bleVolumeInFlight = m_bleStateInFlight = m_bleBacklightInFlight = false;
        m_bleMutePending = 0;
        m_confirmedBleVolume.reset();
        m_confirmedBleMuted = false;
        m_currentSource.reset();
        m_lastKnownVolume = m_lastKnownBacklight = -1;
        m_volume = m_backlight = 0;
        m_muted = false;
        CancelDrags();
        m_volumeAccelerator.Reset();
    }
    Notify();
}

void AppState::SendBluetooth(Ble::Command command, int value, Ble::Client::Completion completion)
{
    m_ble->Send(command, value, [this, command, completion = std::move(completion)](auto reply) {
        if (!m_online) return;
        m_bleError = reply ? reply->error : Ble::Error::Unfinished;
        m_bleCommand = command;
        if (m_bleError != Ble::Error::None)
            Log::Line(L"BLE: " + Ble::Detail(m_bleStatus, m_bleError, command));
        completion(reply);
        Notify();
    });
}

void AppState::RefreshBluetooth(Ble::Error retainedError, Ble::Command command)
{
    if (m_bleStateInFlight) return;
    m_bleStateInFlight = true;
    SendBluetooth(Ble::Command::State, 0, [this, retainedError, command](auto reply) {
        m_bleStateInFlight = false;
        if (!reply || !reply->ok) return;
        ApplyBluetoothState(*reply);
        m_bleError = retainedError;
        m_bleCommand = command;
    });
}

void AppState::ApplyBluetoothState(Ble::Response const& response)
{
    m_currentSource = response.source;
    if (response.backlight)
    {
        m_lastKnownBacklight = *response.backlight;
        if (!m_draggingBacklight && !m_bleBacklightInFlight) m_backlight = *response.backlight;
    }
    if (response.volumeMax) m_volumeMax = *response.volumeMax;
    RecordBluetoothAudio(response);
    ReconcileBluetoothAudio();
}

void AppState::RecordBluetoothAudio(std::optional<Ble::Response> const& response)
{
    if (!response) return;
    if (response->volume) m_confirmedBleVolume = response->volume;
    if (response->muted) m_confirmedBleMuted = *response->muted;
}

void AppState::ReconcileBluetoothAudio()
{
    if (m_draggingVolume || m_pendingBleVolume || m_bleVolumeInFlight || m_bleMutePending || !m_confirmedBleVolume) return;
    m_volume = m_lastKnownVolume = *m_confirmedBleVolume;
    m_muted = m_confirmedBleMuted;
}

void AppState::FlushBluetoothVolume()
{
    if (!m_online || !m_pendingBleVolume || m_bleVolumeInFlight || Ble::Client::Clock::now() < m_bleVolumeDue) return;
    auto target = *m_pendingBleVolume;
    auto revision = m_bleAudioRevision;
    CancelBluetoothVolume();
    m_bleVolumeInFlight = true;
    SendBluetooth(Ble::Command::Volume, target, [this, revision](auto reply) {
        m_bleVolumeInFlight = false;
        RecordBluetoothAudio(reply);
        if (revision == m_bleAudioRevision) ReconcileBluetoothAudio();
        FlushBluetoothVolume();
        if (OnBluetoothDeadlineChanged) OnBluetoothDeadlineChanged();
    });
}

void AppState::CancelBluetoothVolume()
{
    m_pendingBleVolume.reset();
    m_bleVolumeDue = Ble::Client::Clock::time_point::max();
    if (OnBluetoothDeadlineChanged) OnBluetoothDeadlineChanged();
}

void AppState::TickBluetooth()
{
    if (m_ble) m_ble->Tick();
    FlushBluetoothVolume();
    if (OnBluetoothDeadlineChanged) OnBluetoothDeadlineChanged();
}

Ble::Client::Clock::time_point AppState::BluetoothDeadline() const
{
    auto due = m_bleVolumeInFlight ? Ble::Client::Clock::time_point::max() : m_bleVolumeDue;
    return m_ble ? std::min(due, m_ble->Deadline()) : due;
}
