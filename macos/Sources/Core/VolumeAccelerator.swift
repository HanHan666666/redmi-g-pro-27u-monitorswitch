import Foundation

/// 自适应音量步进加速：慢按 ±1 精细调节，快按/长按平滑升档至 ±2 → ±5，换方向立即回落 ±1
struct VolumeStepAccelerator {
    private var lastTimestamp: TimeInterval = 0
    private var lastDirection: Int = 0
    private var streak: Int = 0
    private var lastRepeatAccepted: TimeInterval = 0

    /// 返回本次应调节的步长（绝对值：1 / 2 / 5）；返回 nil 表示过快 repeat 被节流跳过
    mutating func nextStep(
        direction: Int,
        isRepeat: Bool,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Int? {
        if isRepeat {
            // 长按时按 ~90ms 节拍采样，避免系统高重复频率下瞬间拉满
            if now - lastRepeatAccepted < 0.09 {
                return nil
            }
            lastRepeatAccepted = now
        } else {
            lastRepeatAccepted = 0
        }

        let dt = now - lastTimestamp
        // 手动连按：380ms 内算连续；长按首次 repeat 允许最多 850ms（兼容 macOS 较长的「重复前延迟」）
        let window: TimeInterval = isRepeat ? 0.85 : 0.38
        if direction != lastDirection || dt > window {
            streak = 1
        } else {
            streak += 1
        }
        lastDirection = direction
        lastTimestamp = now

        if isRepeat {
            // 长按：前 2 拍 ±2，之后 ±5（每拍 ~90ms，约 55 格/秒）
            return streak >= 4 ? 5 : 2
        }

        // 手动按键：
        // - 第 1 下或慢按（>380ms）：±1
        // - 较快连按：±2
        // - 极快连按（≤160ms 第 3 下起）或持续快按（第 5 下起）：±5
        if streak <= 1 { return 1 }
        if streak >= 5 || (dt <= 0.16 && streak >= 3) { return 5 }
        return 2
    }

    mutating func reset() {
        lastTimestamp = 0
        lastDirection = 0
        streak = 0
        lastRepeatAccepted = 0
    }
}
