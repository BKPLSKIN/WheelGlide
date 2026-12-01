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

    /// 零隐私相对年龄种子（仅保留距录制起点 `<= 500ms` 内的短期拨速与换指状态，绝不导出系统绝对开机时长）
    public struct RelativeSeed: Codable, Equatable, Sendable {
        public var ageBeforeAnchorNs: UInt64
        public var directionAxis: ScrollAxis
        public var directionSign: Int
        public var smoothedVelocity: Double
        public var ticksInCurrentBurst: Int
        public var consecutiveSwipes: Int

        public init(
            ageBeforeAnchorNs: UInt64,
            directionAxis: ScrollAxis,
            directionSign: Int,
            smoothedVelocity: Double,
            ticksInCurrentBurst: Int,
            consecutiveSwipes: Int
        ) {
            self.ageBeforeAnchorNs = ageBeforeAnchorNs
            self.directionAxis = directionAxis
            self.directionSign = directionSign >= 0 ? 1 : -1
            self.smoothedVelocity = smoothedVelocity.isFinite ? max(0.0, smoothedVelocity) : 0.0
            self.ticksInCurrentBurst = max(0, ticksInCurrentBurst)
            self.consecutiveSwipes = max(0, min(consecutiveSwipes, 16))
        }
    }

    public init() {}

    /// 导出相对于 `anchorSeconds`（如录制起点硬件/单调时刻）的热态测速种子；超过 500ms 静息自动归为 `nil`（等价全新冷态）
    public func exportRelativeSeed(atAnchorSeconds anchorSeconds: Double) -> RelativeSeed? {
        guard let lastTime = lastTimestamp,
              let lastDir = lastDirection,
              lastTime.isFinite,
              anchorSeconds.isFinite
        else {
            return nil
        }
        let ageSec = anchorSeconds - lastTime
        guard ageSec >= 0.0, ageSec <= Self.maxMomentumCarryPauseSeconds else {
            return nil
        }
        let ageNs = UInt64((ageSec * 1_000_000_000.0).rounded())
        return RelativeSeed(
            ageBeforeAnchorNs: ageNs,
            directionAxis: lastDir.axis,
            directionSign: lastDir.sign,
            smoothedVelocity: smoothedVelocityState,
            ticksInCurrentBurst: ticksInCurrentBurst,
            consecutiveSwipes: consecutiveSwipes
        )
    }

    public mutating func restore(from seed: RelativeSeed?, anchorSeconds: Double) {
        guard let seed, anchorSeconds.isFinite else {
            resetAll()
            return
        }
        let ageSec = Double(seed.ageBeforeAnchorNs) * 1e-9
        lastTimestamp = anchorSeconds - ageSec
        lastDirection = ScrollDirection(axis: seed.directionAxis, sign: seed.directionSign)
        smoothedVelocityState = seed.smoothedVelocity
        ticksInCurrentBurst = seed.ticksInCurrentBurst
        consecutiveSwipes = seed.consecutiveSwipes
    }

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

    /// 自定义连续 `(tau, duration)` 参数构造器（用于自由飞轮自适应几何插值压缩与手指按停急刹曲线）
    public init(
        distance: Double,
        tau: Double,
        duration: Double
    ) {
        let clampedDist = distance.isFinite ? max(0.0, distance) : 0.0
        self.totalDistance = clampedDist
        guard clampedDist > 0,
              tau.isFinite,
              duration.isFinite,
              tau > 0,
              duration > 0
        else {
            self.tau = Self.regularTimeConstant
            self.duration = 0.0
            self.normalizationDenominator = 1.0
            return
        }
        self.tau = tau
        self.duration = duration
        let denom = 1.0 - exp(-duration / tau)
        self.normalizationDenominator = denom > 1e-12 ? denom : 1.0
    }

    public static func baseParameters(for mode: ScrollMode) -> (tau: Double, duration: Double) {
        switch mode {
        case .linear:
            return (0.010, 0.0)
        case .smoothRegular:
            return (regularTimeConstant, regularDuration)
        case .smoothHigh:
            return (dampedTimeConstant, dampedDuration)
        }
    }

    /// 计算使新曲线初速度 `v_new(0) == v0` 所需的匹配总距离：`D = v0 * tau * (1 - exp(-T / tau))`
    public static func velocityMatchedDistance(
        v0: Double,
        tau: Double,
        duration: Double
    ) -> Double {
        guard v0.isFinite, v0 > 0, tau.isFinite, duration.isFinite, tau > 0, duration > 0 else {
            return 0.0
        }
        return v0 * tau * (1.0 - exp(-duration / tau))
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

// MARK: - 4. MagSpeed 自由飞轮分簇抗合包识别器与平滑短阻尼急刹物理模型

public enum WheelInputSourceKind: UInt8, Codable, Equatable, Sendable {
    case verticalWheel = 0
    case horizontalThumbwheel = 1
    case shiftRedirectedVertical = 2
}

/// 零堆分配、抗 BLE 15ms 无线合包抖动的自由飞轮迟滞状态机：
/// - 将 `<= 2ms` 背靠背到达的蓝牙合包归入同一无线交付簇 `(firstTime, count)`，仅在跨度 `>= 15ms` 且 `>= 3` 簇时计算真实持续拨速；
/// - 迟滞武装：同源同向连续 `>= 8` 格、分簇速率 `>= 75 ticks/s` 且相邻簇最大间隔 `<= 30ms` 时进入 `.freeSpin`（普通 3~6 格快刷及换指空档 100% 免疫）；
/// - 迟滞退出：分簇速率 `< 45 ticks/s` 或间隔 `> 180ms` 或反向时退回 `.ratchet`；
/// - 手指按停检测：`.freeSpin` 态下帧时钟距末次刻度超过 `clamp(2.5 / f + 12ms, 24ms, 48ms)` 时判定手指按住滚轮，立即转入急刹收敛。
public struct FreeSpinDetector: Equatable, Sendable {
    public struct Tuning: Equatable, Sendable {
        public var clusterMergeWindowSeconds: Double = 0.002
        public var minFrequencySpanSeconds: Double = 0.015
        public var frequencyWindowSeconds: Double = 0.160
        public var enterMinTicks: Int = 8
        public var enterFrequency: Double = 75.0
        public var enterMaxClusterGapSeconds: Double = 0.030
        public var exitFrequency: Double = 45.0
        public var idleResetSeconds: Double = 0.180
        public var engageRampDurationSeconds: Double = 0.004
        public var disengageRampDurationSeconds: Double = 0.040
        public var catchGapFactor: Double = 2.5
        public var catchGapBiasSeconds: Double = 0.012
        public var catchGapMinSeconds: Double = 0.024
        public var catchGapMaxSeconds: Double = 0.048

        public init() {}
    }

    public enum State: UInt8, Codable, Equatable, Sendable {
        case ratchet = 0
        case freeSpin = 1
        case caught = 2
    }

    private struct ClusterSample: Equatable, Sendable {
        var firstTimestamp: Double = 0.0
        var tickCount: Int32 = 0
    }

    /// 16 槽内联环形数组（纯栈值类型，零堆分配、零 COW 原子开销）
    private struct InlineClusterRing: Equatable, Sendable {
        static let capacity = 16
        var s0 = ClusterSample(); var s1 = ClusterSample(); var s2 = ClusterSample(); var s3 = ClusterSample()
        var s4 = ClusterSample(); var s5 = ClusterSample(); var s6 = ClusterSample(); var s7 = ClusterSample()
        var s8 = ClusterSample(); var s9 = ClusterSample(); var s10 = ClusterSample(); var s11 = ClusterSample()
        var s12 = ClusterSample(); var s13 = ClusterSample(); var s14 = ClusterSample(); var s15 = ClusterSample()

        subscript(index: Int) -> ClusterSample {
            get {
                switch index & 15 {
                case 0: return s0; case 1: return s1; case 2: return s2; case 3: return s3
                case 4: return s4; case 5: return s5; case 6: return s6; case 7: return s7
                case 8: return s8; case 9: return s9; case 10: return s10; case 11: return s11
                case 12: return s12; case 13: return s13; case 14: return s14; default: return s15
                }
            }
            set {
                switch index & 15 {
                case 0: s0 = newValue; case 1: s1 = newValue; case 2: s2 = newValue; case 3: s3 = newValue
                case 4: s4 = newValue; case 5: s5 = newValue; case 6: s6 = newValue; case 7: s7 = newValue
                case 8: s8 = newValue; case 9: s9 = newValue; case 10: s10 = newValue; case 11: s11 = newValue
                case 12: s12 = newValue; case 13: s13 = newValue; case 14: s14 = newValue; default: s15 = newValue
                }
            }
        }
    }

    public let tuning: Tuning
    public private(set) var state: State = .ratchet
    public private(set) var effectiveFrequency: Double = 0.0
    public private(set) var consecutiveTicks: Int = 0
    public private(set) var lastTickTimestamp: Double = -.infinity

    private var ring = InlineClusterRing()
    private var head: Int = 0
    private var clusterCount: Int = 0
    private var sign: Int = 0
    private var sourceKind: WheelInputSourceKind?
    private var rampOriginTimestamp: Double = 0.0
    private var rampStartValue: Double = 0.0
    private var rampTargetValue: Double = 0.0

    public init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    public mutating func reset() {
        state = .ratchet
        effectiveFrequency = 0.0
        consecutiveTicks = 0
        lastTickTimestamp = -.infinity
        head = 0
        clusterCount = 0
        sign = 0
        sourceKind = nil
        rampOriginTimestamp = 0.0
        rampStartValue = 0.0
        rampTargetValue = 0.0
    }

    public mutating func recordTick(
        sign newSign: Int,
        source: WheelInputSourceKind = .verticalWheel,
        at timestamp: Double
    ) {
        guard timestamp.isFinite, newSign != 0 else { return }
        let normalizedSign = newSign > 0 ? 1 : -1
        let gapSinceLastTick = timestamp - lastTickTimestamp

        // 方向反转、物理源切换、超过 180ms 静息、时间逆序或刚经历按停急刹 -> 硬归零重置（绝不残留旧飞轮斜坡压扁首格棘轮！）
        if normalizedSign != sign
            || (sourceKind != nil && sourceKind != source)
            || !(gapSinceLastTick >= 0.0)
            || gapSinceLastTick > tuning.idleResetSeconds
            || state == .caught
        {
            state = .ratchet
            rampStartValue = 0.0
            rampTargetValue = 0.0
            rampOriginTimestamp = timestamp
            sign = normalizedSign
            sourceKind = source
            head = 0
            clusterCount = 0
            consecutiveTicks = 0
            effectiveFrequency = 0.0
        } else if state != .freeSpin && gapSinceLastTick > tuning.enterMaxClusterGapSeconds {
            // 未进入飞轮前若出现 > 30ms 空档（如手指换指再刷），重新起算连续高速串，同时硬清零残留斜坡
            rampStartValue = 0.0
            rampTargetValue = 0.0
            rampOriginTimestamp = timestamp
            head = 0
            clusterCount = 0
            consecutiveTicks = 0
            effectiveFrequency = 0.0
        }

        var formedNewCluster = true
        if clusterCount > 0 {
            let latestIdx = (head - 1 + InlineClusterRing.capacity) & 15
            let latest = ring[latestIdx]
            if timestamp - latest.firstTimestamp <= tuning.clusterMergeWindowSeconds {
                // 同一 BLE 无线窗口内的突发合包：累加包数，绝不新建簇虚抬频率
                var updated = latest
                updated.tickCount += 1
                ring[latestIdx] = updated
                formedNewCluster = false
            }
        }

        if formedNewCluster {
            ring[head] = ClusterSample(firstTimestamp: timestamp, tickCount: 1)
            head = (head + 1) & 15
            clusterCount = min(clusterCount + 1, InlineClusterRing.capacity)
        }

        lastTickTimestamp = timestamp
        consecutiveTicks += 1

        // 仅在有 >= 3 个簇且首尾跨度 >= 15ms 时更新可信分簇速率（簇内追加包保持已验证速率稳定）
        if let measured = computeClusteredFrequency(endingAt: timestamp) {
            effectiveFrequency = measured
        }

        switch state {
        case .ratchet, .caught:
            if consecutiveTicks >= tuning.enterMinTicks,
               effectiveFrequency >= tuning.enterFrequency,
               let maxGap = maxClusterGapInWindow(endingAt: timestamp),
               maxGap <= tuning.enterMaxClusterGapSeconds
            {
                // 已经历 >= 8 格持续 >= 75Hz 高速确认，进入飞轮态立即赋予短尾收敛保证（防第 8 格即停拖尾超 50ms）
                state = .freeSpin
                rampStartValue = 1.0
                rampTargetValue = 1.0
                rampOriginTimestamp = timestamp
            }

        case .freeSpin:
            if gapSinceLastTick > tuning.enterMaxClusterGapSeconds
                || (formedNewCluster && effectiveFrequency > 0.0 && effectiveFrequency < tuning.exitFrequency)
            {
                // 若已经停顿超过 30ms 再慢拨一格，立即按棘轮处理（避免退出当格仍套 32ms 短阻尼）；连续减速则走退坡过渡
                if gapSinceLastTick > tuning.enterMaxClusterGapSeconds {
                    state = .ratchet
                    rampStartValue = 0.0
                    rampTargetValue = 0.0
                    rampOriginTimestamp = timestamp
                } else {
                    transition(to: .ratchet, at: timestamp)
                }
            }
        }
    }

    /// 自适应手指按停判定阈值：`clamp(2.5 / f + 12ms, 24ms, 48ms)`
    public func catchGapSeconds() -> Double {
        let f = max(effectiveFrequency, 1.0)
        let raw = tuning.catchGapFactor / f + tuning.catchGapBiasSeconds
        return min(max(raw, tuning.catchGapMinSeconds), tuning.catchGapMaxSeconds)
    }

    /// 在帧定时器中轮询：若处于自由飞轮态且间隙突超 `catchGapSeconds()`，判定手指按停并触发急刹
    public mutating func pollFingerCatch(at timestamp: Double) -> Bool {
        guard state == .freeSpin, timestamp.isFinite else { return false }
        guard (timestamp - lastTickTimestamp) > catchGapSeconds() else { return false }
        // 锁定短阻尼态并标记已按停，供轴通道切换至急刹曲线
        state = .caught
        head = 0
        clusterCount = 0
        consecutiveTicks = 0
        return true
    }

    /// 连续斜坡投入度 `u(t) in [0, 1]`（无阶跃平滑过渡）
    public func engagement(at timestamp: Double) -> Double {
        if state == .caught {
            return 1.0
        }
        guard timestamp.isFinite else { return rampTargetValue }
        let dt = max(0.0, timestamp - rampOriginTimestamp)
        let duration = rampTargetValue >= rampStartValue
            ? tuning.engageRampDurationSeconds
            : tuning.disengageRampDurationSeconds
        guard duration > 1e-6 else { return rampTargetValue }
        let progress = min(max(dt / duration, 0.0), 1.0)
        return rampStartValue + (rampTargetValue - rampStartValue) * progress
    }

    /// Hermite C1 平滑几何插值权重 `w(t) = u^2 * (3 - 2u) in [0, 1]`
    public func interpolationWeight(at timestamp: Double) -> Double {
        let u = min(max(engagement(at: timestamp), 0.0), 1.0)
        return u * u * (3.0 - 2.0 * u)
    }

    private mutating func transition(to newState: State, at timestamp: Double) {
        let current = engagement(at: timestamp)
        rampStartValue = current
        rampOriginTimestamp = timestamp
        rampTargetValue = (newState == .freeSpin || newState == .caught) ? 1.0 : 0.0
        state = newState
    }

    private func computeClusteredFrequency(endingAt now: Double) -> Double? {
        guard clusterCount >= 3 else { return nil }
        let newestIdx = (head - 1 + InlineClusterRing.capacity) & 15
        let newestCluster = ring[newestIdx]

        var oldestIdx = newestIdx
        var validClusters = 1
        var deliveredBeforeNewest = 0

        for step in 1..<clusterCount {
            let idx = (head - 1 - step + InlineClusterRing.capacity) & 15
            let candidate = ring[idx]
            if (now - candidate.firstTimestamp) > tuning.frequencyWindowSeconds && validClusters >= 3 {
                break
            }
            oldestIdx = idx
            validClusters += 1
            deliveredBeforeNewest += Int(candidate.tickCount)
        }

        guard validClusters >= 3 else { return nil }
        let oldestCluster = ring[oldestIdx]
        let span = newestCluster.firstTimestamp - oldestCluster.firstTimestamp
        guard span >= tuning.minFrequencySpanSeconds, deliveredBeforeNewest > 0 else {
            return nil
        }
        return min(Double(deliveredBeforeNewest) / span, 400.0)
    }

    private func maxClusterGapInWindow(endingAt now: Double) -> Double? {
        guard clusterCount >= 2 else { return nil }
        var maxGap = 0.0
        var prevTime: Double?

        for step in 0..<clusterCount {
            let idx = (head - 1 - step + InlineClusterRing.capacity) & 15
            let sample = ring[idx]
            if step >= 2 && (now - sample.firstTimestamp) > tuning.frequencyWindowSeconds {
                break
            }
            if let prev = prevTime {
                maxGap = max(maxGap, prev - sample.firstTimestamp)
            }
            prevTime = sample.firstTimestamp
        }
        return prevTime != nil ? maxGap : nil
    }
}

public enum FreeSpinPhysics {
    /// 自由飞轮稳态短尾参数：`(10ms, 32ms)`（从 `smoothHigh` 的 `(85ms, 320ms)` 正参数几何插值连续压缩）
    public static let shortTimeConstant: Double = 0.010 // 10 ms
    public static let shortDuration: Double = 0.032     // 32 ms

    /// 手指按停急刹曲线参数：`(6ms, 16ms)`，保证从检出时刻起 `< 20ms`（距末次刻度 `< 45ms`）干净收敛闭合
    public static let catchBrakeTimeConstant: Double = 0.006
    public static let catchBrakeDuration: Double = 0.016

    public static let softCapKneeFrequency: Double = 65.0
    public static let maxThroughputPixelsPerSecond: Double = 9200.0

    /// 正参数几何插值：`tau_eff = tau_0 * (10ms / tau_0)^w`, `T_eff = T_0 * (32ms / T_0)^w`
    public static func interpolatedCurveParameters(
        for mode: ScrollMode,
        weight: Double
    ) -> (tau: Double, duration: Double) {
        let base = ViscousDampingCurve.baseParameters(for: mode)
        guard base.duration > 0, base.tau > 0 else {
            return base
        }
        let w = min(max(weight, 0.0), 1.0)
        guard w > 1e-6 else {
            return base
        }
        let targetTau = min(shortTimeConstant, base.tau)
        let targetDuration = min(shortDuration, base.duration)
        let tauEff = base.tau * pow(targetTau / base.tau, w)
        let durEff = base.duration * pow(targetDuration / base.duration, w)
        return (tauEff, durEff)
    }

    /// 速度域 `tanh` C1 连续软上限增益因子 `G in [0.05, 1.0]`，抑制超高频飞轮像素吞吐失控
    public static func velocitySoftCapGain(
        frequency: Double,
        normalStepPixels: Double,
        preset: ScrollSpeedPreset,
        preciseLowSpeed: Bool,
        stepSizeMultiplier: Double,
        engagement: Double
    ) -> Double {
        let e = min(max(engagement, 0.0), 1.0)
        guard frequency > 0, normalStepPixels > 0, e > 1e-4 else {
            return 1.0
        }
        let params = ScrollSensitivityModel.saturationParameters(
            preset: preset,
            preciseLowSpeed: preciseLowSpeed
        )
        let clampedMult = WheelGlideConfig.sanitizeStepMultiplier(stepSizeMultiplier)
        let vRaw = frequency * normalStepPixels
        let kneeStep = ScrollSensitivityModel.evaluateStepPixels(
            smoothedVelocity: softCapKneeFrequency,
            parameters: params
        ) * clampedMult
        let vKnee = softCapKneeFrequency * kneeStep
        let vCap = max(vKnee + 500.0, maxThroughputPixelsPerSecond * max(0.6, min(clampedMult, 2.0)))

        guard vRaw > vKnee, vCap > vKnee else {
            return 1.0
        }
        let span = vCap - vKnee
        let compressedV = vKnee + span * tanh((vRaw - vKnee) / span)
        let blendedV = vRaw - e * (vRaw - compressedV)
        return min(max(blendedV / vRaw, 0.05), 1.0)
    }
}
