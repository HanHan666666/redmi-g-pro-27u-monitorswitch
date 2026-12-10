#pragma once

#include <atomic>
#include <chrono>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "TrayProtocol.h"
#include "BleClient.h"
#include "VolumeKeyPolicy.h"
#include "VolumeSyncQueue.h"

// 应用状态 + 设备操作。约定：所有状态变更都发生在托盘线程；
// 后台线程只使用传入的快照，结果通过消息队列回到托盘线程再落状态。
class AppState : public std::enable_shared_from_this<AppState>
{
public:
    using Dispatch = std::function<void(std::function<void()>)>;
    explicit AppState(Dispatch dispatch);
    TrayProtocol::Snapshot Snapshot() const;
    void CancelDrags();
    ~AppState();

    AppState(AppState const&) = delete;
    AppState& operator=(AppState const&) = delete;

    void AddChangeHandler(std::function<void()> handler);

    bool Online() const { return m_online; }
    bool AdbMissing() const { return m_adbMissing; }
    bool Configured() const { return m_configured; }
    std::optional<int> CurrentSource() const { return m_currentSource; }
    double Volume() const { return m_volume; }
    double VolumeMax() const { return m_volumeMax; }
    double Backlight() const { return m_backlight; }
    bool Muted() const { return m_muted; }
    bool CanCaptureVolumeKeys() const { return m_online && m_lastKnownVolume >= 0; }
    std::wstring CurrentSourceName() const;

    void Refresh(bool fromTimer = false);
    void DeviceChanged();
    void StopBluetooth();
    bool Bluetooth() const { return m_bluetooth; }
    void TickBluetooth();
    Ble::Client::Clock::time_point BluetoothDeadline() const;
    std::function<void()> OnBluetoothDeadlineChanged;
    void HandleVolumeKey(VolumeKeyAction action);
    void ResetVolumeAcceleration() { m_volumeAccelerator.Reset(); }
    std::function<void()> OnVolumeKeyFeedback;
    void SwitchSource(int sourceId);

    void BeginVolumeDrag();
    void SetVolume(int target);

    void BeginBacklightDrag();
    void SetBacklight(int target);

    void ToggleMute();

private:
    void Post(std::function<void()> callback);
    void PollOnce(bool needDeploy, uint64_t volumeRevision, uint64_t connection);
    void StartBluetooth();
    void BluetoothStatus(Ble::Status status);
    void RefreshBluetooth(Ble::Error retainedError = {}, Ble::Command command = {});
    void SendBluetooth(Ble::Command command, int value, Ble::Client::Completion completion);
    void ApplyBluetoothState(Ble::Response const& response);
    void RecordBluetoothAudio(std::optional<Ble::Response> const& response);
    void ReconcileBluetoothAudio();
    void FlushBluetoothVolume();
    void CancelBluetoothVolume();
    void ApplyVolume(int target, std::chrono::milliseconds debounce = {});
    void EnqueueVolume(int target, std::chrono::milliseconds debounce);
    void Notify();

    Dispatch m_dispatch;
    std::vector<std::function<void()>> m_handlers;

    bool m_online{ false };
    bool m_adbMissing{ false };
    bool m_configured{ false };
    std::optional<int> m_currentSource;
    double m_volume{ 0 };
    double m_volumeMax{ 100 };
    double m_backlight{ 0 };

    int m_lastKnownVolume{ -1 }; // -1 = 尚未从设备读到
    int m_lastKnownBacklight{ -1 };
    bool m_draggingVolume{ false };
    bool m_draggingBacklight{ false };
    bool m_jarReady{ false };
    bool m_muted{ false };
    int m_restoreVolume{ 1 };
    uint64_t m_volumeRevision{ 0 };
    VolumeStepAccelerator m_volumeAccelerator;
    std::unique_ptr<VolumeSyncQueue> m_volumeQueue;

    std::chrono::steady_clock::time_point m_volumeHoldUntil{};
    std::chrono::steady_clock::time_point m_backlightHoldUntil{};

    std::atomic<bool> m_polling{ false };
    std::atomic<uint64_t> m_connection{ 0 };
    bool m_bluetooth{};
    Ble::Status m_bleStatus{};
    Ble::Error m_bleError{};
    Ble::Command m_bleCommand{};
    std::shared_ptr<Ble::Client> m_ble;
    std::optional<int> m_confirmedBleVolume, m_pendingBleVolume;
    bool m_confirmedBleMuted{}, m_bleVolumeInFlight{}, m_bleStateInFlight{}, m_bleBacklightInFlight{};
    unsigned m_bleMutePending{};
    uint64_t m_bleAudioRevision{}, m_bleBacklightRevision{};
    Ble::Client::Clock::time_point m_bleVolumeDue = Ble::Client::Clock::time_point::max();
};
