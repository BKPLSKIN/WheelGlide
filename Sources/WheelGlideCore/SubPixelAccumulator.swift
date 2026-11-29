import Foundation

/// 有偏亚像素残差累加器（Sub-pixel Error Accumulator）
///
/// 核心性质：
/// 1. 首帧非零：新一轮滚动周期的首个非零浮点步进采用背离零点取整（正向 `ceil`、负向 `floor`），确保首帧立即响应无延迟；
/// 2. 中间零帧识别：后续帧采用向零取整（`.towardZero`），当累计残差不足 `1 px` 时返回 `0`，供状态机跳过发送（避免在 `Began/Changed` 发送 `(0,0)` 清零宿主视图惯性速度）；
/// 3. 总位移严格守恒：通过残差回传与 `1e-9` 浮点整数边界吸附，保证任意多帧（千帧级）整数输出之和与输入总位移精确守恒零丢步；
/// 4. 溢出免疫：在浮点转整数前分别按 `Int32.max` / `Int32.min` 精确边界钳制，杜绝极端有限浮点数（如 `1e30`）触发运行时整数转换陷阱。
public struct SubPixelAccumulator: Equatable, Sendable {
    private static let maxPositiveFloat = Double(Int32.max)
    private static let minNegativeFloat = Double(Int32.min)

    public private(set) var remainder: Double = 0.0
    public private(set) var isFirstStepInCycle: Bool = true

    public init() {}

    /// 输入本帧精确浮点像素增量，返回本帧应发射的整数像素值（若为 `0` 则中间帧应跳过不发）
    public mutating func consume(_ delta: Double) -> Int32 {
        guard delta.isFinite else { return 0 }
        let rawTotal = delta + remainder
        guard rawTotal.isFinite else {
            remainder = 0.0
            return delta > 0 ? Int32.max : Int32.min
        }

        if abs(rawTotal) < 1e-12 {
            remainder = rawTotal
            return 0
        }

        // 分别按 Int32.max (2147483647) 与 Int32.min (-2147483648) 真实边界钳制
        if rawTotal >= Self.maxPositiveFloat {
            isFirstStepInCycle = false
            remainder = 0.0
            return Int32.max
        }
        if rawTotal <= Self.minNegativeFloat {
            isFirstStepInCycle = false
            remainder = 0.0
            return Int32.min
        }

        let snappedTotal: Double
        let nearestInt = rawTotal.rounded()
        if abs(rawTotal - nearestInt) < 1e-9 {
            snappedTotal = nearestInt
        } else {
            snappedTotal = rawTotal
        }

        let emitted: Int32
        if isFirstStepInCycle && snappedTotal != 0 {
            isFirstStepInCycle = false
            if snappedTotal > 0 {
                emitted = Int32(clamping: Int64(ceil(snappedTotal)))
            } else {
                emitted = Int32(clamping: Int64(floor(snappedTotal)))
            }
        } else {
            emitted = Int32(clamping: Int64(snappedTotal.rounded(.towardZero)))
        }

        remainder = rawTotal - Double(emitted)
        return emitted
    }

    /// 动画到达终点时收尾：将末尾残余的四舍五入整数像素（若有）吐出并清空状态
    public mutating func finishCycle() -> Int32 {
        let finalEmit: Int32
        if !remainder.isFinite {
            finalEmit = 0
        } else if remainder >= Self.maxPositiveFloat {
            finalEmit = Int32.max
        } else if remainder <= Self.minNegativeFloat {
            finalEmit = Int32.min
        } else if abs(remainder) >= 0.5 - 1e-9 {
            finalEmit = Int32(clamping: Int64(remainder.rounded()))
        } else {
            finalEmit = 0
        }
        reset()
        return finalEmit
    }

    /// 重置残差与首帧标记（用于动画完全结束、反向急停或清空通道时）
    public mutating func reset() {
        remainder = 0.0
        isFirstStepInCycle = true
    }

    /// 同向重起新手势（如惯性中途续拨）：保留未消费的亚像素残差，同时确保新一轮 Began 首帧非零
    public mutating func prepareForNewGestureKeepingRemainder() {
        isFirstStepInCycle = true
    }

    /// 同向续拨时保留当前浮点残差，仅视需要维持周期连续性
    public mutating func markNewImpulseIfIdle(currentlyAnimating: Bool) {
        if !currentlyAnimating {
            isFirstStepInCycle = true
        }
    }
}
