#pragma once
#include <windows.h>
#include <atomic>
#include <functional>
#include <thread>
#include "VolumeKeyPolicy.h"

// 专用消息线程只分类媒体键并投递动作，不在低级钩子中运行 UI 或 ADB。
class VolumeKeys
{
public:
    ~VolumeKeys() { Stop(); }
    bool Start(std::function<void(VolumeKeyAction)> onAction);
    void Stop();
    void SetCapture(bool capture) { m_capture = capture; }
    bool Running() const { return m_thread.joinable(); }
private:
    static LRESULT CALLBACK Hook(int code, WPARAM message, LPARAM data);
    static thread_local VolumeKeys* s_current;
    VolumeKeyPolicy m_policy;
    std::atomic<bool> m_capture{ false };
    std::function<void(VolumeKeyAction)> m_onAction;
    std::thread m_thread;
    DWORD m_threadId{ 0 };
};
