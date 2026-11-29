import CoreGraphics
import Foundation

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
            return .emitShortcut(keyCode: bracketKey, flagsRawValue: CGEventFlags.maskCommand.rawValue)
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

// MARK: - 滚轮修正核心状态机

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

public struct ScrollEngineStateMachine: Sendable {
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

    private struct AxisAnimationChannel: Equatable, Sendable {
        var sign: Int = 0
        var curve: ViscousDampingCurve = ViscousDampingCurve(distance: 0, mode: .linear)
        var originTimestamp: Double = 0.0
        var lastCurvePosition: Double = 0.0
        var targetTotalPixels: Int = 0
        var emittedTotalPixels: Int = 0

        var isActive: Bool {
            sign != 0 && targetTotalPixels > emittedTotalPixels && curve.duration > 0
        }

        var remainingPixels: Int {
            guard isActive else { return 0 }
            return max(0, targetTotalPixels - emittedTotalPixels)
        }
    }

    private struct ActiveAnimationState: Equatable, Sendable {
        var mode: ScrollMode
        var intent: ScrollModifierIntent
        var vertical: AxisAnimationChannel
        var horizontal: AxisAnimationChannel
        var flagsRawValue: UInt64
        var isDirectionInverted: Bool

        var hasAnyRemainingWork: Bool {
            vertical.isActive || horizontal.isActive
        }
    }

    public private(set) var phaseLifecycle: PhaseLifecycle = .idle
    public private(set) var tickAnalyzer = TickRateAnalyzer()
    public private(set) var horizontalTickAnalyzer = TickRateAnalyzer()
    public private(set) var subPixel = SubPixelAccumulator()
    public private(set) var horizontalSubPixel = SubPixelAccumulator()

    private var activeAnimation: ActiveAnimationState?
    private var gesturePhaseStartTimestamp: Double = 0.0
    private var lastZoomTimestamp: Double = -1.0
    private var lastZoomSign: Int = 0

    public init() {}

    public var isAnimating: Bool {
        activeAnimation?.hasAnyRemainingWork ?? false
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
        // 仅依据真实的连续像素标志、手势/惯性阶段或数位板 ID 判定连续手势（不再把双轴离散轨迹球斜滚误判为触控板！）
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
        case .engineDisabled, .passThroughExcludedApp:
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

        case .passThroughContinuous:
            // 双设备混用抢占保护：若外接鼠标平滑动画尚未结束时用户触碰内置触控板，
            // 立即闭合旧合成手势并停止帧定时器，绝不让两条手势流交错灌入同一宿主窗口！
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
        let rawFlags = CGEventFlags(rawValue: input.flagsRawValue)
        // 净化低 16 位硬件设备修饰位（如 NX_DEVICELSHIFTKEYMASK = 0x02），仅保留标准设备无关修饰键掩码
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

        var effectiveSignY = config.invertMouseScroll ? -rawSignY : rawSignY
        var effectiveSignX = config.invertMouseScroll ? -rawSignX : rawSignX

        // 1. 纯 Command + 纯垂直滚轮 -> 应用缩放快捷键 (⌘= / ⌘-)
        if config.commandToZoom
            && rawSignY != 0
            && rawSignX == 0
            && rawFlags.contains(.maskCommand)
            && !rawFlags.contains(.maskControl)
            && !rawFlags.contains(.maskAlternate)
        {
            var outputs = cancelAndSealActiveAnimation(emitTwoFingerTap: true)
            let directionChanged = (effectiveSignY != lastZoomSign)
            let timeReset = (input.timestampSeconds < lastZoomTimestamp)
            let elapsedSinceZoom = input.timestampSeconds - lastZoomTimestamp
            if lastZoomTimestamp < 0
                || directionChanged
                || timeReset
                || elapsedSinceZoom >= Self.minZoomRepeatInterval
            {
                lastZoomTimestamp = input.timestampSeconds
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

        // 2. Shift + 纯垂直滚轮横向重定向（原生水平滚轮 Axis2 不误剥 Shift 修饰位）
        if rawSignY != 0 && rawSignX == 0 && config.shiftToHorizontal && rawFlags.contains(.maskShift) {
            effectiveSignX = effectiveSignY
            effectiveSignY = 0
            flags.remove(.maskShift)
        }

        // Option 精滚与 Control 半屏快滚明确互斥优先级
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

        // 3. 检测动画运行中的模式切换、意图切换或同轴反向急停（Instant Reverse Stop）
        var preOutputs: [SyntheticEventOutput] = []
        if let currentAnim = activeAnimation, currentAnim.hasAnyRemainingWork {
            let reversedY = (effectiveSignY != 0 && currentAnim.vertical.isActive && currentAnim.vertical.sign != effectiveSignY)
            let reversedX = (effectiveSignX != 0 && currentAnim.horizontal.isActive && currentAnim.horizontal.sign != effectiveSignX)

            if currentAnim.mode != config.mode || currentAnim.intent != currentIntent {
                preOutputs.append(contentsOf: cancelAndSealActiveAnimation(emitTwoFingerTap: true))
            } else if reversedY || reversedX {
                let sealPackets = cancelAndSealActiveAnimation(emitTwoFingerTap: true)
                if config.instantReverseStop {
                    return ScrollEventHandlingOutcome(
                        classification: .interceptDiscrete(rawDirection: primaryRawDirection),
                        shouldSwallowOriginal: true,
                        immediateOutputs: sealPackets,
                        scheduledTargetPixelsY: 0,
                        scheduledTargetPixelsX: 0,
                        ticksPerSecond: 0.0,
                        wasInstantReverseStop: true,
                        needsFrameTimer: false
                    )
                } else {
                    preOutputs.append(contentsOf: sealPackets)
                }
            }
        }

        // 4. 基于硬件时间戳测量每轴 EWMA 拨速并计算目标步幅像素
        let hwTimestamp = input.effectiveHardwareTimestampSeconds
        let safeHeight = (viewportHeight.isFinite && viewportHeight > 0) ? viewportHeight : 1080.0
        let safeWidth = (viewportWidth.isFinite && viewportWidth > 0) ? viewportWidth : 1920.0

        var pxTickY = 0
        var pxTickX = 0
        var reportedRate = 0.0

        if effectiveSignY != 0 {
            let dirY = ScrollDirection(axis: .vertical, sign: effectiveSignY)
            let analysisY = tickAnalyzer.recordTick(direction: dirY, timestamp: hwTimestamp, mode: config.mode)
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
            let analysisX = horizontalTickAnalyzer.recordTick(direction: dirX, timestamp: hwTimestamp, mode: config.mode)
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

        // 5. Linear 即时步进模式（单包直接发射，支持单轴与双轴同时输出）
        if config.mode == .linear {
            if isAnimating || phaseLifecycle != .idle {
                preOutputs.append(contentsOf: cancelAndSealActiveAnimation(emitTwoFingerTap: true))
            }
            let signedY = Int32(clamping: effectiveSignY * pxTickY)
            let signedX = Int32(clamping: effectiveSignX * pxTickX)
            let packet = SyntheticEventOutput.lineScroll(
                pixelY: signedY,
                pixelX: signedX,
                lineY: Self.computeLineDelta(fromPixels: signedY),
                lineX: Self.computeLineDelta(fromPixels: signedX),
                isDirectionInverted: config.invertMouseScroll,
                flagsRawValue: flags.rawValue
            )
            preOutputs.append(packet)
            return ScrollEventHandlingOutcome(
                classification: .interceptDiscrete(rawDirection: primaryRawDirection),
                shouldSwallowOriginal: true,
                immediateOutputs: preOutputs,
                scheduledTargetPixelsY: signedY,
                scheduledTargetPixelsX: signedX,
                ticksPerSecond: reportedRate,
                wasInstantReverseStop: false,
                needsFrameTimer: false
            )
        }

        // 6. 平滑模式（smoothRegular / smoothHigh）：维护原生阶段机并施加 2.5x 视口防暴冲硬上限
        let wasIdleBeforeTick = !isAnimating
        if config.mode == .smoothRegular {
            if phaseLifecycle == .gestureActive || phaseLifecycle == .momentumActive {
                preOutputs.append(contentsOf: cancelAndSealActiveAnimation(emitTwoFingerTap: true))
            }
            if wasIdleBeforeTick || phaseLifecycle == .idle {
                subPixel.reset()
                horizontalSubPixel.reset()
            }
            phaseLifecycle = .continuousUnphased
        } else {
            switch phaseLifecycle {
            case .momentumActive:
                // 惯性中途同向续拨：先发 MomentumPhase = .end(3), delta=(0,0) 闭合旧惯性，再重起 Gesture .began(1)
                preOutputs.append(.pixelScroll(
                    pixelY: 0,
                    pixelX: 0,
                    scrollPhaseRaw: 0,
                    momentumPhaseRaw: CGMomentumScrollPhase.end.rawValue,
                    isDirectionInverted: config.invertMouseScroll,
                    flagsRawValue: 0
                ))
                phaseLifecycle = .gesturePendingBegan
                gesturePhaseStartTimestamp = input.timestampSeconds
                subPixel.prepareForNewGestureKeepingRemainder()
                horizontalSubPixel.prepareForNewGestureKeepingRemainder()

            case .idle, .continuousUnphased:
                phaseLifecycle = .gesturePendingBegan
                gesturePhaseStartTimestamp = input.timestampSeconds
                subPixel.reset()
                horizontalSubPixel.reset()

            case .gesturePendingBegan, .gestureActive:
                gesturePhaseStartTimestamp = input.timestampSeconds
            }
        }

        let safeHz = max(30.0, min(frameRateHz.isFinite ? frameRateHz : 120.0, 480.0))
        let firstFrameDt = 1.0 / safeHz
        let maxTotalY = max(1, Int((Self.maxPendingViewportMultiple * safeHeight).rounded(.down)))
        let maxTotalX = max(1, Int((Self.maxPendingViewportMultiple * safeWidth).rounded(.down)))

        var nextVert = activeAnimation?.vertical ?? AxisAnimationChannel()
        var scheduledY: Int32 = 0
        if effectiveSignY != 0 {
            let remY = nextVert.remainingPixels
            let clampedNewTotalY = min(remY + pxTickY, maxTotalY)
            let acceptedDeltaY = max(0, clampedNewTotalY - remY)
            scheduledY = Int32(clamping: effectiveSignY * acceptedDeltaY)
            if !nextVert.isActive {
                subPixel.markNewImpulseIfIdle(currentlyAnimating: false)
            }
            nextVert = AxisAnimationChannel(
                sign: effectiveSignY,
                curve: ViscousDampingCurve(distance: Double(clampedNewTotalY), mode: config.mode),
                originTimestamp: input.timestampSeconds - firstFrameDt,
                lastCurvePosition: 0.0,
                targetTotalPixels: clampedNewTotalY,
                emittedTotalPixels: 0
            )
        }

        var nextHoriz = activeAnimation?.horizontal ?? AxisAnimationChannel()
        var scheduledX: Int32 = 0
        if effectiveSignX != 0 {
            let remX = nextHoriz.remainingPixels
            let clampedNewTotalX = min(remX + pxTickX, maxTotalX)
            let acceptedDeltaX = max(0, clampedNewTotalX - remX)
            scheduledX = Int32(clamping: effectiveSignX * acceptedDeltaX)
            if !nextHoriz.isActive {
                horizontalSubPixel.markNewImpulseIfIdle(currentlyAnimating: false)
            }
            nextHoriz = AxisAnimationChannel(
                sign: effectiveSignX,
                curve: ViscousDampingCurve(distance: Double(clampedNewTotalX), mode: config.mode),
                originTimestamp: input.timestampSeconds - firstFrameDt,
                lastCurvePosition: 0.0,
                targetTotalPixels: clampedNewTotalX,
                emittedTotalPixels: 0
            )
        }

        activeAnimation = ActiveAnimationState(
            mode: config.mode,
            intent: currentIntent,
            vertical: nextVert,
            horizontal: nextHoriz,
            flagsRawValue: flags.rawValue,
            isDirectionInverted: config.invertMouseScroll
        )

        // 立即推进首帧，确保 0 启动延迟发出首帧非零像素（及 .began 阶段）
        let firstFrameOutputs = stepFrame(at: input.timestampSeconds)
        preOutputs.append(contentsOf: firstFrameOutputs)

        return ScrollEventHandlingOutcome(
            classification: .interceptDiscrete(rawDirection: primaryRawDirection),
            shouldSwallowOriginal: true,
            immediateOutputs: preOutputs,
            scheduledTargetPixelsY: scheduledY,
            scheduledTargetPixelsX: scheduledX,
            ticksPerSecond: reportedRate,
            wasInstantReverseStop: false,
            needsFrameTimer: isAnimating
        )
    }

    // MARK: - 3. 帧驱动步进（支持双轴正交亚像素守恒步进）

    public mutating func stepFrame(at timestamp: Double) -> [SyntheticEventOutput] {
        guard var anim = activeAnimation, anim.hasAnyRemainingWork else {
            activeAnimation = nil
            return []
        }

        let (stepSignedY, vertFinished) = Self.advanceChannel(
            &anim.vertical,
            accumulator: &subPixel,
            at: timestamp
        )
        let (stepSignedX, horizFinished) = Self.advanceChannel(
            &anim.horizontal,
            accumulator: &horizontalSubPixel,
            at: timestamp
        )

        let allFinished = vertFinished && horizFinished

        // 中间零帧跳过不发（严禁在 Began/Changed 发送 (0,0) 清零宿主惯性初速）
        if !allFinished && stepSignedY == 0 && stepSignedX == 0 {
            activeAnimation = anim
            return []
        }

        var outputs: [SyntheticEventOutput] = []

        if stepSignedY != 0 || stepSignedX != 0 {
            switch phaseLifecycle {
            case .idle, .continuousUnphased:
                outputs.append(.pixelScroll(
                    pixelY: stepSignedY,
                    pixelX: stepSignedX,
                    scrollPhaseRaw: 0,
                    momentumPhaseRaw: CGMomentumScrollPhase.none.rawValue,
                    isDirectionInverted: anim.isDirectionInverted,
                    flagsRawValue: anim.flagsRawValue
                ))

            case .gesturePendingBegan:
                phaseLifecycle = .gestureActive
                outputs.append(.pixelScroll(
                    pixelY: stepSignedY,
                    pixelX: stepSignedX,
                    scrollPhaseRaw: CGScrollPhase.began.rawValue,
                    momentumPhaseRaw: CGMomentumScrollPhase.none.rawValue,
                    isDirectionInverted: anim.isDirectionInverted,
                    flagsRawValue: anim.flagsRawValue
                ))

            case .gestureActive:
                let gestureElapsed = max(0.0, timestamp - gesturePhaseStartTimestamp)
                // 仅当动画尚未到达终点（!allFinished）且越过 120ms 手势窗口时才转入 Momentum，
                // 避免迟到尾帧在同一批次连发 Ended -> MomentumBegin -> MomentumEnd！
                let shouldTransitionToMomentum = !allFinished && (gestureElapsed > Self.minGesturePhaseDuration)

                if shouldTransitionToMomentum {
                    outputs.append(.pixelScroll(
                        pixelY: 0,
                        pixelX: 0,
                        scrollPhaseRaw: CGScrollPhase.ended.rawValue,
                        momentumPhaseRaw: CGMomentumScrollPhase.none.rawValue,
                        isDirectionInverted: anim.isDirectionInverted,
                        flagsRawValue: 0
                    ))
                    phaseLifecycle = .momentumActive
                    outputs.append(.pixelScroll(
                        pixelY: stepSignedY,
                        pixelX: stepSignedX,
                        scrollPhaseRaw: 0,
                        momentumPhaseRaw: CGMomentumScrollPhase.begin.rawValue,
                        isDirectionInverted: anim.isDirectionInverted,
                        flagsRawValue: anim.flagsRawValue
                    ))
                } else {
                    outputs.append(.pixelScroll(
                        pixelY: stepSignedY,
                        pixelX: stepSignedX,
                        scrollPhaseRaw: CGScrollPhase.changed.rawValue,
                        momentumPhaseRaw: CGMomentumScrollPhase.none.rawValue,
                        isDirectionInverted: anim.isDirectionInverted,
                        flagsRawValue: anim.flagsRawValue
                    ))
                }

            case .momentumActive:
                outputs.append(.pixelScroll(
                    pixelY: stepSignedY,
                    pixelX: stepSignedX,
                    scrollPhaseRaw: 0,
                    momentumPhaseRaw: CGMomentumScrollPhase.continuous.rawValue,
                    isDirectionInverted: anim.isDirectionInverted,
                    flagsRawValue: anim.flagsRawValue
                ))
            }
        }

        if allFinished {
            outputs.append(contentsOf: buildClosurePackets(
                isInverted: anim.isDirectionInverted,
                flagsRawValue: anim.flagsRawValue,
                emitTwoFingerTap: true
            ))
            activeAnimation = nil
            phaseLifecycle = .idle
            subPixel.reset()
            horizontalSubPixel.reset()
        } else {
            activeAnimation = anim
        }

        return outputs
    }

    private static func advanceChannel(
        _ channel: inout AxisAnimationChannel,
        accumulator: inout SubPixelAccumulator,
        at timestamp: Double
    ) -> (signedPixels: Int32, isFinished: Bool) {
        guard channel.isActive else {
            return (0, true)
        }

        let rawElapsed = timestamp - channel.originTimestamp
        let elapsed = rawElapsed.isFinite ? max(0.0, rawElapsed) : channel.curve.duration
        let isFinished = (elapsed >= channel.curve.duration)
        let sampledPosition = isFinished
            ? Double(channel.targetTotalPixels)
            : channel.curve.position(at: elapsed)

        // 严格单调不变量 1：即使外部传入逆序时间戳，曲线采样位置永不倒退，彻底杜绝重复计步超调
        let desiredPosition = min(
            Double(channel.targetTotalPixels),
            max(channel.lastCurvePosition, sampledPosition)
        )
        let deltaFloat = max(0.0, desiredPosition - channel.lastCurvePosition)
        channel.lastCurvePosition = desiredPosition

        // 严格单调不变量 2：任一帧整数步长永不超出剩余目标像素预算
        let remainingBudget = max(0, channel.targetTotalPixels - channel.emittedTotalPixels)
        var stepUnsigned = accumulator.consume(deltaFloat)
        if isFinished {
            _ = accumulator.finishCycle()
            stepUnsigned = Int32(clamping: remainingBudget)
        } else {
            stepUnsigned = max(0, min(stepUnsigned, Int32(clamping: remainingBudget)))
        }

        if stepUnsigned > 0 {
            channel.emittedTotalPixels += Int(stepUnsigned)
        }
        if isFinished {
            channel.emittedTotalPixels = channel.targetTotalPixels
        }

        let signedStep = Int32(channel.sign) * stepUnsigned
        return (signedStep, isFinished)
    }

    // MARK: - 4. 急停与异常中断闭合

    public mutating func cancelAndSealActiveAnimation(emitTwoFingerTap: Bool = true) -> [SyntheticEventOutput] {
        let isInverted = activeAnimation?.isDirectionInverted ?? true
        let hadOpenPhase = (phaseLifecycle == .gestureActive || phaseLifecycle == .momentumActive)
        let outputs = hadOpenPhase
            ? buildClosurePackets(isInverted: isInverted, flagsRawValue: 0, emitTwoFingerTap: emitTwoFingerTap)
            : []

        activeAnimation = nil
        phaseLifecycle = .idle
        subPixel.reset()
        horizontalSubPixel.reset()
        tickAnalyzer.resetAll()
        horizontalTickAnalyzer.resetAll()
        return outputs
    }

    private func buildClosurePackets(
        isInverted: Bool,
        flagsRawValue: UInt64,
        emitTwoFingerTap: Bool
    ) -> [SyntheticEventOutput] {
        _ = flagsRawValue
        let hasOpenPhasedGesture = (phaseLifecycle == .gestureActive || phaseLifecycle == .momentumActive)
        guard hasOpenPhasedGesture else {
            return []
        }

        var packets: [SyntheticEventOutput] = []
        packets.reserveCapacity(emitTwoFingerTap ? 3 : 1)

        switch phaseLifecycle {
        case .gestureActive:
            packets.append(.pixelScroll(
                pixelY: 0,
                pixelX: 0,
                scrollPhaseRaw: CGScrollPhase.ended.rawValue,
                momentumPhaseRaw: CGMomentumScrollPhase.none.rawValue,
                isDirectionInverted: isInverted,
                flagsRawValue: 0
            ))
        case .momentumActive:
            packets.append(.pixelScroll(
                pixelY: 0,
                pixelX: 0,
                scrollPhaseRaw: 0,
                momentumPhaseRaw: CGMomentumScrollPhase.end.rawValue,
                isDirectionInverted: isInverted,
                flagsRawValue: 0
            ))
        case .idle, .continuousUnphased, .gesturePendingBegan:
            break
        }

        if emitTwoFingerTap {
            // 双指轻触封口：mayBegin(128) -> cancelled(8)，掐断 Xcode/Catalyst 自发惯性并防浏览器悬停锁死
            packets.append(.pixelScroll(
                pixelY: 0,
                pixelX: 0,
                scrollPhaseRaw: CGScrollPhase.mayBegin.rawValue,
                momentumPhaseRaw: CGMomentumScrollPhase.none.rawValue,
                isDirectionInverted: isInverted,
                flagsRawValue: 0
            ))
            packets.append(.pixelScroll(
                pixelY: 0,
                pixelX: 0,
                scrollPhaseRaw: CGScrollPhase.cancelled.rawValue,
                momentumPhaseRaw: CGMomentumScrollPhase.none.rawValue,
                isDirectionInverted: isInverted,
                flagsRawValue: 0
            ))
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
