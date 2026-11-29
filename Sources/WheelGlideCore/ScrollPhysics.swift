import Foundation

// MARK: - 滚动轴向与离散方向

public enum ScrollAxis: String, Codable, Equatable, Sendable {
    case vertical
    case horizontal
}

public struct ScrollDirection: Equatable, Sendable {
    public let axis: ScrollAxis
    /// 方向符号：`+1` 或 `-1`
    public let sign: Int

    public init(axis: ScrollAxis, sign: Int) {
        self.axis = axis
        self.sign = sign >= 0 ? 1 : -1
    }
}

// MARK: - 1. EWMA 指数加权拨速估计器（抗蓝牙连接间隔突发合包抖动）

public struct TickAnalysisResult: Equatable, Sendable {
    public let isFirstConsecutiveTick: Bool
    public let didChangeDirection: Bool
    public let rawIntervalSeconds: Double
    public let clampedIntervalSeconds: Double
    /// 当前包的瞬时有界拨速 `v_k = 1 / max(dt, 8ms)`（首格为 `0`）
    public let instantaneousTicksPerSecond: Double
    /// EWMA 指数平滑拨速 `v_hat_k = 0.45 * v_k + 0.55 * v_hat_{k-1}`（单位：ticks/s，首格为 `0`）
    public let smoothedVelocity: Double
    /// 供遥测面板展示的等效拨轮频率（ticks/s）
    public var ticksPerSecond: Double { smoothedVelocity }
    /// 连续快速换指刷轮计数（0 表示首轮或已静息重置）
    public let consecutiveSwipeCount: Int

    public init(
        isFirstConsecutiveTick: Bool,
        didChangeDirection: Bool,
        rawIntervalSeconds: Double,
        clampedIntervalSeconds: Double,
        instantaneousTicksPerSecond: Double,
        smoothedVelocity: Double,
        consecutiveSwipeCount: Int
    ) {
        self.isFirstConsecutiveTick = isFirstConsecutiveTick
        self.didChangeDirection = didChangeDirection
        self.rawIntervalSeconds = rawIntervalSeconds
        self.clampedIntervalSeconds = clampedIntervalSeconds
        self.instantaneousTicksPerSecond = instantaneousTicksPerSecond
        self.smoothedVelocity = smoothedVelocity
        self.consecutiveSwipeCount = consecutiveSwipeCount
    }
}

/// 基于硬件事件时间戳的一阶指数加权移动平均（EWMA）拨速估计器：
/// - 重置阈值 `resetIntervalSeconds = 180ms`：两次刻度间隔超过 180ms 视为独立单拨或新一轮换指起拨；
/// - 突发下限 `minBurstIntervalSeconds = 8ms`：钳制 BLE 蓝牙连接窗口（7.5ms~15ms）排队突发的零间隔伪高频；
/// - 递推滤波：`v_hat_k = 0.45 * v_k + 0.55 * v_hat_{k-1}`，无需环形数组，兼顾快速响应与抗抖稳定性。
public struct TickRateAnalyzer: Equatable, Sendable {
    public static let resetIntervalSeconds: Double = 0.180
    public static let minBurstIntervalSeconds: Double = 0.008
    public static let maxInstantaneousVelocity: Double = 1.0 / 0.008 // 125.0 ticks/s
    public static let ewmaAlpha: Double = 0.45
    public static let maxMomentumCarryPauseSeconds: Double = 0.500
    public static let minBurstTicksForCarry: Int = 4
    public static let minBurstVelocityForCarry: Double = 18.0

    private var lastTimestamp: Double?
    private var lastDirection: ScrollDirection?
    private var smoothedVelocityState: Double = 0.0
    private var ticksInCurrentBurst: Int = 0
    public private(set) var consecutiveSwipes: Int = 0

    public init() {}

    public mutating func resetAll() {
        lastTimestamp = nil
        lastDirection = nil
        smoothedVelocityState = 0.0
        ticksInCurrentBurst = 0
        consecutiveSwipes = 0
    }

    public mutating func recordTick(
        direction: ScrollDirection,
        timestamp: Double,
        mode: ScrollMode = .smoothHigh
    ) -> TickAnalysisResult {
        _ = mode
        let didReverse: Bool
        if let prevDir = lastDirection, prevDir != direction {
            didReverse = true
        } else {
            didReverse = false
        }

        if didReverse {
            resetAll()
            lastDirection = direction
            lastTimestamp = timestamp
            ticksInCurrentBurst = 1
            return TickAnalysisResult(
                isFirstConsecutiveTick: true,
                didChangeDirection: true,
                rawIntervalSeconds: Self.resetIntervalSeconds,
                clampedIntervalSeconds: Self.resetIntervalSeconds,
                instantaneousTicksPerSecond: 0.0,
                smoothedVelocity: 0.0,
                consecutiveSwipeCount: 0
            )
        }

        guard let prevTime = lastTimestamp, timestamp.isFinite, prevTime.isFinite, timestamp >= prevTime else {
            lastDirection = direction
            lastTimestamp = timestamp
            smoothedVelocityState = 0.0
            ticksInCurrentBurst = 1
            return TickAnalysisResult(
                isFirstConsecutiveTick: true,
                didChangeDirection: false,
                rawIntervalSeconds: Self.resetIntervalSeconds,
                clampedIntervalSeconds: Self.resetIntervalSeconds,
                instantaneousTicksPerSecond: 0.0,
                smoothedVelocity: 0.0,
                consecutiveSwipeCount: consecutiveSwipes
            )
        }

        let dtRaw = timestamp - prevTime
        lastDirection = direction
        lastTimestamp = timestamp

        if dtRaw > Self.resetIntervalSeconds {
            // 判断上一轮连拨是否构成一次有效快速换指刷轮（供可选连拨动量增益使用）
            if dtRaw <= Self.maxMomentumCarryPauseSeconds,
               ticksInCurrentBurst >= Self.minBurstTicksForCarry,
               smoothedVelocityState >= Self.minBurstVelocityForCarry
            {
                consecutiveSwipes = min(consecutiveSwipes + 1, 16)
            } else {
                consecutiveSwipes = 0
            }

            smoothedVelocityState = 0.0
            ticksInCurrentBurst = 1

            return TickAnalysisResult(
                isFirstConsecutiveTick: true,
                didChangeDirection: false,
                rawIntervalSeconds: dtRaw,
                clampedIntervalSeconds: dtRaw,
                instantaneousTicksPerSecond: 0.0,
                smoothedVelocity: 0.0,
                consecutiveSwipeCount: consecutiveSwipes
            )
        }

        // 连续拨动窗口内（0 <= dtRaw <= 180ms）：应用 8ms 抗突发下限并执行 EWMA 递推
        let dtClamped = max(dtRaw, Self.minBurstIntervalSeconds)
        let vInstant = 1.0 / dtClamped
        let vHat = Self.ewmaAlpha * vInstant + (1.0 - Self.ewmaAlpha) * smoothedVelocityState
        smoothedVelocityState = vHat
        ticksInCurrentBurst += 1

        return TickAnalysisResult(
            isFirstConsecutiveTick: false,
            didChangeDirection: false,
            rawIntervalSeconds: dtRaw,
            clampedIntervalSeconds: dtClamped,
            instantaneousTicksPerSecond: vInstant,
            smoothedVelocity: vHat,
            consecutiveSwipeCount: consecutiveSwipes
        )
    }
}

// MARK: - 2. Michaelis-Menten 饱和步幅模型（空间轴与时间阻尼正交解耦）

public enum ScrollSensitivityModel {
    /// 单档饱和步幅参数：`s(v) = basePixels + gainPixels * (v / (v + halfVelocity))`
    public struct SaturationParameters: Equatable, Sendable {
        public let basePixels: Double
        public let gainPixels: Double
        public let halfVelocity: Double

        public init(basePixels: Double, gainPixels: Double, halfVelocity: Double) {
            self.basePixels = basePixels
            self.gainPixels = gainPixels
            self.halfVelocity = halfVelocity
        }
    }

    public static let defaultHalfVelocity: Double = 28.0
    public static let preciseHalfVelocity: Double = 42.0
    public static let momentumLinearSlope: Double = 0.40
    public static let maxMomentumMultiplier: Double = 3.0

    /// 空间步幅仅由 3 档速度预设与精准慢拨开关决定，消除模式耦合表：
    /// - Low: 24px 基准 + 48px 饱和增量（渐近上限 72px）
    /// - Medium: 36px 基准 + 84px 饱和增量（渐近上限 120px）
    /// - High: 52px 基准 + 128px 饱和增量（渐近上限 180px）
    public static func saturationParameters(
        preset: ScrollSpeedPreset,
        preciseLowSpeed: Bool
    ) -> SaturationParameters {
        let (rawBase, gain): (Double, Double) = switch preset {
        case .low:
            (24.0, 48.0)
        case .medium:
            (36.0, 84.0)
        case .high:
            (52.0, 128.0)
        }

        let effectiveBase = preciseLowSpeed ? (rawBase * 0.5) : rawBase
        let effectiveHalfV = preciseLowSpeed ? preciseHalfVelocity : defaultHalfVelocity
        return SaturationParameters(
            basePixels: effectiveBase,
            gainPixels: gain,
            halfVelocity: effectiveHalfV
        )
    }

    /// Michaelis-Menten 有界饱和响应曲线：`s(v_hat) = s_base + s_gain * v_hat / (v_hat + v_half)`
    public static func evaluateStepPixels(
        smoothedVelocity: Double,
        parameters: SaturationParameters
    ) -> Double {
        let v = smoothedVelocity.isFinite ? max(0.0, smoothedVelocity) : 0.0
        guard v > 0.0, parameters.halfVelocity > 0.0 else {
            return parameters.basePixels
        }
        let saturationRatio = v / (v + parameters.halfVelocity)
        return parameters.basePixels + parameters.gainPixels * saturationRatio
    }

    /// 温和有界线性连拨动量增益：`min(1.0 + 0.40 * n, 3.0)`（首发默认关闭，开启时硬封顶 3.0x）
    public static func flywheelMultiplier(
        mode: ScrollMode = .smoothHigh,
        consecutiveSwipes: Int
    ) -> Double {
        _ = mode
        guard consecutiveSwipes > 0 else { return 1.0 }
        let linearFactor = 1.0 + momentumLinearSlope * Double(consecutiveSwipes)
        return min(max(linearFactor, 1.0), maxMomentumMultiplier)
    }

    /// 计算当前这一格滚轮对应的目标像素数（恒为正整数 `>= 1`）
    public static func targetPixelsForTick(
        config: WheelGlideConfig,
        analysis: TickAnalysisResult,
        axis: ScrollAxis,
        optionPreciseOverride: Bool = false,
        controlFastPageOverride: Bool = false,
        viewportDimension: Double? = nil
    ) -> Int {
        let clampedMultiplier = WheelGlideConfig.sanitizeStepMultiplier(config.stepSizeMultiplier)
        let baselineDim = (axis == .vertical) ? 1080.0 : 1920.0
        let rawDim = viewportDimension ?? baselineDim
        let actualDim = (rawDim.isFinite && rawDim > 0) ? rawDim : baselineDim

        if optionPreciseOverride {
            let preciseParams = SaturationParameters(basePixels: 3.0, gainPixels: 9.0, halfVelocity: 35.0)
            let px = evaluateStepPixels(smoothedVelocity: analysis.smoothedVelocity, parameters: preciseParams) * clampedMultiplier
            return max(1, Int(min(px, Double(Int32.max)).rounded()))
        }

        if controlFastPageOverride {
            let halfPage = actualDim * 0.45 * clampedMultiplier
            return max(24, Int(min(halfPage, Double(Int32.max)).rounded()))
        }

        let params = saturationParameters(
            preset: config.speedPreset,
            preciseLowSpeed: config.preciseLowSpeed
        )
        let rawStep = evaluateStepPixels(
            smoothedVelocity: analysis.smoothedVelocity,
            parameters: params
        )

        let momentumBoost: Double
        if config.fastScrollFlywheel {
            momentumBoost = flywheelMultiplier(mode: config.mode, consecutiveSwipes: analysis.consecutiveSwipeCount)
        } else {
            momentumBoost = 1.0
        }

        let scaledPixels = min(rawStep * clampedMultiplier * momentumBoost, Double(Int32.max))
        return max(1, Int(scaledPixels.rounded()))
    }
}

// MARK: - 3. 解析粘性指数衰减运动学曲线（Viscous Exponential Decay Kinematics）

/// 基于牛顿线性粘性阻尼微分方程 `m * x''(t) + c * x'(t) = 0` 在有限时间窗口 `[0, T]` 归一化的精确解析轨迹：
///
/// `x(t) = D * (1 - exp(-t / tau)) / (1 - exp(-T / tau))`
///
/// 核心数学性质：
/// 1. 起点精确对齐：`x(0) = 0`；
/// 2. 终点精确收敛：`x(T) = D`（零截断跳变）；
/// 3. 全程严格单调凹递增：`v(t) = dx/dt > 0` 且 `dv/dt = -v(t)/tau < 0`，首帧瞬时响应快、尾段指数柔顺收尾。
public struct ViscousDampingCurve: Equatable, Sendable {
    public static let regularTimeConstant: Double = 0.045   // 45 ms
    public static let regularDuration: Double = 0.160       // 160 ms
    public static let dampedTimeConstant: Double = 0.085    // 85 ms
    public static let dampedDuration: Double = 0.320        // 320 ms

    public let totalDistance: Double
    public let tau: Double
    public let duration: Double
    private let normalizationDenominator: Double

    public init(
        distance: Double,
        mode: ScrollMode
    ) {
        let clampedDist = distance.isFinite ? max(0.0, distance) : 0.0
        self.totalDistance = clampedDist

        guard clampedDist > 0 else {
            self.tau = Self.regularTimeConstant
            self.duration = 0.0
            self.normalizationDenominator = 1.0
            return
        }

        switch mode {
        case .linear:
            self.tau = 0.010
            self.duration = 0.0
            self.normalizationDenominator = 1.0

        case .smoothRegular:
            self.tau = Self.regularTimeConstant
            self.duration = Self.regularDuration
            self.normalizationDenominator = 1.0 - exp(-Self.regularDuration / Self.regularTimeConstant)

        case .smoothHigh:
            self.tau = Self.dampedTimeConstant
            self.duration = Self.dampedDuration
            self.normalizationDenominator = 1.0 - exp(-Self.dampedDuration / Self.dampedTimeConstant)
        }
    }

    /// 计算 `elapsed` 秒时刻的累计位移 `x(t) in [0, totalDistance]`
    public func position(at elapsed: Double) -> Double {
        guard totalDistance > 0, duration > 0, tau > 0, normalizationDenominator > 1e-12 else {
            return totalDistance
        }
        if !elapsed.isFinite || elapsed <= 0.0 {
            return 0.0
        }
        if elapsed >= duration {
            return totalDistance
        }
        let numerator = 1.0 - exp(-elapsed / tau)
        let ratio = min(max(numerator / normalizationDenominator, 0.0), 1.0)
        return totalDistance * ratio
    }

    /// 计算 `elapsed` 秒时刻的解析瞬时速度 `v(t) = dx/dt`（单位：px/s）
    public func velocity(at elapsed: Double) -> Double {
        guard totalDistance > 0,
              duration > 0,
              tau > 0,
              normalizationDenominator > 1e-12,
              elapsed.isFinite,
              elapsed >= 0.0,
              elapsed < duration
        else {
            return 0.0
        }
        return (totalDistance / (tau * normalizationDenominator)) * exp(-elapsed / tau)
    }
}
