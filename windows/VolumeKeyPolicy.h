#pragma once

#include <array>
#include <cstddef>
#include <optional>

enum class VolumeKey { Up, Down, Mute };
struct VolumeKeyAction
{
    VolumeKey key;
    bool repeat{ false };
};
struct VolumeKeyDecision
{
    bool consume{ false };
    std::optional<VolumeKeyAction> action;
};

// 同一次按住期间固定路由，配对吞掉 key-up，避免修饰键/在线状态改变时
// 一次按键同时影响显示器和系统。离线后停止产生动作，下次按键交还系统。
class VolumeKeyPolicy
{
public:
    VolumeKeyDecision Decide(VolumeKey key, bool down, bool modified, bool capture)
    {
        auto& held = m_held[static_cast<std::size_t>(key)];
        if (!down)
        {
            bool consumed = held == Held::Captured;
            held = Held::None;
            return { consumed, std::nullopt };
        }
        bool repeat = held != Held::None;
        if (!repeat) held = capture && !modified ? Held::Captured : Held::Passed;
        if (held != Held::Captured) return {};
        if (!capture || (key == VolumeKey::Mute && repeat)) return { true, std::nullopt };
        return { true, VolumeKeyAction{ key, repeat } };
    }
private:
    enum class Held { None, Passed, Captured };
    std::array<Held, 3> m_held{};
};

// 与 macOS 相同：慢按 1，连按 2/5，长按按 90ms 节拍加速，反向重置。
class VolumeStepAccelerator
{
public:
    std::optional<int> Next(int direction, bool repeat, double now)
    {
        if (repeat)
        {
            if (now - m_lastRepeat < 0.09) return std::nullopt;
            m_lastRepeat = now;
        }
        else m_lastRepeat = 0;
        double dt = now - m_lastTime;
        m_streak = direction != m_direction || dt > (repeat ? 0.85 : 0.38) ? 1 : m_streak + 1;
        m_direction = direction;
        m_lastTime = now;
        if (repeat) return m_streak >= 4 ? 5 : 2;
        if (m_streak <= 1) return 1;
        return m_streak >= 5 || (dt <= 0.16 && m_streak >= 3) ? 5 : 2;
    }
    void Reset() { *this = {}; }
private:
    double m_lastTime{ 0 };
    double m_lastRepeat{ 0 };
    int m_direction{ 0 };
    int m_streak{ 0 };
};
