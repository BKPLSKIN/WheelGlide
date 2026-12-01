import CoreGraphics
import Foundation

// MARK: - 编译期互斥合成相位与线上相位状态

public enum GesturePhase: UInt32, Codable, Equatable, Sendable {
    case began = 1
    case changed = 2
    case ended = 4
    case cancelled = 8
    case mayBegin = 128
}

public enum MomentumPhase: UInt32, Codable, Equatable, Sendable {
    case begin = 1
    case continuing = 2
    case end = 3
}

/// 编译期保证 `scrollPhase` 与 `momentumPhase` 严格互斥（非法双非零组合在类型层面不可构造）
public enum SyntheticFramePhase: Codable, Equatable, Sendable {
    case unphased
    case gesture(GesturePhase)
    case momentum(MomentumPhase)

    public var scrollPhaseRaw: UInt32 {
        if case .gesture(let p) = self { return p.rawValue }
        return 0
    }

    public var momentumPhaseRaw: UInt32 {
        if case .momentum(let p) = self { return p.rawValue }
        return 0
    }
}

/// 已经实际向宿主提交、尚未闭合的线上手势/惯性相位状态
public enum WirePhaseState: String, Codable, Equatable, Sendable {
    case idle
    case gesture
    case momentum
}

public enum PixelDropReason: String, Codable, Equatable, Sendable {
    case crossAxisCatch
    case reverseBrake
    case freeSpinCatch
    case modeOrModifierChange
    case externalSeal
}

public enum CrossAxisMomentumPolicy: String, Codable, CaseIterable, Equatable, Sendable {
    /// 一轴处于惯性阶段时另一轴突发新刻度：先发 `MomentumEnd(0,0)` 截断旧轴残量，紧跟发新轴 `Began`（防 Chromium Mac scroll rails 方向锁死）
    case catchOtherAxis
    /// 保留旧轴惯性残量并入新手势（可选供特殊双轴设备使用）
    case carry
}

// MARK: - 原始输入与分类结果

public struct RawScrollEventInput: Equatable, Sendable {
    public var isContinuous: Int64
    public var scrollPhase: Int64
    public var momentumPhase: Int64
    public var tabletDeviceID: Int64
    public var pointDeltaAxis1: Int64
    public var pointDeltaAxis2: Int64
    public var lineDeltaAxis1: Int64
    public var lineDeltaAxis2: Int64
    public var fixedPtDeltaAxis1: Double
    public var fixedPtDeltaAxis2: Double
    public var flagsRawValue: UInt64
    /// 动画帧驱动主时钟（秒，与帧定时器同源）
    public var timestampSeconds: Double
    /// 硬件 `CGEvent.timestamp`（秒，纳秒乘 `1e-9`）；未显式提供时默认回退至 `timestampSeconds`
    public var hardwareTimestampSeconds: Double?
    public var eventSourceUserData: Int64

    public var effectiveHardwareTimestampSeconds: Double {
        if let hw = hardwareTimestampSeconds, hw.isFinite, hw >= 0 {
            return hw
        }
        return timestampSeconds
    }

    public init(
        isContinuous: Int64 = 0,
        scrollPhase: Int64 = 0,
        momentumPhase: Int64 = 0,
        tabletDeviceID: Int64 = 0,
        pointDeltaAxis1: Int64 = 0,
        pointDeltaAxis2: Int64 = 0,
        lineDeltaAxis1: Int64 = 0,
        lineDeltaAxis2: Int64 = 0,
        fixedPtDeltaAxis1: Double = 0.0,
        fixedPtDeltaAxis2: Double = 0.0,
        flagsRawValue: UInt64 = 0,
        timestampSeconds: Double,
        hardwareTimestampSeconds: Double? = nil,
        eventSourceUserData: Int64 = 0
    ) {
        self.isContinuous = isContinuous
        self.scrollPhase = scrollPhase
        self.momentumPhase = momentumPhase
        self.tabletDeviceID = tabletDeviceID
        self.pointDeltaAxis1 = pointDeltaAxis1
        self.pointDeltaAxis2 = pointDeltaAxis2
        self.lineDeltaAxis1 = lineDeltaAxis1
        self.lineDeltaAxis2 = lineDeltaAxis2
        self.fixedPtDeltaAxis1 = fixedPtDeltaAxis1
        self.fixedPtDeltaAxis2 = fixedPtDeltaAxis2
        self.flagsRawValue = flagsRawValue
        self.timestampSeconds = timestampSeconds
        self.hardwareTimestampSeconds = hardwareTimestampSeconds
        self.eventSourceUserData = eventSourceUserData
    }
}

public enum ScrollEventClassification: Equatable, Sendable {
    case ownSynthetic
    case engineDisabled
    case passThroughContinuous
    case passThroughEmpty
    case passThroughExcludedApp(bundleID: String)
    case interceptDiscrete(rawDirection: ScrollDirection)
}

// MARK: - 合成输出动作与侧键映射

public enum VirtualKeyCode {
    public static let ansiEqualPlus: CGKeyCode = 0x18    // '=' / '+'
    public static let ansiMinus: CGKeyCode = 0x1B        // '-'
    public static let ansiRightBracket: CGKeyCode = 0x1E // ']'
    public static let ansiLeftBracket: CGKeyCode = 0x21  // '['
    public static let leftArrow: CGKeyCode = 0x7B        // 123 ('←')
    public static let rightArrow: CGKeyCode = 0x7C       // 124 ('→')
}

public enum SyntheticEventOutput: Equatable, Sendable {
    case lineScroll(
        pixelY: Int32,
        pixelX: Int32,
        lineY: Int32,
        lineX: Int32,
        isDirectionInverted: Bool,
        flagsRawValue: UInt64
    )
    case pixelScroll(
        pixelY: Int32,
        pixelX: Int32,
        scrollPhaseRaw: UInt32,
        momentumPhaseRaw: UInt32,
        isDirectionInverted: Bool,
        flagsRawValue: UInt64
    )
    case keyShortcut(
        keyCode: CGKeyCode,
        flagsRawValue: UInt64
    )

    static func phasedPixel(
        dy: Int32,
        dx: Int32,
        phase: SyntheticFramePhase,
        isDirectionInverted: Bool,
        flagsRawValue: UInt64
    ) -> SyntheticEventOutput {
        .pixelScroll(
            pixelY: dy,
            pixelX: dx,
            scrollPhaseRaw: phase.scrollPhaseRaw,
            momentumPhaseRaw: phase.momentumPhaseRaw,
            isDirectionInverted: isDirectionInverted,
            flagsRawValue: flagsRawValue
        )
    }
}

public enum SideButtonDisposition: Equatable, Sendable {
    case passThrough
    case swallowOnly
    case emitShortcut(keyCode: CGKeyCode, flagsRawValue: UInt64)
}

public enum SideButtonRouter {
    /// 经过逐一按键语义验证的显式宿主白名单（严禁使用 `com.apple.*` 通配，防止在 Xcode/文本编辑器中误触发代码反缩进）
    public static let commandBracketApps: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.apple.finder",
        "com.apple.systempreferences",
        "com.apple.AppStore",
        "com.apple.Preview"
    ]

    public static let optionCommandBracketApps: Set<String> = [
        "com.apple.Notes",
        "com.apple.freeform"
    ]

    public static let xcodeBundleID = "com.apple.dt.Xcode"

    /// 无状态单事件分发判定（纯函数契约）
    public static func route(
        buttonNumber: Int64,
        isMouseDown: Bool,
        config: WheelGlideConfig,
        frontmostBundleID: String?
    ) -> SideButtonDisposition {
        guard config.isEnabled, config.sideButtonsBackForward else {
            return .passThrough
        }
        guard buttonNumber == 3 || buttonNumber == 4 else {
            return .passThrough
        }
        if let bundleID = frontmostBundleID, !bundleID.isEmpty, config.excludedBundleIDs.contains(bundleID) {
            return .passThrough
        }
        guard let bundleID = frontmostBundleID, !bundleID.isEmpty else {
            return .passThrough
        }

        guard shouldTranslateToKeyboardShortcut(bundleID: bundleID) else {
            // 浏览器（Chrome / Firefox / Arc）与跨平台编辑器（VS Code / Cursor）及未知应用一律安全原样放行 Button 4/5
            return .passThrough
        }

        guard isMouseDown else {
            return .swallowOnly
        }

        return shortcutDisposition(forButtonNumber: buttonNumber, bundleID: bundleID)
    }

    public static func shortcutDisposition(forButtonNumber buttonNumber: Int64, bundleID: String) -> SideButtonDisposition {
        let isBack = (buttonNumber == 3)

        if bundleID == xcodeBundleID {
            // Xcode 导航后退/前进为 ⌃⌘← (keyCode 123) / ⌃⌘→ (keyCode 124)，绝不可发 ⌘[ 反缩进
            let arrowKey = isBack ? VirtualKeyCode.leftArrow : VirtualKeyCode.rightArrow
            let flags = CGEventFlags.maskControl.union(.maskCommand).rawValue
            return .emitShortcut(keyCode: arrowKey, flagsRawValue: flags)
        }

        if optionCommandBracketApps.contains(bundleID) {
            let bracketKey = isBack ? VirtualKeyCode.ansiLeftBracket : VirtualKeyCode.ansiRightBracket
            let flags = CGEventFlags.maskAlternate.union(.maskCommand).rawValue
            return .emitShortcut(keyCode: bracketKey, flagsRawValue: flags)
        }

        if commandBracketApps.contains(bundleID) {
            let bracketKey = isBack ? VirtualKeyCode.ansiLeftBracket : VirtualKeyCode.ansiRightBracket
            let flags = CGEventFlags.maskCommand.rawValue
            return .emitShortcut(keyCode: bracketKey, flagsRawValue: flags)
        }

        return .passThrough
    }

    public static func shouldTranslateToKeyboardShortcut(bundleID: String) -> Bool {
        bundleID == xcodeBundleID
            || commandBracketApps.contains(bundleID)
            || optionCommandBracketApps.contains(bundleID)
    }
}

/// 有状态侧键配对追踪器：
/// 确保在按下侧键（Down）与抬起侧键（Up）之间发生前台应用切换或设置变更时，
/// 只有确实被吞掉的 Down 才会吞掉配对的 Up，孤立或原样放行的 Down 对应的 Up 绝不误吞。
public struct SideButtonStateTracker: Equatable, Sendable {
    private var swallowedButtonsMask: UInt8 = 0

    public init() {}

    public mutating func reset() {
        swallowedButtonsMask = 0
    }

    public mutating func handleEvent(
        buttonNumber: Int64,
        isMouseDown: Bool,
        config: WheelGlideConfig,
        frontmostBundleID: String?
    ) -> SideButtonDisposition {
        guard let bit = Self.maskBit(for: buttonNumber) else {
            return .passThrough
        }

        if isMouseDown {
            let decision = SideButtonRouter.route(
                buttonNumber: buttonNumber,
                isMouseDown: true,
                config: config,
                frontmostBundleID: frontmostBundleID
            )
            switch decision {
            case .emitShortcut, .swallowOnly:
                swallowedButtonsMask |= bit
            case .passThrough:
                swallowedButtonsMask &= ~bit
            }
            return decision
        } else {
            let wasSwallowedOnDown = (swallowedButtonsMask & bit) != 0
            swallowedButtonsMask &= ~bit
            return wasSwallowedOnDown ? .swallowOnly : .passThrough
        }
    }

    /// 若合成快捷键 CGEvent 构造失败需要回退原样放行时调用
    public mutating func rollbackSwallowedDown(buttonNumber: Int64) {
        guard let bit = Self.maskBit(for: buttonNumber) else { return }
        swallowedButtonsMask &= ~bit
    }

    private static func maskBit(for buttonNumber: Int64) -> UInt8? {
        switch buttonNumber {
        case 3: return 1 << 0
        case 4: return 1 << 1
        default: return nil
        }
    }
}

// MARK: - 滚轮修正核心状态机（v1.1：X/Y 双轴独立通道 + 统一互斥相位协调器 + 半帧门防超频）

public struct ScrollEventHandlingOutcome: Equatable, Sendable {
    public let classification: ScrollEventClassification
    public let shouldSwallowOriginal: Bool
    public let immediateOutputs: [SyntheticEventOutput]
    public let scheduledTargetPixelsY: Int32
    public let scheduledTargetPixelsX: Int32
    public let ticksPerSecond: Double
    public let wasInstantReverseStop: Bool
    public let needsFrameTimer: Bool
}

public struct ScrollEngineStateMachine: Equatable, Sendable {
    /// 64 位自合成事件防重入标识常量（"WHLGLIDE"）
    public static let syntheticUserDataMagic: Int64 = 0x5748_4C47_4C49_4445
    /// 手势期最短保持时长（120ms），越过此阈值后在 `smoothHigh` 模式下移交至 `CGMomentumScrollPhase`
    public static let minGesturePhaseDuration: Double = 0.120
    public static let minZoomRepeatInterval: Double = 0.035
    /// MX Master 自由飞轮防暴冲硬上限：任意时刻未释放累计目标像素严格不超过 `2.5 × 视口尺寸`
    public static let maxPendingViewportMultiple: Double = 2.5

    public enum PhaseLifecycle: Equatable, Sendable {
        case idle
        case continuousUnphased
        case gesturePendingBegan
        case gestureActive
        case momentumActive
    }

    private enum ScrollModifierIntent: Equatable, Sendable {
        case normal
        case optionPrecise
        case controlFastPage
    }

    private static let preservedStandardModifierMask: CGEventFlags = [
        .maskAlphaShift,
        .maskShift,
        .maskControl,
        .maskAlternate,
        .maskCommand
    ]

    /// 单轴运动学与整数预算状态（维持恒等式：`curve.totalDistance - lastCurvePosition + pendingEarnedFloat + accumulator.remainder == Double(remainingPixels)`）
    private struct AxisMotionState: Equatable, Sendable {
        var sign: Int = 0
        var curve: ViscousDampingCurve = ViscousDampingCurve(distance: 0, mode: .linear)
        var originTimestamp: Double = 0.0
        var lastCurvePosition: Double = 0.0
        var pendingEarnedFloat: Double = 0.0
        var targetTotalPixels: Int = 0
        var emittedTotalPixels: Int = 0

        var hasRemainingWork: Bool {
            sign != 0 && targetTotalPixels > emittedTotalPixels && curve.duration > 0
        }

        var remainingPixels: Int {
            guard hasRemainingWork else { return 0 }
            return max(0, targetTotalPixels - emittedTotalPixels)
        }
    }

    /// 完全独立的单轴物理通道（Y 轴与 X 轴互不污染累加器首步标志、测速器与飞轮检测器）
    private struct IndependentAxisChannel: Equatable, Sendable {
        let axis: ScrollAxis
        var motion = AxisMotionState()
        var accumulator = SubPixelAccumulator()
        var analyzer = TickRateAnalyzer()
        var freeSpin = FreeSpinDetector()
        var adaptiveDampingEnabled: Bool = false
        var totalDroppedSignedPixels: Int = 0

        init(axis: ScrollAxis) {
            self.axis = axis
        }

        var hasRemainingWork: Bool {
            motion.hasRemainingWork
        }

        var remainingPixels: Int {
            motion.remainingPixels
        }

        /// 将旧曲线截至 `timestamp` 已真实走过的浮点位移结转入 `pendingEarnedFloat`
        mutating func accrueProgress(upTo timestamp: Double) {
            guard motion.hasRemainingWork else { return }
            let rawElapsed = timestamp - motion.originTimestamp
            guard rawElapsed.isFinite else { return }
            let elapsed = max(0.0, rawElapsed)
            let sampled = elapsed >= motion.curve.duration
                ? motion.curve.totalDistance
                : motion.curve.position(at: elapsed)
            let monotonicPos = min(motion.curve.totalDistance, max(motion.lastCurvePosition, sampled))
            let delta = max(0.0, monotonicPos - motion.lastCurvePosition)
            motion.lastCurvePosition = monotonicPos
            motion.pendingEarnedFloat += delta
        }

        /// 丢弃当前未发整数余量并记入审计账（同步复位本轴飞轮状态防残留短阻尼斜坡）
        mutating func dropRemainingMotion() {
            let rem = motion.remainingPixels
            if rem > 0 && motion.sign != 0 {
                totalDroppedSignedPixels += motion.sign * rem
            }
            motion = AxisMotionState()
            accumulator.reset()
            freeSpin.reset()
        }

        /// 反向急停或全局封口：丢弃未发整数余量并彻底重置本轴运动、累加器、拨速与飞轮状态
        mutating func brakeAndResetAll() {
            dropRemainingMotion()
            analyzer.resetAll()
            freeSpin.reset()
        }

        /// 手指按停急刹：若原曲线尚未到期，按当前瞬时速度切换至 `(6ms, 16ms)` 急刹曲线；若原曲线已到期则直接交由本帧自然结清封口
        mutating func applyFingerCatchBrake(at timestamp: Double) {
            guard motion.hasRemainingWork else { return }
            let rawElapsed = timestamp - motion.originTimestamp
            if !rawElapsed.isFinite || rawElapsed >= motion.curve.duration {
                // 32ms 飞轮短尾曲线本帧已自然到期：绝不再续接 16ms 新曲线拖延封口时刻
                return
            }

            accrueProgress(upTo: timestamp)
            let rem = motion.remainingPixels
            guard rem > 0 else {
                dropRemainingMotion()
                return
            }

            let elapsed = max(0.0, rawElapsed)
            let currentVelocity = motion.curve.velocity(at: elapsed)
            let matchedFloat = ViscousDampingCurve.velocityMatchedDistance(
                v0: currentVelocity,
                tau: FreeSpinPhysics.catchBrakeTimeConstant,
                duration: FreeSpinPhysics.catchBrakeDuration
            )
            let earnedAndRem = max(0.0, motion.pendingEarnedFloat + accumulator.remainder)
            let desiredKeep = Int(ceil(matchedFloat + earnedAndRem))
            let keepPixels = min(rem, max(1, desiredKeep))
            let dropped = rem - keepPixels

            if dropped > 0 {
                totalDroppedSignedPixels += motion.sign * dropped
            }

            let futureDistance = max(0.0, Double(keepPixels) - motion.pendingEarnedFloat - accumulator.remainder)
            let brakeCurve = ViscousDampingCurve(
                distance: max(futureDistance, 1e-6),
                tau: FreeSpinPhysics.catchBrakeTimeConstant,
                duration: FreeSpinPhysics.catchBrakeDuration
            )
            motion = AxisMotionState(
                sign: motion.sign,
                curve: brakeCurve,
                originTimestamp: timestamp,
                lastCurvePosition: 0.0,
                pendingEarnedFloat: motion.pendingEarnedFloat,
                targetTotalPixels: keepPixels,
                emittedTotalPixels: 0
            )
        }
    }

    /// 零隐私空闲短期热态种子（用于恢复起录前 `<= 500ms` 内的残留测速、帧门与缩放防抖状态，消除回放假失败）
    public struct IdleWarmStateSeed: Codable, Equatable, Sendable {
        public var verticalRateSeed: TickRateAnalyzer.RelativeSeed?
        public var horizontalRateSeed: TickRateAnalyzer.RelativeSeed?
        public var nextAllowedRemainingNs: UInt64?
        public var lastZoomAgeNs: UInt64?
        public var lastZoomSign: Int

        public init(
            verticalRateSeed: TickRateAnalyzer.RelativeSeed? = nil,
            horizontalRateSeed: TickRateAnalyzer.RelativeSeed? = nil,
            nextAllowedRemainingNs: UInt64? = nil,
            lastZoomAgeNs: UInt64? = nil,
            lastZoomSign: Int = 0
        ) {
            self.verticalRateSeed = verticalRateSeed
            self.horizontalRateSeed = horizontalRateSeed
            self.nextAllowedRemainingNs = nextAllowedRemainingNs
            self.lastZoomAgeNs = lastZoomAgeNs
            self.lastZoomSign = lastZoomSign
        }
    }

    public private(set) var phaseLifecycle: PhaseLifecycle = .idle
    public private(set) var crossAxisMomentumPolicy: CrossAxisMomentumPolicy = .catchOtherAxis

    private var verticalChannel = IndependentAxisChannel(axis: .vertical)
    private var horizontalChannel = IndependentAxisChannel(axis: .horizontal)

    private var activeMode: ScrollMode?
    private var activeIntent: ScrollModifierIntent?
    private var activeFlagsRawValue: UInt64 = 0
    private var activeIsDirectionInverted: Bool = true
    private var lastGestureActivityTimestamp: Double = -.infinity
    private var lastEmittedMotionTimestamp: Double = -.infinity
    private var nextAllowedMotionTimestamp: Double = -.infinity
    private var needsHoverTailClosure: Bool = false
    private var lastZoomTimestamp: Double = -1.0
    private var lastZoomSign: Int = 0

    public init(crossAxisMomentumPolicy: CrossAxisMomentumPolicy = .catchOtherAxis) {
        self.crossAxisMomentumPolicy = crossAxisMomentumPolicy
    }

    public func exportIdleWarmSeed(
        atMonotonicSeconds anchorMonoSec: Double,
        atHardwareSeconds anchorHWSec: Double
    ) -> IdleWarmStateSeed? {
        let vSeed = verticalChannel.analyzer.exportRelativeSeed(atAnchorSeconds: anchorHWSec)
        let hSeed = horizontalChannel.analyzer.exportRelativeSeed(atAnchorSeconds: anchorHWSec)

        var nextAllowedRemNs: UInt64?
        if nextAllowedMotionTimestamp.isFinite && anchorMonoSec.isFinite && nextAllowedMotionTimestamp > anchorMonoSec {
            let diff = min(nextAllowedMotionTimestamp - anchorMonoSec, 0.100)
            nextAllowedRemNs = UInt64((diff * 1_000_000_000.0).rounded())
        }

        var zoomAgeNs: UInt64?
        if lastZoomTimestamp >= 0, anchorMonoSec.isFinite {
            let age = anchorMonoSec - lastZoomTimestamp
            if age >= 0 && age <= Self.minZoomRepeatInterval {
                zoomAgeNs = UInt64((age * 1_000_000_000.0).rounded())
            }
        }

        if vSeed == nil && hSeed == nil && nextAllowedRemNs == nil && zoomAgeNs == nil {
            return nil
        }
        return IdleWarmStateSeed(
            verticalRateSeed: vSeed,
            horizontalRateSeed: hSeed,
            nextAllowedRemainingNs: nextAllowedRemNs,
            lastZoomAgeNs: zoomAgeNs,
            lastZoomSign: zoomAgeNs != nil ? lastZoomSign : 0
        )
    }

    public mutating func restoreIdleWarmSeed(
        _ seed: IdleWarmStateSeed?,
        atMonotonicSeconds anchorMonoSec: Double,
        atHardwareSeconds anchorHWSec: Double
    ) {
        guard let seed else { return }
        verticalChannel.analyzer.restore(from: seed.verticalRateSeed, anchorSeconds: anchorHWSec)
        horizontalChannel.analyzer.restore(from: seed.horizontalRateSeed, anchorSeconds: anchorHWSec)
        if let remNs = seed.nextAllowedRemainingNs {
            nextAllowedMotionTimestamp = anchorMonoSec + Double(remNs) * 1e-9
        }
        if let zAgeNs = seed.lastZoomAgeNs {
            lastZoomTimestamp = anchorMonoSec - Double(zAgeNs) * 1e-9
            lastZoomSign = seed.lastZoomSign
        }
    }

    // MARK: - 公开状态读取（100% 兼容 v1.0 接口 + v1.1 精确相位与像素账查询）

    public var wirePhase: WirePhaseState {
        switch phaseLifecycle {
        case .gestureActive:
            return .gesture
        case .momentumActive:
            return .momentum
        case .idle, .continuousUnphased, .gesturePendingBegan:
            return .idle
        }
    }

    public var tickAnalyzer: TickRateAnalyzer {
        verticalChannel.analyzer
    }

    public var horizontalTickAnalyzer: TickRateAnalyzer {
        horizontalChannel.analyzer
    }

    public var subPixel: SubPixelAccumulator {
        verticalChannel.accumulator
    }

    public var horizontalSubPixel: SubPixelAccumulator {
        horizontalChannel.accumulator
    }

    public var verticalFreeSpinState: FreeSpinDetector.State {
        verticalChannel.freeSpin.state
    }

    public var horizontalFreeSpinState: FreeSpinDetector.State {
        horizontalChannel.freeSpin.state
    }

    public var totalDroppedSignedPixelsY: Int {
        verticalChannel.totalDroppedSignedPixels
    }

    public var totalDroppedSignedPixelsX: Int {
        horizontalChannel.totalDroppedSignedPixels
    }

    /// 唯一活跃与停表判据（修复反例 C：只要两轴尚有未发像素、待发 Began、待补尾对，或线上 `wirePhase != .idle`，必须继续驱动帧直至完整闭合！）
    public var isAnimating: Bool {
        verticalChannel.hasRemainingWork
            || horizontalChannel.hasRemainingWork
            || wirePhase != .idle
            || phaseLifecycle == .gesturePendingBegan
            || needsHoverTailClosure
    }

    // MARK: - 1. 离散轴向提取与事件分类快筛

    /// 兼容 `point == 0` 但 `line != 0` 或 `fixedPt != 0` 的离散滚轮事件
    public static func discreteAxisSign(point: Int64, line: Int64, fixedPt: Double) -> Int {
        if point != 0 {
            return point > 0 ? 1 : -1
        }
        if line != 0 {
            return line > 0 ? 1 : -1
        }
        if fixedPt.isFinite && abs(fixedPt) > 1e-9 {
            return fixedPt > 0 ? 1 : -1
        }
        return 0
    }

    public static func classify(
        _ input: RawScrollEventInput,
        config: WheelGlideConfig,
        frontmostBundleID: String?
    ) -> ScrollEventClassification {
        if input.eventSourceUserData == syntheticUserDataMagic {
            return .ownSynthetic
        }
        if !config.isEnabled {
            return .engineDisabled
        }
        // 仅依据真实的连续像素标志、手势/惯性阶段或数位板 ID 判定连续手势（不把双轴离散轨迹球斜滚误判为触控板）
        if input.isContinuous != 0
            || input.scrollPhase != 0
            || input.momentumPhase != 0
            || input.tabletDeviceID != 0
        {
            return .passThroughContinuous
        }

        let signY = discreteAxisSign(
            point: input.pointDeltaAxis1,
            line: input.lineDeltaAxis1,
            fixedPt: input.fixedPtDeltaAxis1
        )
        let signX = discreteAxisSign(
            point: input.pointDeltaAxis2,
            line: input.lineDeltaAxis2,
            fixedPt: input.fixedPtDeltaAxis2
        )

        if signY == 0 && signX == 0 {
            return .passThroughEmpty
        }
        if let bundleID = frontmostBundleID, !bundleID.isEmpty, config.excludedBundleIDs.contains(bundleID) {
            return .passThroughExcludedApp(bundleID: bundleID)
        }

        if signY != 0 {
            return .interceptDiscrete(rawDirection: ScrollDirection(axis: .vertical, sign: signY))
        } else {
            return .interceptDiscrete(rawDirection: ScrollDirection(axis: .horizontal, sign: signX))
        }
    }

    public static func clampRefreshRate(_ rawHz: Double) -> Double {
        guard rawHz.isFinite else { return 120.0 }
        return max(30.0, min(rawHz, 240.0))
    }

    // MARK: - 2. 处理输入滚轮事件

    public mutating func handleScrollEvent(
        _ input: RawScrollEventInput,
        config: WheelGlideConfig,
        frontmostBundleID: String?,
        frameRateHz: Double = 120.0,
        viewportHeight: Double = 1080.0,
        viewportWidth: Double = 1920.0
    ) -> ScrollEventHandlingOutcome {
        let classification = Self.classify(input, config: config, frontmostBundleID: frontmostBundleID)

        switch classification {
        case .engineDisabled, .passThroughExcludedApp, .passThroughContinuous:
            var sealOutputs: [SyntheticEventOutput] = []
            if isAnimating || phaseLifecycle != .idle {
                sealOutputs = cancelAndSealActiveAnimation(emitTwoFingerTap: true)
            }
            return ScrollEventHandlingOutcome(
                classification: classification,
                shouldSwallowOriginal: false,
                immediateOutputs: sealOutputs,
                scheduledTargetPixelsY: 0,
                scheduledTargetPixelsX: 0,
                ticksPerSecond: 0.0,
                wasInstantReverseStop: false,
                needsFrameTimer: false
            )

        case .ownSynthetic, .passThroughEmpty:
            return ScrollEventHandlingOutcome(
                classification: classification,
                shouldSwallowOriginal: false,
                immediateOutputs: [],
                scheduledTargetPixelsY: 0,
                scheduledTargetPixelsX: 0,
                ticksPerSecond: 0.0,
                wasInstantReverseStop: false,
                needsFrameTimer: isAnimating
            )

        case .interceptDiscrete(let rawDirection):
            return processDiscreteTick(
                primaryRawDirection: rawDirection,
                input: input,
                config: config,
                frameRateHz: frameRateHz,
                viewportHeight: viewportHeight,
                viewportWidth: viewportWidth
            )
        }
    }

    private mutating func processDiscreteTick(
        primaryRawDirection: ScrollDirection,
        input: RawScrollEventInput,
        config: WheelGlideConfig,
        frameRateHz: Double,
        viewportHeight: Double,
        viewportWidth: Double
    ) -> ScrollEventHandlingOutcome {
        let now = input.timestampSeconds
        let rawFlags = CGEventFlags(rawValue: input.flagsRawValue)
        // 净化低 16 位硬件设备修饰位，仅保留标准设备无关修饰键掩码
        var flags = rawFlags.intersection(Self.preservedStandardModifierMask)

        let rawSignY = Self.discreteAxisSign(
            point: input.pointDeltaAxis1,
            line: input.lineDeltaAxis1,
            fixedPt: input.fixedPtDeltaAxis1
        )
        let rawSignX = Self.discreteAxisSign(
            point: input.pointDeltaAxis2,
            line: input.lineDeltaAxis2,
            fixedPt: input.fixedPtDeltaAxis2
        )

        // 1. 按物理输入源独立判定极性：
        // - 主垂直轮 Axis1 服从 `invertMouseScroll`；
        // - 独立水平拇指轮 Axis2 服从 `invertHorizontalScroll`；
        // - `Shift + 纯 Axis1 -> X` 因手指拨的是主垂直轮，极性服从 `invertMouseScroll` 并剥离 `Shift`！
        var effectiveSignY = rawSignY != 0
            ? (config.invertMouseScroll ? -rawSignY : rawSignY)
            : 0
        var effectiveSignX = rawSignX != 0
            ? (config.invertHorizontalScroll ? -rawSignX : rawSignX)
            : 0
        var xInputSource: WheelInputSourceKind = .horizontalThumbwheel

        // 2. 纯 Command + 纯垂直滚轮 -> 应用缩放快捷键 (⌘= / ⌘-)
        if config.commandToZoom
            && rawSignY != 0
            && rawSignX == 0
            && rawFlags.contains(.maskCommand)
            && !rawFlags.contains(.maskControl)
            && !rawFlags.contains(.maskAlternate)
        {
            var outputs = cancelAndSealActiveAnimation(emitTwoFingerTap: true)
            let directionChanged = (effectiveSignY != lastZoomSign)
            let timeReset = (now < lastZoomTimestamp)
            let elapsedSinceZoom = now - lastZoomTimestamp
            if lastZoomTimestamp < 0
                || directionChanged
                || timeReset
                || elapsedSinceZoom >= Self.minZoomRepeatInterval
            {
                lastZoomTimestamp = now
                lastZoomSign = effectiveSignY
                let zoomKey = effectiveSignY > 0 ? VirtualKeyCode.ansiEqualPlus : VirtualKeyCode.ansiMinus
                var zoomFlags = CGEventFlags.maskCommand
                if rawFlags.contains(.maskShift) {
                    zoomFlags.insert(.maskShift)
                }
                outputs.append(.keyShortcut(
                    keyCode: zoomKey,
                    flagsRawValue: zoomFlags.rawValue
                ))
            }
            return ScrollEventHandlingOutcome(
                classification: .interceptDiscrete(rawDirection: primaryRawDirection),
                shouldSwallowOriginal: true,
                immediateOutputs: outputs,
                scheduledTargetPixelsY: 0,
                scheduledTargetPixelsX: 0,
                ticksPerSecond: 0.0,
                wasInstantReverseStop: false,
                needsFrameTimer: false
            )
        }

        // 3. Shift + 纯垂直滚轮横向重定向（极性沿用主垂直轮 `effectiveSignY`，原生 Axis2 不剥 Shift）
        if rawSignY != 0 && rawSignX == 0 && config.shiftToHorizontal && rawFlags.contains(.maskShift) {
            effectiveSignX = effectiveSignY
            effectiveSignY = 0
            xInputSource = .shiftRedirectedVertical
            flags.remove(.maskShift)
        }

        // 4. Option 精滚与 Control 半屏快滚互斥优先级
        let optionPreciseActive: Bool
        let controlFastPageActive: Bool
        let currentIntent: ScrollModifierIntent

        if config.optionToPrecise && rawFlags.contains(.maskAlternate) {
            optionPreciseActive = true
            controlFastPageActive = false
            currentIntent = .optionPrecise
            flags.remove(.maskAlternate)
        } else if config.controlToFastPage && rawFlags.contains(.maskControl) {
            optionPreciseActive = false
            controlFastPageActive = true
            currentIntent = .controlFastPage
            flags.remove(.maskControl)
        } else {
            optionPreciseActive = false
            controlFastPageActive = false
            currentIntent = .normal
        }

        var preOutputs: [SyntheticEventOutput] = []
        var didInstantReverseBrake = false

        // 5. 若模式、消费后意图或修饰键语义发生切换，先封口旧段并清空双轴
        if isAnimating {
            let modeChanged = (activeMode != nil && activeMode != config.mode)
            let intentChanged = (activeIntent != nil && activeIntent != currentIntent)
            let flagsChanged = (activeMode != nil && activeFlagsRawValue != flags.rawValue)
            if modeChanged || intentChanged || flagsChanged {
                preOutputs.append(contentsOf: cancelAndSealActiveAnimation(emitTwoFingerTap: true))
            }
        }

        // 6. 单轴独立反向急停判定（修复反例 B：按输入前快照逐轴独立急停，绝不误杀同包或仍在滑行的另一轴！）
        let vertWasActive = verticalChannel.hasRemainingWork
        let horizWasActive = horizontalChannel.hasRemainingWork
        let reversedY = (effectiveSignY != 0 && vertWasActive && verticalChannel.motion.sign != effectiveSignY)
        let reversedX = (effectiveSignX != 0 && horizWasActive && horizontalChannel.motion.sign != effectiveSignX)

        if reversedY || reversedX {
            if config.instantReverseStop {
                if reversedY {
                    verticalChannel.brakeAndResetAll()
                    effectiveSignY = 0
                    didInstantReverseBrake = true
                }
                if reversedX {
                    horizontalChannel.brakeAndResetAll()
                    effectiveSignX = 0
                    didInstantReverseBrake = true
                }

                let survivorExists = verticalChannel.hasRemainingWork
                    || horizontalChannel.hasRemainingWork
                    || effectiveSignY != 0
                    || effectiveSignX != 0

                if !survivorExists {
                    // 唯一活跃轴（或双轴同时）反向刹停 -> 发出完整全局封口序列并回到 .idle
                    preOutputs.append(contentsOf: cancelAndSealActiveAnimation(emitTwoFingerTap: true))
                    return ScrollEventHandlingOutcome(
                        classification: .interceptDiscrete(rawDirection: primaryRawDirection),
                        shouldSwallowOriginal: true,
                        immediateOutputs: preOutputs,
                        scheduledTargetPixelsY: 0,
                        scheduledTargetPixelsX: 0,
                        ticksPerSecond: 0.0,
                        wasInstantReverseStop: true,
                        needsFrameTimer: false
                    )
                }

                if effectiveSignY == 0 && effectiveSignX == 0 {
                    // 反向轴已原地清空，另一轴仍在继续滑行 -> 不发全局封口包，保持帧定时器驱动幸存轴
                    return ScrollEventHandlingOutcome(
                        classification: .interceptDiscrete(rawDirection: primaryRawDirection),
                        shouldSwallowOriginal: true,
                        immediateOutputs: preOutputs,
                        scheduledTargetPixelsY: 0,
                        scheduledTargetPixelsX: 0,
                        ticksPerSecond: 0.0,
                        wasInstantReverseStop: true,
                        needsFrameTimer: isAnimating
                    )
                }
            } else {
                // instantReverseStop == false：清空反向轴旧余量，允许本次输入直接在新方向上重起
                if reversedY {
                    verticalChannel.brakeAndResetAll()
                }
                if reversedX {
                    horizontalChannel.brakeAndResetAll()
                }
                if !verticalChannel.hasRemainingWork && !horizontalChannel.hasRemainingWork && wirePhase != .idle {
                    preOutputs.append(contentsOf: sealWirePhaseOnly(emitTwoFingerTap: true))
                }
            }
        }

        let vertWasReverseRestart = (!config.instantReverseStop && reversedY)
        let horizWasReverseRestart = (!config.instantReverseStop && reversedX)

        // 7. Linear 即时步进模式（单包直接发射，支持单轴与双轴同时输出）
        let hwTimestamp = input.effectiveHardwareTimestampSeconds
        let safeHeight = (viewportHeight.isFinite && viewportHeight > 0) ? min(viewportHeight, 1_000_000.0) : 1080.0
        let safeWidth = (viewportWidth.isFinite && viewportWidth > 0) ? min(viewportWidth, 1_000_000.0) : 1920.0
        let safeHz = Self.clampRefreshRate(frameRateHz)

        if config.mode == .linear {
            if isAnimating || phaseLifecycle != .idle {
                preOutputs.append(contentsOf: cancelAndSealActiveAnimation(emitTwoFingerTap: true))
            }
            var pxTickY = 0
            var pxTickX = 0
            var reportedRate = 0.0

            if effectiveSignY != 0 {
                let dirY = ScrollDirection(axis: .vertical, sign: effectiveSignY)
                let analysisY = verticalChannel.analyzer.recordTick(direction: dirY, timestamp: hwTimestamp, mode: .linear)
                pxTickY = ScrollSensitivityModel.targetPixelsForTick(
                    config: config,
                    analysis: analysisY,
                    axis: .vertical,
                    optionPreciseOverride: optionPreciseActive,
                    controlFastPageOverride: controlFastPageActive,
                    viewportDimension: safeHeight
                )
                reportedRate = max(reportedRate, analysisY.ticksPerSecond)
            }
            if effectiveSignX != 0 {
                let dirX = ScrollDirection(axis: .horizontal, sign: effectiveSignX)
                let analysisX = horizontalChannel.analyzer.recordTick(direction: dirX, timestamp: hwTimestamp, mode: .linear)
                pxTickX = ScrollSensitivityModel.targetPixelsForTick(
                    config: config,
                    analysis: analysisX,
                    axis: .horizontal,
                    optionPreciseOverride: optionPreciseActive,
                    controlFastPageOverride: controlFastPageActive,
                    viewportDimension: safeWidth
                )
                reportedRate = max(reportedRate, analysisX.ticksPerSecond)
            }

            let signedY = Int32(clamping: effectiveSignY * pxTickY)
            let signedX = Int32(clamping: effectiveSignX * pxTickX)
            preOutputs.append(.lineScroll(
                pixelY: signedY,
                pixelX: signedX,
                lineY: Self.computeLineDelta(fromPixels: signedY),
                lineX: Self.computeLineDelta(fromPixels: signedX),
                isDirectionInverted: config.invertMouseScroll,
                flagsRawValue: flags.rawValue
            ))
            return ScrollEventHandlingOutcome(
                classification: .interceptDiscrete(rawDirection: primaryRawDirection),
                shouldSwallowOriginal: true,
                immediateOutputs: preOutputs,
                scheduledTargetPixelsY: signedY,
                scheduledTargetPixelsX: signedX,
                ticksPerSecond: reportedRate,
                wasInstantReverseStop: didInstantReverseBrake,
                needsFrameTimer: false
            )
        }

        // 8. 平滑模式（smoothRegular / smoothHigh）相位状态转换与跨轴惯性重入（catchOtherAxis）
        let wasCompletelyIdle = !verticalChannel.hasRemainingWork
            && !horizontalChannel.hasRemainingWork
            && wirePhase == .idle
            && phaseLifecycle != .gesturePendingBegan

        var reenteredFromMomentum = false

        if config.mode == .smoothRegular {
            if wirePhase != .idle {
                preOutputs.append(contentsOf: sealWirePhaseOnly(emitTwoFingerTap: true))
            }
            phaseLifecycle = .continuousUnphased
        } else {
            switch phaseLifecycle {
            case .momentumActive:
                // 惯性阶段重入：先发 (0, 0, MomentumEnd) 闭合旧惯性
                preOutputs.append(.phasedPixel(
                    dy: 0,
                    dx: 0,
                    phase: .momentum(.end),
                    isDirectionInverted: config.invertMouseScroll,
                    flagsRawValue: 0
                ))
                needsHoverTailClosure = true
                reenteredFromMomentum = true
                phaseLifecycle = .gesturePendingBegan

                // 跨轴惯性重入（catchOtherAxis）：仅当另一轴发生真正跨轴新起拨时截断旧惯性轴残量；
                // 若关闭了急停且仅单轴同轴反向重起，保护另一条未受反向影响的滑行轴不被误杀！
                if crossAxisMomentumPolicy == .catchOtherAxis {
                    if effectiveSignY == 0 && verticalChannel.hasRemainingWork && !horizWasReverseRestart {
                        verticalChannel.dropRemainingMotion()
                    }
                    if effectiveSignX == 0 && horizontalChannel.hasRemainingWork && !vertWasReverseRestart {
                        horizontalChannel.dropRemainingMotion()
                    }
                }

                // 关键修复反例 A：仅对本次实际收到输入的轴标记新手势首帧，绝不篡改未触碰轴的 isFirstStepInCycle！
                if effectiveSignY != 0 {
                    verticalChannel.accumulator.prepareForNewGestureKeepingRemainder()
                }
                if effectiveSignX != 0 {
                    horizontalChannel.accumulator.prepareForNewGestureKeepingRemainder()
                }

            case .idle, .continuousUnphased:
                phaseLifecycle = .gesturePendingBegan

            case .gesturePendingBegan, .gestureActive:
                break
            }
            lastGestureActivityTimestamp = max(lastGestureActivityTimestamp, now)
        }

        activeMode = config.mode
        activeIntent = currentIntent
        activeFlagsRawValue = flags.rawValue
        activeIsDirectionInverted = config.invertMouseScroll

        // 9. 共享运动帧门防超频判定（nextAllowedMotionTimestamp 统一覆盖离散输入直发与帧定时器，修复 P1-1 & 反例 E）：
        // - `gesturePendingBegan`（含静止冷启与 `momentum` 重入）及 `smoothRegular` 冷启永远 0ms 直发；
        // - 持续期内未过 `nextAllowedMotionTimestamp` 的密集输入仅入账更新曲线，交由到期帧合成为二维单包！
        let willEmitImmediately: Bool
        if phaseLifecycle == .gesturePendingBegan || reenteredFromMomentum || wasCompletelyIdle {
            willEmitImmediately = true
        } else if !nextAllowedMotionTimestamp.isFinite {
            willEmitImmediately = true
        } else {
            willEmitImmediately = now >= nextAllowedMotionTimestamp
        }

        // 10. 逐轴独立测速、自由飞轮自适应短阻尼计算与零偷跑曲线重定
        let maxTotalY = max(1, Int((Self.maxPendingViewportMultiple * safeHeight).rounded(.down)))
        let maxTotalX = max(1, Int((Self.maxPendingViewportMultiple * safeWidth).rounded(.down)))

        let adaptiveAllowed = config.freeSpinAdaptiveDamping
            && !optionPreciseActive
            && !controlFastPageActive

        var scheduledY: Int32 = 0
        var scheduledX: Int32 = 0
        var reportedRate = 0.0

        if effectiveSignY != 0 {
            let (acceptedY, rateY) = Self.scheduleImpulseOnChannel(
                &verticalChannel,
                effectiveSign: effectiveSignY,
                sourceKind: .verticalWheel,
                now: now,
                hwTimestamp: hwTimestamp,
                config: config,
                adaptiveAllowed: adaptiveAllowed,
                optionPreciseActive: optionPreciseActive,
                controlFastPageActive: controlFastPageActive,
                viewportDimension: safeHeight,
                maxPendingPixels: maxTotalY,
                safeHz: safeHz,
                willEmitImmediately: willEmitImmediately
            )
            scheduledY = acceptedY
            reportedRate = max(reportedRate, rateY)
        }

        if effectiveSignX != 0 {
            let (acceptedX, rateX) = Self.scheduleImpulseOnChannel(
                &horizontalChannel,
                effectiveSign: effectiveSignX,
                sourceKind: xInputSource,
                now: now,
                hwTimestamp: hwTimestamp,
                config: config,
                adaptiveAllowed: adaptiveAllowed,
                optionPreciseActive: optionPreciseActive,
                controlFastPageActive: controlFastPageActive,
                viewportDimension: safeWidth,
                maxPendingPixels: maxTotalX,
                safeHz: safeHz,
                willEmitImmediately: willEmitImmediately
            )
            scheduledX = acceptedX
            reportedRate = max(reportedRate, rateX)
        }

        if willEmitImmediately {
            let immediateFrames = stepFrame(at: now, frameRateHz: safeHz)
            preOutputs.append(contentsOf: immediateFrames)
        }

        return ScrollEventHandlingOutcome(
            classification: .interceptDiscrete(rawDirection: primaryRawDirection),
            shouldSwallowOriginal: true,
            immediateOutputs: preOutputs,
            scheduledTargetPixelsY: scheduledY,
            scheduledTargetPixelsX: scheduledX,
            ticksPerSecond: reportedRate,
            wasInstantReverseStop: didInstantReverseBrake,
            needsFrameTimer: isAnimating
        )
    }

    private static func scheduleImpulseOnChannel(
        _ channel: inout IndependentAxisChannel,
        effectiveSign: Int,
        sourceKind: WheelInputSourceKind,
        now: Double,
        hwTimestamp: Double,
        config: WheelGlideConfig,
        adaptiveAllowed: Bool,
        optionPreciseActive: Bool,
        controlFastPageActive: Bool,
        viewportDimension: Double,
        maxPendingPixels: Int,
        safeHz: Double,
        willEmitImmediately: Bool
    ) -> (acceptedSignedPixels: Int32, reportedRate: Double) {
        let dir = ScrollDirection(axis: channel.axis, sign: effectiveSign)
        let analysis = channel.analyzer.recordTick(direction: dir, timestamp: hwTimestamp, mode: config.mode)

        channel.adaptiveDampingEnabled = adaptiveAllowed
        if adaptiveAllowed {
            channel.freeSpin.recordTick(sign: effectiveSign, source: sourceKind, at: now)
        } else {
            channel.freeSpin.reset()
        }

        let freeSpinEngagement = adaptiveAllowed ? channel.freeSpin.engagement(at: now) : 0.0
        let freeSpinWeight = adaptiveAllowed ? channel.freeSpin.interpolationWeight(at: now) : 0.0

        // 自由飞轮激活时强制关闭连刷倍增（防 3x 叠加暴冲）
        var effectiveStepConfig = config
        if freeSpinEngagement > 0.01 {
            effectiveStepConfig.fastScrollFlywheel = false
        }

        var pxTick = ScrollSensitivityModel.targetPixelsForTick(
            config: effectiveStepConfig,
            analysis: analysis,
            axis: channel.axis,
            optionPreciseOverride: optionPreciseActive,
            controlFastPageOverride: controlFastPageActive,
            viewportDimension: viewportDimension
        )

        if adaptiveAllowed && freeSpinEngagement > 0.01 {
            let gain = FreeSpinPhysics.velocitySoftCapGain(
                frequency: channel.freeSpin.effectiveFrequency,
                normalStepPixels: Double(pxTick),
                preset: config.speedPreset,
                preciseLowSpeed: config.preciseLowSpeed,
                stepSizeMultiplier: config.stepSizeMultiplier,
                engagement: freeSpinEngagement
            )
            pxTick = max(1, Int((Double(pxTick) * gain).rounded()))
        }

        let wasChannelActive = channel.hasRemainingWork
        if wasChannelActive {
            // 先按真实当前时间 `now` 结算旧曲线已走过的浮点位移（不白送整帧 firstFrameDt！）
            channel.accrueProgress(upTo: now)
        } else {
            channel.accumulator.markNewImpulseIfIdle(currentlyAnimating: false)
        }

        let prevRemaining = channel.remainingPixels
        let retainedOldRemaining = min(prevRemaining, maxPendingPixels)
        let shrunkByViewport = prevRemaining - retainedOldRemaining
        if shrunkByViewport > 0 {
            // 跨屏移入更小视口导致旧未发余额超出新 2.5x 视口上限时，如实记入显式丢弃账，严防静默少账！
            channel.totalDroppedSignedPixels += effectiveSign * shrunkByViewport
        }
        let clampedNewTotal = min(retainedOldRemaining + pxTick, maxPendingPixels)
        let acceptedDelta = max(0, clampedNewTotal - retainedOldRemaining)
        if shrunkByViewport > 0 {
            let maxEarned = max(0.0, Double(clampedNewTotal) - max(0.0, channel.accumulator.remainder))
            channel.motion.pendingEarnedFloat = min(channel.motion.pendingEarnedFloat, maxEarned)
        }
        let signedAccepted = Int32(clamping: effectiveSign * acceptedDelta)

        let (tau, duration) = FreeSpinPhysics.interpolatedCurveParameters(
            for: config.mode,
            weight: freeSpinWeight
        )

        // 仅当该轴原本完全静止且本次立即发首帧时，赋予一个帧周期的首步采样起点确保 0ms 首帧非零；
        // 热态续拨或被半帧门节流等待定时器时，曲线严格从真实 `now` 起算，彻底根除高频偷跑！
        let originTime: Double
        if !wasChannelActive && willEmitImmediately {
            originTime = now - (1.0 / safeHz)
        } else {
            originTime = now
        }

        let futureCurveDistance = max(
            0.0,
            Double(clampedNewTotal) - channel.motion.pendingEarnedFloat - channel.accumulator.remainder
        )
        let curve = ViscousDampingCurve(
            distance: max(futureCurveDistance, clampedNewTotal > 0 ? 1e-6 : 0.0),
            tau: tau,
            duration: duration
        )

        channel.motion = AxisMotionState(
            sign: effectiveSign,
            curve: curve,
            originTimestamp: originTime,
            lastCurvePosition: 0.0,
            pendingEarnedFloat: channel.motion.pendingEarnedFloat,
            targetTotalPixels: clampedNewTotal,
            emittedTotalPixels: 0
        )

        let reportedRate = max(analysis.ticksPerSecond, adaptiveAllowed ? channel.freeSpin.effectiveFrequency : 0.0)
        return (signedAccepted, reportedRate)
    }

    // MARK: - 3. 帧驱动步进（双轴正交亚像素守恒 + 手指按停急刹 + 1px 微步完整闭合）

    public mutating func stepFrame(at timestamp: Double, frameRateHz: Double = 120.0) -> [SyntheticEventOutput] {
        let safeHz = Self.clampRefreshRate(frameRateHz)
        guard isAnimating else {
            return []
        }

        // 0. 共享帧门守卫（修复 P1-1）：若非待发 Began、尚有在途运动且两轴均未到达曲线终点，
        //    早于 `nextAllowedMotionTimestamp` 唤醒的旧定时器帧跳过发射，杜绝 1ms/2.3ms 寄生双包！
        let hasActiveMotion = verticalChannel.hasRemainingWork || horizontalChannel.hasRemainingWork
        if hasActiveMotion,
           phaseLifecycle != .gesturePendingBegan,
           timestamp.isFinite,
           nextAllowedMotionTimestamp.isFinite,
           timestamp < nextAllowedMotionTimestamp
        {
            let vertAtHorizon = !verticalChannel.hasRemainingWork
                || (timestamp - verticalChannel.motion.originTimestamp) >= verticalChannel.motion.curve.duration
            let horizAtHorizon = !horizontalChannel.hasRemainingWork
                || (timestamp - horizontalChannel.motion.originTimestamp) >= horizontalChannel.motion.curve.duration
            if !vertAtHorizon && !horizAtHorizon {
                return []
            }
        }

        // 1. 自由飞轮手指按停检测（飞轮态下间隙突超 clamp(2.5/f + 12ms, 24ms, 48ms) 且原曲线尚未到期时切急刹曲线）
        if verticalChannel.adaptiveDampingEnabled && verticalChannel.hasRemainingWork {
            if (timestamp - verticalChannel.motion.originTimestamp) < verticalChannel.motion.curve.duration,
               verticalChannel.freeSpin.pollFingerCatch(at: timestamp)
            {
                verticalChannel.applyFingerCatchBrake(at: timestamp)
            }
        }
        if horizontalChannel.adaptiveDampingEnabled && horizontalChannel.hasRemainingWork {
            if (timestamp - horizontalChannel.motion.originTimestamp) < horizontalChannel.motion.curve.duration,
               horizontalChannel.freeSpin.pollFingerCatch(at: timestamp)
            {
                horizontalChannel.applyFingerCatchBrake(at: timestamp)
            }
        }

        // 2. 分别推进 Y 轴与 X 轴
        let (stepSignedY, vertFinished) = Self.advanceChannel(&verticalChannel, at: timestamp)
        let (stepSignedX, horizFinished) = Self.advanceChannel(&horizontalChannel, at: timestamp)
        let allFinished = vertFinished && horizFinished

        // 中间零帧跳过不发（严禁在 Began/Changed 发送 (0,0) 清零宿主惯性速度）
        if !allFinished && stepSignedY == 0 && stepSignedX == 0 {
            return []
        }

        var outputs: [SyntheticEventOutput] = []
        let isInverted = activeIsDirectionInverted
        let flags = activeFlagsRawValue

        if stepSignedY != 0 || stepSignedX != 0 {
            switch phaseLifecycle {
            case .idle, .continuousUnphased:
                outputs.append(.phasedPixel(
                    dy: stepSignedY,
                    dx: stepSignedX,
                    phase: .unphased,
                    isDirectionInverted: isInverted,
                    flagsRawValue: flags
                ))

            case .gesturePendingBegan:
                phaseLifecycle = .gestureActive
                needsHoverTailClosure = false
                outputs.append(.phasedPixel(
                    dy: stepSignedY,
                    dx: stepSignedX,
                    phase: .gesture(.began),
                    isDirectionInverted: isInverted,
                    flagsRawValue: flags
                ))

            case .gestureActive:
                let gestureElapsed = lastGestureActivityTimestamp.isFinite
                    ? max(0.0, timestamp - lastGestureActivityTimestamp)
                    : 0.0
                // 仅当动画尚未到达终点（!allFinished）且越过 120ms 手势窗口时转入 Momentum
                let shouldTransitionToMomentum = !allFinished && (gestureElapsed > Self.minGesturePhaseDuration)

                if shouldTransitionToMomentum {
                    outputs.append(.phasedPixel(
                        dy: 0,
                        dx: 0,
                        phase: .gesture(.ended),
                        isDirectionInverted: isInverted,
                        flagsRawValue: 0
                    ))
                    phaseLifecycle = .momentumActive
                    outputs.append(.phasedPixel(
                        dy: stepSignedY,
                        dx: stepSignedX,
                        phase: .momentum(.begin),
                        isDirectionInverted: isInverted,
                        flagsRawValue: flags
                    ))
                } else {
                    outputs.append(.phasedPixel(
                        dy: stepSignedY,
                        dx: stepSignedX,
                        phase: .gesture(.changed),
                        isDirectionInverted: isInverted,
                        flagsRawValue: flags
                    ))
                }

            case .momentumActive:
                outputs.append(.phasedPixel(
                    dy: stepSignedY,
                    dx: stepSignedX,
                    phase: .momentum(.continuing),
                    isDirectionInverted: isInverted,
                    flagsRawValue: flags
                ))
            }

            if timestamp.isFinite {
                lastEmittedMotionTimestamp = max(lastEmittedMotionTimestamp, timestamp)
                nextAllowedMotionTimestamp = max(nextAllowedMotionTimestamp, timestamp + (0.5 / safeHz))
            }
        }

        // 3. 当双轴全部完成，或无相位模式（smoothRegular）已提前交付全部整数预算时，复位至 `.idle`
        if allFinished {
            outputs.append(contentsOf: buildClosurePackets(
                isInverted: isInverted,
                emitTwoFingerTap: true
            ))
            resetMotionAndPhaseToIdle()
        } else if wirePhase == .idle
            && phaseLifecycle == .continuousUnphased
            && !verticalChannel.hasRemainingWork
            && !horizontalChannel.hasRemainingWork
        {
            resetMotionAndPhaseToIdle()
        }

        return outputs
    }

    private static func advanceChannel(
        _ channel: inout IndependentAxisChannel,
        at timestamp: Double
    ) -> (signedPixels: Int32, isFinished: Bool) {
        guard channel.hasRemainingWork else {
            channel.freeSpin.reset()
            return (0, true)
        }

        let rawElapsed = timestamp - channel.motion.originTimestamp
        let elapsed = rawElapsed.isFinite ? max(0.0, rawElapsed) : channel.motion.curve.duration
        let reachedHorizon = (elapsed >= channel.motion.curve.duration)
        let sampledPosition = reachedHorizon
            ? channel.motion.curve.totalDistance
            : channel.motion.curve.position(at: elapsed)

        // 严格单调不变量 1：即使外部传入逆序时间戳，曲线采样位置永不倒退
        let desiredPosition = min(
            channel.motion.curve.totalDistance,
            max(channel.motion.lastCurvePosition, sampledPosition)
        )
        let curveDelta = max(0.0, desiredPosition - channel.motion.lastCurvePosition)
        channel.motion.lastCurvePosition = desiredPosition

        let totalFloatDelta = channel.motion.pendingEarnedFloat + curveDelta
        channel.motion.pendingEarnedFloat = 0.0

        // 严格单调不变量 2：任一帧整数步长永不超出剩余目标像素预算
        let remainingBudget = max(0, channel.motion.targetTotalPixels - channel.motion.emittedTotalPixels)
        var stepUnsigned = channel.accumulator.consume(totalFloatDelta)

        if reachedHorizon {
            _ = channel.accumulator.finishCycle()
            stepUnsigned = Int32(clamping: remainingBudget)
        } else {
            stepUnsigned = max(0, min(stepUnsigned, Int32(clamping: remainingBudget)))
        }

        if stepUnsigned > 0 {
            channel.motion.emittedTotalPixels += Int(stepUnsigned)
        }

        if reachedHorizon {
            channel.motion.emittedTotalPixels = channel.motion.targetTotalPixels
            channel.motion.pendingEarnedFloat = 0.0
            channel.accumulator.reset()
            channel.freeSpin.reset()
        } else if channel.motion.emittedTotalPixels >= channel.motion.targetTotalPixels {
            // 全部整数像素已提前交付完毕（例如 1px 微步首帧 ceil 发完）：清零亚像素债务与飞轮斜坡，
            // 首帧返回 isFinished = false 以正常发出 Began(1px)，下一帧由 guard !hasRemainingWork 返回 (0, true) 完整封口！
            channel.motion.pendingEarnedFloat = 0.0
            channel.accumulator.reset()
            channel.freeSpin.reset()
        }

        let signedStep = Int32(channel.motion.sign) * stepUnsigned
        return (signedStep, reachedHorizon)
    }

    // MARK: - 4. 急停与异常中断闭合

    public mutating func cancelAndSealActiveAnimation(emitTwoFingerTap: Bool = true) -> [SyntheticEventOutput] {
        let isInverted = activeIsDirectionInverted
        let outputs = buildClosurePackets(isInverted: isInverted, emitTwoFingerTap: emitTwoFingerTap)
        verticalChannel.brakeAndResetAll()
        horizontalChannel.brakeAndResetAll()
        resetMotionAndPhaseToIdle()
        return outputs
    }

    private mutating func sealWirePhaseOnly(emitTwoFingerTap: Bool) -> [SyntheticEventOutput] {
        let outputs = buildClosurePackets(isInverted: activeIsDirectionInverted, emitTwoFingerTap: emitTwoFingerTap)
        phaseLifecycle = .idle
        needsHoverTailClosure = false
        return outputs
    }

    private mutating func resetMotionAndPhaseToIdle() {
        verticalChannel.motion = AxisMotionState()
        horizontalChannel.motion = AxisMotionState()
        verticalChannel.accumulator.reset()
        horizontalChannel.accumulator.reset()
        phaseLifecycle = .idle
        needsHoverTailClosure = false
        activeMode = nil
        activeIntent = nil
        activeFlagsRawValue = 0
    }

    private func buildClosurePackets(
        isInverted: Bool,
        emitTwoFingerTap: Bool
    ) -> [SyntheticEventOutput] {
        var packets: [SyntheticEventOutput] = []

        switch phaseLifecycle {
        case .gestureActive:
            packets.reserveCapacity(emitTwoFingerTap ? 3 : 1)
            packets.append(.phasedPixel(
                dy: 0,
                dx: 0,
                phase: .gesture(.ended),
                isDirectionInverted: isInverted,
                flagsRawValue: 0
            ))
            if emitTwoFingerTap {
                packets.append(.phasedPixel(
                    dy: 0,
                    dx: 0,
                    phase: .gesture(.mayBegin),
                    isDirectionInverted: isInverted,
                    flagsRawValue: 0
                ))
                packets.append(.phasedPixel(
                    dy: 0,
                    dx: 0,
                    phase: .gesture(.cancelled),
                    isDirectionInverted: isInverted,
                    flagsRawValue: 0
                ))
            }

        case .momentumActive:
            packets.reserveCapacity(emitTwoFingerTap ? 3 : 1)
            packets.append(.phasedPixel(
                dy: 0,
                dx: 0,
                phase: .momentum(.end),
                isDirectionInverted: isInverted,
                flagsRawValue: 0
            ))
            if emitTwoFingerTap {
                packets.append(.phasedPixel(
                    dy: 0,
                    dx: 0,
                    phase: .gesture(.mayBegin),
                    isDirectionInverted: isInverted,
                    flagsRawValue: 0
                ))
                packets.append(.phasedPixel(
                    dy: 0,
                    dx: 0,
                    phase: .gesture(.cancelled),
                    isDirectionInverted: isInverted,
                    flagsRawValue: 0
                ))
            }

        case .gesturePendingBegan:
            // 尚未发出 .began 时绝不伪造孤立的 .ended；仅当刚用 MomentumEnd 截断前一段惯性时补一次双指轻触悬停恢复尾对
            if needsHoverTailClosure && emitTwoFingerTap {
                packets.reserveCapacity(2)
                packets.append(.phasedPixel(
                    dy: 0,
                    dx: 0,
                    phase: .gesture(.mayBegin),
                    isDirectionInverted: isInverted,
                    flagsRawValue: 0
                ))
                packets.append(.phasedPixel(
                    dy: 0,
                    dx: 0,
                    phase: .gesture(.cancelled),
                    isDirectionInverted: isInverted,
                    flagsRawValue: 0
                ))
            }

        case .idle, .continuousUnphased:
            break
        }

        return packets
    }

    private static func computeLineDelta(fromPixels pixels: Int32) -> Int32 {
        guard pixels != 0 else { return 0 }
        let div = pixels / 10
        if div != 0 {
            return div
        }
        return pixels > 0 ? 1 : -1
    }
}
