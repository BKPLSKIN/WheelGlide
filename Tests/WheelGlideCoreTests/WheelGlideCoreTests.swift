import AppKit
import CoreGraphics
import Foundation
import os
import Testing
@testable import WheelGlideCore

// MARK: - 测试用无副作用 Mock LaunchCtl 执行器

private final class MockLaunchCtlExecutor: LaunchCtlExecuting, @unchecked Sendable {
    struct State {
        var serviceLabel: String = AppIdentity.defaultBundleID
        var recordedCommands: [[String]] = []
        var isLoaded: Bool = false
        var isDisabled: Bool = false
        var loadedPID: Int32? = nil
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    init(serviceLabel: String = AppIdentity.defaultBundleID) {
        stateLock.withLock { $0.serviceLabel = serviceLabel }
    }

    var recordedCommands: [[String]] {
        stateLock.withLock { $0.recordedCommands }
    }

    func configure(isLoaded: Bool, isDisabled: Bool, loadedPID: Int32?) {
        stateLock.withLock { state in
            state.isLoaded = isLoaded
            state.isDisabled = isDisabled
            state.loadedPID = loadedPID
        }
    }

    func clearRecordedCommands() {
        stateLock.withLock { $0.recordedCommands.removeAll() }
    }

    func runLaunchCtl(arguments: [String]) throws -> LaunchCtlCommandResult {
        stateLock.withLock { state in
            state.recordedCommands.append(arguments)
            guard let sub = arguments.first else {
                return LaunchCtlCommandResult(exitCode: 1, stderr: "missing subcommand")
            }

            switch sub {
            case "print":
                guard state.isLoaded else {
                    return LaunchCtlCommandResult(
                        exitCode: 113,
                        stderr: "Could not find service \"\(state.serviceLabel)\" in domain"
                    )
                }
                var out = "gui/501/\(state.serviceLabel) = {\n\tstate = running\n"
                if let pid = state.loadedPID {
                    out += "\tpid = \(pid)\n"
                }
                out += "}\n"
                return LaunchCtlCommandResult(exitCode: 0, stdout: out)

            case "print-disabled":
                let flagStr = state.isDisabled ? "disabled" : "enabled"
                let out = "disabled services = {\n\t\"\(state.serviceLabel)\" => \(flagStr)\n}\n"
                return LaunchCtlCommandResult(exitCode: 0, stdout: out)

            case "enable":
                state.isDisabled = false
                return LaunchCtlCommandResult(exitCode: 0)

            case "disable":
                state.isDisabled = true
                return LaunchCtlCommandResult(exitCode: 0)

            case "bootstrap":
                state.isLoaded = true
                if state.loadedPID == nil {
                    state.loadedPID = 5150
                }
                return LaunchCtlCommandResult(exitCode: 0)

            case "bootout":
                state.isLoaded = false
                state.loadedPID = nil
                return LaunchCtlCommandResult(exitCode: 0)

            default:
                return LaunchCtlCommandResult(exitCode: 1, stderr: "unsupported subcommand \(sub)")
            }
        }
    }
}

@Suite("WheelGlideCore 第一性原理物理引擎与跨外设状态机测试")
struct WheelGlideCoreTests {

    // MARK: - 1. 去加速还原、智能默认方向与去品牌化身份契约

    @Test("剥离系统非线性加速污染：慢拨 lineDelta=0 不丢步，三档基准步长精确命中 24/36/52 px")
    func deaccelerationRestoresExactBaselineSteps() {
        for (preset, expectedPx) in [(ScrollSpeedPreset.low, Int32(24)), (.medium, 36), (.high, 52)] {
            let invertedConfig = WheelGlideConfig(
                invertMouseScroll: true,
                mode: .linear,
                speedPreset: preset,
                stepSizeMultiplier: 1.0
            )

            var smSlow = ScrollEngineStateMachine()
            let slowRaw = RawScrollEventInput(
                pointDeltaAxis1: 1,
                lineDeltaAxis1: 0,
                timestampSeconds: 10.0
            )
            let outSlow = smSlow.handleScrollEvent(slowRaw, config: invertedConfig, frontmostBundleID: "com.apple.Safari")
            #expect(outSlow.shouldSwallowOriginal == true)
            #expect(outSlow.scheduledTargetPixelsY == -expectedPx)

            var smPolluted = ScrollEngineStateMachine()
            let pollutedRaw = RawScrollEventInput(
                pointDeltaAxis1: 148,
                lineDeltaAxis1: 14,
                timestampSeconds: 20.0
            )
            let outPolluted = smPolluted.handleScrollEvent(pollutedRaw, config: invertedConfig, frontmostBundleID: "com.apple.Safari")
            #expect(outPolluted.shouldSwallowOriginal == true)
            #expect(outPolluted.scheduledTargetPixelsY == -expectedPx)
            #expect(outSlow.immediateOutputs == outPolluted.immediateOutputs)

            let directConfig = WheelGlideConfig(
                invertMouseScroll: false,
                mode: .linear,
                speedPreset: preset,
                stepSizeMultiplier: 1.0
            )
            var smDirect = ScrollEngineStateMachine()
            let outDirect = smDirect.handleScrollEvent(slowRaw, config: directConfig, frontmostBundleID: "com.apple.Safari")
            #expect(outDirect.scheduledTargetPixelsY == expectedPx)
        }
    }

    @Test("首次启动智能默认方向、默认关闭连拨飞轮与中性双语显示名称契约")
    func smartInitialDirectionNeutralBrandingAndAppIdentity() {
        // 1) 自然滚动解析与无 config.json 首次启动默认方向
        #expect(SystemEnvironmentSupport.parseNaturalScrollingPreference(nil) == true)
        #expect(SystemEnvironmentSupport.parseNaturalScrollingPreference(NSNumber(value: true)) == true)
        #expect(SystemEnvironmentSupport.parseNaturalScrollingPreference(NSNumber(value: false)) == false)

        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("NonExistent_\(UUID().uuidString).json")
        let cfgWhenNaturalOn = ConfigPersistence.load(from: missingURL, naturalScrollingProvider: { true })
        let cfgWhenNaturalOff = ConfigPersistence.load(from: missingURL, naturalScrollingProvider: { false })
        #expect(cfgWhenNaturalOn.invertMouseScroll == true)
        #expect(cfgWhenNaturalOff.invertMouseScroll == false)
        // 首发默认关闭额外连拨飞轮，防自由轮暴冲
        #expect(cfgWhenNaturalOn.fastScrollFlywheel == false)
        #expect(cfgWhenNaturalOff.fastScrollFlywheel == false)

        // 2) 中性双语模式文案（零外部竞品商标字样）
        #expect(ScrollMode.linear.localizedDisplayName(chinese: true) == "即时步进")
        #expect(ScrollMode.smoothRegular.localizedDisplayName(chinese: true) == "常规顺滑")
        #expect(ScrollMode.smoothHigh.localizedDisplayName(chinese: true) == "阻尼惯性")

        #expect(ScrollMode.linear.localizedDisplayName(chinese: false) == "Crisp Steps")
        #expect(ScrollMode.smoothRegular.localizedDisplayName(chinese: false) == "Smooth")
        #expect(ScrollMode.smoothHigh.localizedDisplayName(chinese: false) == "Damped Inertia")

        for mode in ScrollMode.allCases {
            #expect(!mode.localizedSubtitle(chinese: true).isEmpty)
            #expect(!mode.localizedSubtitle(chinese: false).isEmpty)
        }

        // 3) 开源默认身份常量与 POSIX 语言环境变量优先级（忽略 C.UTF-8 / POSIX 回退系统语言）
        #expect(AppIdentity.defaultBundleID == "io.github.wheelglide.app")
        #expect(AppIdentity.appSupportDirectoryName == "WheelGlide")
        #expect(AppIdentity.appBundleName == "WheelGlide.app")
        #expect(AppIdentity.executableName == "WheelGlide")

        // 中文系统下显式传 LANG=en_US.UTF-8 -> 强制输出英文 (false)
        #expect(AppIdentity.resolvePrefersChinese(
            environment: ["LANG": "en_US.UTF-8"],
            bundlePreferredLocalizations: ["zh-Hans"],
            systemPreferredLanguages: ["zh-Hans-SG", "en-SG"]
        ) == false)

        // 英文系统下显式传 LANG=zh_CN.UTF-8 -> 强制输出中文 (true)
        #expect(AppIdentity.resolvePrefersChinese(
            environment: ["LANG": "zh_CN.UTF-8"],
            bundlePreferredLocalizations: ["en"],
            systemPreferredLanguages: ["en-US"]
        ) == true)

        // Shell 默认中性编码占位值 C / C.UTF-8 / POSIX / UTF-8 -> 必须忽略并回退系统首选语言！
        for neutral in ["C", "C.UTF-8", "POSIX", "UTF-8", ".UTF-8", ""] {
            #expect(AppIdentity.parseLocaleTagForChinesePreference(neutral) == nil)
            #expect(AppIdentity.resolvePrefersChinese(
                environment: ["LANG": neutral],
                bundlePreferredLocalizations: ["zh-Hans"],
                systemPreferredLanguages: ["zh-Hans-SG"]
            ) == true)
            #expect(AppIdentity.resolvePrefersChinese(
                environment: ["LANG": neutral],
                bundlePreferredLocalizations: ["en"],
                systemPreferredLanguages: ["en-US"]
            ) == false)
        }

        // 优先级顺序验证：WHEELGLIDE_LANG > LC_ALL > LC_MESSAGES > LANG（且高优先级为 C.UTF-8 时继续看低优先级或回退）
        #expect(AppIdentity.resolvePrefersChinese(
            environment: ["WHEELGLIDE_LANG": "zh", "LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8"],
            systemPreferredLanguages: ["en-US"]
        ) == true)
        #expect(AppIdentity.resolvePrefersChinese(
            environment: ["LC_ALL": "en_US.UTF-8", "LC_MESSAGES": "zh_CN.UTF-8", "LANG": "zh_CN.UTF-8"],
            systemPreferredLanguages: ["zh-Hans-CN"]
        ) == false)
        #expect(AppIdentity.resolvePrefersChinese(
            environment: ["LC_MESSAGES": "zh_CN.UTF-8", "LANG": "en_US.UTF-8"],
            systemPreferredLanguages: ["en-US"]
        ) == true)
    }

    // MARK: - 2. 连续手势隔离、双轴离散轨迹球斜滚与 line-only / fixedPt-only 兼容

    @Test("触控板连续手势与新魔数 100% 透传；双轴离散斜滚、line-only 及 fixedPt-only 离散包精确拦截")
    func continuousPassThroughAndDualAxisDiscreteInterception() {
        let config = WheelGlideConfig(invertMouseScroll: true, mode: .smoothHigh, speedPreset: .medium)
        var sm = ScrollEngineStateMachine()

        // 1) 触控板 / Magic Mouse / 数位板连续事件原样放行
        let continuousCases: [RawScrollEventInput] = [
            RawScrollEventInput(isContinuous: 1, pointDeltaAxis1: -12, timestampSeconds: 1.0),
            RawScrollEventInput(isContinuous: 0, scrollPhase: Int64(CGScrollPhase.began.rawValue), pointDeltaAxis1: -5, timestampSeconds: 1.1),
            RawScrollEventInput(isContinuous: 0, momentumPhase: Int64(CGMomentumScrollPhase.continuous.rawValue), pointDeltaAxis1: -8, timestampSeconds: 1.2),
            RawScrollEventInput(tabletDeviceID: 2, pointDeltaAxis1: -3, timestampSeconds: 1.3)
        ]
        for ev in continuousCases {
            let res = sm.handleScrollEvent(ev, config: config, frontmostBundleID: "com.apple.Safari")
            #expect(res.classification == .passThroughContinuous)
            #expect(res.shouldSwallowOriginal == false)
            #expect(res.immediateOutputs.isEmpty)
        }

        // 2) 自合成事件 64 位新魔数 0x5748_4C47_4C49_4445 防重入放行
        let ownSynthetic = RawScrollEventInput(
            pointDeltaAxis1: -15,
            timestampSeconds: 1.5,
            eventSourceUserData: ScrollEngineStateMachine.syntheticUserDataMagic
        )
        let rMagic = sm.handleScrollEvent(ownSynthetic, config: config, frontmostBundleID: "com.apple.Safari")
        #expect(rMagic.classification == .ownSynthetic)
        #expect(rMagic.shouldSwallowOriginal == false)

        // 3) 双轴离散轨迹球/斜滚事件（isContinuous == 0, Axis1 = +10, Axis2 = -10）：
        // v1.1 默认 invertHorizontalScroll == false，故 Y 反转（-36）而真实 Axis2 保持原极性（-36）；
        // 显式开启 invertHorizontalScroll == true 时双轴同步反转（Y=-36, X=+36）！
        var diagSM = ScrollEngineStateMachine()
        let diagonalDiscrete = RawScrollEventInput(
            isContinuous: 0,
            pointDeltaAxis1: 10,
            pointDeltaAxis2: -10,
            lineDeltaAxis1: 1,
            lineDeltaAxis2: -1,
            timestampSeconds: 2.0
        )
        let diagOut = diagSM.handleScrollEvent(diagonalDiscrete, config: config, frontmostBundleID: "com.apple.Safari")
        #expect(diagOut.shouldSwallowOriginal == true)
        #expect(diagOut.scheduledTargetPixelsY == -36)
        #expect(diagOut.scheduledTargetPixelsX == -36)

        var allDiagPackets = diagOut.immediateOutputs
        var t = 2.0
        var guardSteps = 0
        while diagSM.isAnimating && guardSteps < 200 {
            t += 1.0 / 120.0
            guardSteps += 1
            allDiagPackets.append(contentsOf: diagSM.stepFrame(at: t))
        }
        var sumY: Int32 = 0
        var sumX: Int32 = 0
        for pkt in allDiagPackets {
            if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                sumY += py
                sumX += px
            }
        }
        #expect(sumY == -36)
        #expect(sumX == -36)

        let bothInvertedCfg = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium,
            invertHorizontalScroll: true
        )
        var bothInvertedSM = ScrollEngineStateMachine()
        let bothOut = bothInvertedSM.handleScrollEvent(diagonalDiscrete, config: bothInvertedCfg, frontmostBundleID: "com.apple.Safari")
        #expect(bothOut.scheduledTargetPixelsY == -36)
        #expect(bothOut.scheduledTargetPixelsX == 36)

        // 4) point == 0 但 line != 0 的离散包
        let linearConfig = WheelGlideConfig(invertMouseScroll: true, mode: .linear, speedPreset: .medium)
        var lineOnlySM = ScrollEngineStateMachine()
        let lineOnlyOut = lineOnlySM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 0, lineDeltaAxis1: -1, timestampSeconds: 3.0),
            config: linearConfig,
            frontmostBundleID: "com.apple.Safari"
        )
        #expect(lineOnlyOut.shouldSwallowOriginal == true)
        #expect(lineOnlyOut.scheduledTargetPixelsY == 36)

        // 5) point == 0 && line == 0 但 fixedPtDelta != 0 的高精度离散包
        var fixedOnlySM = ScrollEngineStateMachine()
        let fixedOnlyOut = fixedOnlySM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 0, lineDeltaAxis1: 0, fixedPtDeltaAxis1: 0.25, timestampSeconds: 4.0),
            config: linearConfig,
            frontmostBundleID: "com.apple.Safari"
        )
        #expect(fixedOnlyOut.shouldSwallowOriginal == true)
        #expect(fixedOnlyOut.scheduledTargetPixelsY == -36)
    }

    @Test("HID 设备过滤：排除内置触控板与 Apple VID 0x05AC/0x004C，保留第三方 USB/BLE 外接鼠标")
    func hidDeviceFilteringRules() {
        #expect(HIDDeviceDetector.shouldIncludeDevice(
            productName: "Apple Internal Keyboard / Trackpad",
            transport: "FIFO",
            vendorID: 0x0000,
            productID: 0x0000,
            isBuiltIn: true,
            supportsGestureScrolling: true
        ) == false)

        #expect(HIDDeviceDetector.shouldIncludeDevice(
            productName: "Magic Mouse",
            transport: "Bluetooth",
            vendorID: 0x05AC,
            productID: 0x0269,
            isBuiltIn: false,
            supportsGestureScrolling: true
        ) == false)

        #expect(HIDDeviceDetector.shouldIncludeDevice(
            productName: "Magic Trackpad",
            transport: "Bluetooth Low Energy",
            vendorID: 0x004C,
            productID: 0x0265,
            isBuiltIn: false,
            supportsGestureScrolling: false
        ) == false)

        #expect(HIDDeviceDetector.shouldIncludeDevice(
            productName: "Keychron Ultra-Link 8K",
            transport: "USB",
            vendorID: 0x3434,
            productID: 0xD028,
            isBuiltIn: false,
            supportsGestureScrolling: false
        ) == true)

        #expect(HIDDeviceDetector.shouldIncludeDevice(
            productName: "MX Master 3S",
            transport: "Bluetooth Low Energy",
            vendorID: 0x046D,
            productID: 0xB034,
            isBuiltIn: false,
            supportsGestureScrolling: false
        ) == true)
    }

    // MARK: - 3. 亚像素累加器千帧守恒与 Int32 精确极值边界

    @Test("亚像素残差累加器：首帧非零、中间零帧跳过、千帧总位移 0 误差及 Int32 极值精确钳制")
    func subPixelAccumulatorConservationAndExactInt32Bounds() {
        var accPos = SubPixelAccumulator()
        var posSum: Int32 = 0
        var zeroFrameCount = 0
        for idx in 0..<1000 {
            let emitted = accPos.consume(0.09)
            if idx == 0 {
                #expect(emitted == 1)
            } else if emitted == 0 {
                zeroFrameCount += 1
            }
            posSum += emitted
        }
        posSum += accPos.finishCycle()
        #expect(posSum == 90)
        #expect(zeroFrameCount > 900)

        let curve = ViscousDampingCurve(distance: 373.0, mode: .smoothHigh)
        var accNeg = SubPixelAccumulator()
        var negSum: Int32 = 0
        var prevPos = 0.0
        for frame in 1...1000 {
            let t = curve.duration * Double(frame) / 1000.0
            let curPos = curve.position(at: t)
            let delta = -(curPos - prevPos)
            prevPos = curPos
            let emitted = accNeg.consume(delta)
            if frame == 1 {
                #expect(emitted <= -1)
            }
            negSum += emitted
        }
        negSum += accNeg.finishCycle()
        #expect(negSum == -373)

        // 验证合法负数 -2147483647 不会被提前误钳为 Int32.min (-2147483648)
        var exactMinPlusOne = SubPixelAccumulator()
        #expect(exactMinPlusOne.consume(-2_147_483_647.0) == -2_147_483_647)
        var exactMin = SubPixelAccumulator()
        #expect(exactMin.consume(Double(Int32.min)) == Int32.min)
    }

    // MARK: - 4. 新第一性原理物理模型：EWMA 拨速、BLE 硬件时间戳、Michaelis-Menten 与粘性指数衰减

    @Test("解析粘性指数衰减曲线单调性与边界：smoothRegular(45/160ms) 与 smoothHigh(85/320ms) 严格单调凹收敛")
    func viscousDampingCurveMonotonicityAndAnalyticalVelocity() {
        #expect(ViscousDampingCurve(distance: 100, mode: .smoothRegular).tau == 0.045)
        #expect(ViscousDampingCurve(distance: 100, mode: .smoothRegular).duration == 0.160)
        #expect(ViscousDampingCurve(distance: 100, mode: .smoothHigh).tau == 0.085)
        #expect(ViscousDampingCurve(distance: 100, mode: .smoothHigh).duration == 0.320)

        for mode in [ScrollMode.smoothRegular, ScrollMode.smoothHigh] {
            for targetDist in [12.0, 36.0, 180.0, 2700.0] {
                let curve = ViscousDampingCurve(distance: targetDist, mode: mode)
                #expect(curve.position(at: 0.0) == 0.0)
                #expect(abs(curve.position(at: curve.duration) - targetDist) < 1e-9)

                var lastPos = 0.0
                var lastVel = curve.velocity(at: 0.0)
                #expect(lastVel > 0.0)

                let samples = 320
                for i in 1..<samples {
                    let t = curve.duration * Double(i) / Double(samples)
                    let p = curve.position(at: t)
                    let v = curve.velocity(at: t)
                    #expect(p > lastPos)
                    #expect(p < targetDist)
                    #expect(v < lastVel)
                    lastPos = p
                    lastVel = v
                }
                #expect(curve.velocity(at: curve.duration) == 0.0)
            }
        }
    }

    @Test("EWMA 拨速估计器、BLE 连接窗口排队抗突发与 Michaelis-Menten 饱和曲线验证")
    func ewmaEstimatorBleHardwareTimestampsAndMichaelisMentenCurve() {
        var analyzer = TickRateAnalyzer()
        let dir = ScrollDirection(axis: .vertical, sign: -1)

        // 首格静止起拨：smoothedVelocity == 0 -> 精确输出 s_base
        let t0 = analyzer.recordTick(direction: dir, timestamp: 1.000)
        #expect(t0.isFirstConsecutiveTick == true)
        #expect(t0.smoothedVelocity == 0.0)

        // 第 2 格间隔 25ms (v_1 = 40 ticks/s) -> v_hat_1 = 0.45 * 40 + 0.55 * 0 = 18.0
        let t1 = analyzer.recordTick(direction: dir, timestamp: 1.025)
        #expect(t1.isFirstConsecutiveTick == false)
        #expect(abs(t1.smoothedVelocity - 18.0) < 1e-9)

        // 第 3 格间隔 2ms -> 8ms BLE 下限钳制为 v_2 = 125.0 -> v_hat_2 = 0.45 * 125 + 0.55 * 18 = 66.15
        let t2 = analyzer.recordTick(direction: dir, timestamp: 1.027)
        #expect(abs(t2.clampedIntervalSeconds - 0.008) < 1e-9)
        #expect(abs(t2.smoothedVelocity - 66.15) < 1e-9)

        // 超过 180ms 重置窗口（停顿 220ms，由于上一轮仅 3 格 < 4 格，不触发连拨动量）
        let tReset = analyzer.recordTick(direction: dir, timestamp: 1.247)
        #expect(tReset.isFirstConsecutiveTick == true)
        #expect(tReset.smoothedVelocity == 0.0)
        #expect(tReset.consecutiveSwipeCount == 0)

        // Michaelis-Menten 半饱和点验证：当 v_hat == v_half (28.0) 时，s(28) == 36 + 0.5 * 84 == 78.0
        let medParams = ScrollSensitivityModel.saturationParameters(preset: .medium, preciseLowSpeed: false)
        #expect(abs(ScrollSensitivityModel.evaluateStepPixels(smoothedVelocity: 0.0, parameters: medParams) - 36.0) < 1e-9)
        #expect(abs(ScrollSensitivityModel.evaluateStepPixels(smoothedVelocity: 28.0, parameters: medParams) - 78.0) < 1e-9)

        // 有界线性动量倍率硬封顶 <= 3.0x
        #expect(ScrollSensitivityModel.flywheelMultiplier(consecutiveSwipes: 0) == 1.0)
        #expect(abs(ScrollSensitivityModel.flywheelMultiplier(consecutiveSwipes: 1) - 1.4) < 1e-9)
        #expect(ScrollSensitivityModel.flywheelMultiplier(consecutiveSwipes: 20) == 3.0)

        // BLE 突发合包实证：5 个包硬件时间戳间隔恒为 40ms (25 ticks/s)，但用户态回调全部在 t=0.160s 同一刻到达
        let linearCfg = WheelGlideConfig(invertMouseScroll: false, mode: .linear, speedPreset: .medium)
        var smQueued = ScrollEngineStateMachine()
        var smIdeal = ScrollEngineStateMachine()
        for idx in 0..<5 {
            let hwTime = Double(idx) * 0.040
            let outQueued = smQueued.handleScrollEvent(
                RawScrollEventInput(
                    pointDeltaAxis1: 1,
                    timestampSeconds: 0.160,
                    hardwareTimestampSeconds: hwTime
                ),
                config: linearCfg,
                frontmostBundleID: "com.apple.Safari"
            )
            let outIdeal = smIdeal.handleScrollEvent(
                RawScrollEventInput(
                    pointDeltaAxis1: 1,
                    timestampSeconds: hwTime,
                    hardwareTimestampSeconds: hwTime
                ),
                config: linearCfg,
                frontmostBundleID: "com.apple.Safari"
            )
            #expect(outQueued.scheduledTargetPixelsY == outIdeal.scheduledTargetPixelsY)
            #expect(abs(outQueued.ticksPerSecond - outIdeal.ticksPerSecond) < 1e-9)
        }
    }

    @Test("MX Master 自由飞轮防暴冲保护：高频脉冲下累计未发位移严格钳制在 2.5x 视口尺寸以内")
    func mxMasterFreeSpinClampedAtTwoPointFiveViewport() {
        let config = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .high,
            stepSizeMultiplier: 1.5,
            fastScrollFlywheel: true
        )
        let viewportHeight = 1080.0
        let maxCap = Int32(2.5 * viewportHeight) // 2700 px

        var sm = ScrollEngineStateMachine()
        var emittedDuringSpin: Int32 = 0

        // 模拟 150 个 5ms 间隔的自由飞轮脉冲同时灌入（仅首帧推进，模拟极高频刷轮积压）
        for i in 0..<150 {
            let t = Double(i) * 0.005
            let outcome = sm.handleScrollEvent(
                RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: t),
                config: config,
                frontmostBundleID: "com.apple.Safari",
                frameRateHz: 120.0,
                viewportHeight: viewportHeight
            )
            for pkt in outcome.immediateOutputs {
                if case let .pixelScroll(py, _, _, _, _, _) = pkt {
                    emittedDuringSpin += abs(py)
                }
            }
        }

        // 停止拨轮后跑完尾流：停轮后的总尾流绝不可能超过 2.5 * viewportHeight (2700 px)，且在 320ms 内彻底停稳！
        let stopTime = 149.0 * 0.005
        var coastingTailPixels: Int32 = 0
        var now = stopTime
        var framesAfterStop = 0
        while sm.isAnimating && framesAfterStop < 200 {
            now += 1.0 / 120.0
            framesAfterStop += 1
            for pkt in sm.stepFrame(at: now) {
                if case let .pixelScroll(py, _, _, _, _, _) = pkt {
                    coastingTailPixels += abs(py)
                }
            }
        }

        #expect(sm.isAnimating == false)
        #expect(coastingTailPixels <= maxCap)
        #expect((now - stopTime) <= ViscousDampingCurve.dampedDuration + 0.02)
        #expect(emittedDuringSpin > 0)
    }

    // MARK: - 5. 原生手势相位状态机、同向续拨与反向一格急停

    @Test("smoothHigh 完整黄金状态序列与像素严格守恒")
    func smoothHighFullPhaseLifecycleAndPixelConservation() throws {
        let config = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium
        )

        var sm = ScrollEngineStateMachine()
        var allPackets: [SyntheticEventOutput] = []

        let outcome = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 2, timestampSeconds: 10.0),
            config: config,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        allPackets.append(contentsOf: outcome.immediateOutputs)
        #expect(outcome.needsFrameTimer == true)
        #expect(outcome.scheduledTargetPixelsY == -36)

        var now = 10.0
        let dt = 1.0 / 120.0
        var guardCounter = 0
        while sm.isAnimating && guardCounter < 200 {
            now += dt
            guardCounter += 1
            allPackets.append(contentsOf: sm.stepFrame(at: now))
        }
        #expect(sm.isAnimating == false)

        var totalPixelsY: Int32 = 0
        var phasePairs: [(UInt32, UInt32, Int32)] = []
        for pkt in allPackets {
            guard case let .pixelScroll(py, px, sPhase, mPhase, inverted, _) = pkt else {
                Issue.record("Expected pixelScroll packet")
                continue
            }
            #expect(px == 0)
            #expect(inverted == true)
            #expect(sPhase == 0 || mPhase == 0)
            if sPhase == CGScrollPhase.began.rawValue || sPhase == CGScrollPhase.changed.rawValue {
                #expect(py != 0)
            }
            totalPixelsY += py
            phasePairs.append((sPhase, mPhase, py))
        }

        #expect(totalPixelsY == -36)
        #expect(phasePairs.first?.0 == CGScrollPhase.began.rawValue)

        let endedIdx = phasePairs.firstIndex { $0.0 == CGScrollPhase.ended.rawValue && $0.2 == 0 }
        let momBeginIdx = phasePairs.firstIndex { $0.1 == CGMomentumScrollPhase.begin.rawValue && $0.2 != 0 }
        let momEndIdx = phasePairs.firstIndex { $0.1 == CGMomentumScrollPhase.end.rawValue && $0.2 == 0 }
        #expect(endedIdx != nil)
        #expect(momBeginIdx != nil)
        #expect(momEndIdx != nil)
        if let eIdx = endedIdx, let mbIdx = momBeginIdx, let meIdx = momEndIdx {
            #expect(mbIdx == eIdx + 1)
            #expect(meIdx > mbIdx)
        }

        try #require(phasePairs.count >= 4)
        #expect(phasePairs[phasePairs.count - 2] == (CGScrollPhase.mayBegin.rawValue, 0, 0))
        #expect(phasePairs[phasePairs.count - 1] == (CGScrollPhase.cancelled.rawValue, 0, 0))
    }

    @Test("惯性阶段中途同向续拨：先发 Momentum.end(0) 闭合旧惯性，再重起 Gesture.began 且两格像素守恒")
    func sameDirectionTickDuringMomentumClosesAndRestartsGesture() {
        let config = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium
        )

        var sm = ScrollEngineStateMachine()
        var allPackets: [SyntheticEventOutput] = []

        // 第 1 格 (-36 px)
        let out1 = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.0),
            config: config,
            frontmostBundleID: "com.google.Chrome",
            frameRateHz: 120.0
        )
        allPackets.append(contentsOf: out1.immediateOutputs)

        // 推进至 200ms（越过 120ms 手势期，且小于 320ms 总时长 -> 处于 Momentum 阶段；间隔 > 180ms 故第 2 格亦为 -36 px）
        var now = 0.0
        let dt = 1.0 / 120.0
        while now < 0.200 {
            now += dt
            allPackets.append(contentsOf: sm.stepFrame(at: now))
        }
        #expect(sm.phaseLifecycle == .momentumActive)
        #expect(sm.isAnimating == true)

        let out2 = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: now),
            config: config,
            frontmostBundleID: "com.google.Chrome",
            frameRateHz: 120.0
        )
        #expect(out2.immediateOutputs.count >= 2)
        if out2.immediateOutputs.count >= 2 {
            if case let .pixelScroll(py0, _, s0, m0, _, _) = out2.immediateOutputs[0] {
                #expect(py0 == 0 && s0 == 0 && m0 == CGMomentumScrollPhase.end.rawValue)
            } else {
                Issue.record("Expected Momentum.end closure packet")
            }
            if case let .pixelScroll(py1, _, s1, m1, _, _) = out2.immediateOutputs[1] {
                #expect(py1 < 0 && s1 == CGScrollPhase.began.rawValue && m1 == 0)
            } else {
                Issue.record("Expected new Gesture.began packet")
            }
        }
        allPackets.append(contentsOf: out2.immediateOutputs)

        var guardSteps = 0
        while sm.isAnimating && guardSteps < 200 {
            now += dt
            guardSteps += 1
            allPackets.append(contentsOf: sm.stepFrame(at: now))
        }

        let sumY = allPackets.reduce(Int32(0)) { acc, pkt in
            if case let .pixelScroll(py, _, _, _, _, _) = pkt { return acc + py }
            return acc
        }
        #expect(sumY == -72)
    }

    @Test("反向急停状态机：吞掉首格反向刻度并封口，第 2 格正常反向启动")
    func instantReverseStopSwallowsFirstTickAndSealsPhases() {
        let config = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium,
            instantReverseStop: true
        )

        var sm = ScrollEngineStateMachine()
        _ = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 5.0),
            config: config,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        _ = sm.stepFrame(at: 5.04)
        #expect(sm.isAnimating == true)
        #expect(sm.phaseLifecycle == .gestureActive)

        let reverseStop = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: -1, timestampSeconds: 5.05),
            config: config,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        #expect(reverseStop.wasInstantReverseStop == true)
        #expect(reverseStop.shouldSwallowOriginal == true)
        #expect(reverseStop.scheduledTargetPixelsY == 0)
        #expect(sm.isAnimating == false)
        #expect(reverseStop.immediateOutputs.count == 3)

        let secondReverse = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: -1, timestampSeconds: 5.10),
            config: config,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        #expect(secondReverse.wasInstantReverseStop == false)
        #expect(secondReverse.scheduledTargetPixelsY == 36)
        #expect(sm.isAnimating == true)
    }

    // MARK: - 6. 修饰键映射与 Xcode 侧键显式白名单修复验证

    @Test("修饰键映射与侧键显式白名单：Xcode 发 ⌃⌘←/⌃⌘→ 绝不误反缩进，未知 Apple 应用安全放行")
    func modifierKeyMappingsAndExplicitSideButtonWhitelist() {
        let config = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .linear,
            speedPreset: .medium,
            commandToZoom: true,
            sideButtonsBackForward: true
        )

        var sm = ScrollEngineStateMachine()

        // 1) Shift + 垂直滚轮 -> 映射为水平轴 X，剥离 Shift 标志
        let shiftOut = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, flagsRawValue: CGEventFlags.maskShift.rawValue, timestampSeconds: 1.0),
            config: config,
            frontmostBundleID: "com.microsoft.Excel"
        )
        #expect(shiftOut.scheduledTargetPixelsY == 0)
        #expect(shiftOut.scheduledTargetPixelsX == -36)

        // 2) Option + 滚轮 -> 精准微调 (3px)
        let optOut = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, flagsRawValue: CGEventFlags.maskAlternate.rawValue, timestampSeconds: 2.0),
            config: config,
            frontmostBundleID: "com.apple.Safari"
        )
        #expect(optOut.scheduledTargetPixelsY == -3)

        // 3) Control + 滚轮 -> 半屏快滚 (1080 * 0.45 = 486px)
        let ctrlOut = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, flagsRawValue: CGEventFlags.maskControl.rawValue, timestampSeconds: 3.0),
            config: config,
            frontmostBundleID: "com.apple.Safari",
            viewportHeight: 1080.0
        )
        #expect(ctrlOut.scheduledTargetPixelsY == -486)

        // 4) Command + 滚轮 -> ⌘= 放大
        let cmdZoomIn = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: -1, flagsRawValue: CGEventFlags.maskCommand.rawValue, timestampSeconds: 4.0),
            config: config,
            frontmostBundleID: "com.apple.Safari"
        )
        #expect(cmdZoomIn.immediateOutputs == [
            .keyShortcut(keyCode: VirtualKeyCode.ansiEqualPlus, flagsRawValue: CGEventFlags.maskCommand.rawValue)
        ])

        // 5) Xcode 侧键：必须发 ⌃⌘← (123) / ⌃⌘→ (124)，绝不可发 ⌘[ 反缩进！
        let xcodeFlags = CGEventFlags.maskControl.union(.maskCommand).rawValue
        #expect(SideButtonRouter.route(
            buttonNumber: 3,
            isMouseDown: true,
            config: config,
            frontmostBundleID: "com.apple.dt.Xcode"
        ) == .emitShortcut(keyCode: 123, flagsRawValue: xcodeFlags))

        #expect(SideButtonRouter.route(
            buttonNumber: 4,
            isMouseDown: true,
            config: config,
            frontmostBundleID: "com.apple.dt.Xcode"
        ) == .emitShortcut(keyCode: 124, flagsRawValue: xcodeFlags))

        // 6) 已验证白名单：Safari / Finder / systempreferences / AppStore / Preview -> ⌘[ / ⌘]
        for appID in ["com.apple.Safari", "com.apple.finder", "com.apple.systempreferences", "com.apple.AppStore", "com.apple.Preview"] {
            #expect(SideButtonRouter.route(
                buttonNumber: 3,
                isMouseDown: true,
                config: config,
                frontmostBundleID: appID
            ) == .emitShortcut(keyCode: VirtualKeyCode.ansiLeftBracket, flagsRawValue: CGEventFlags.maskCommand.rawValue))
        }

        // 7) Notes / Freeform -> ⌥⌘[ / ⌥⌘]
        let optCmdFlags = CGEventFlags.maskAlternate.union(.maskCommand).rawValue
        for appID in ["com.apple.Notes", "com.apple.freeform"] {
            #expect(SideButtonRouter.route(
                buttonNumber: 4,
                isMouseDown: true,
                config: config,
                frontmostBundleID: appID
            ) == .emitShortcut(keyCode: VirtualKeyCode.ansiRightBracket, flagsRawValue: optCmdFlags))
        }

        // 8) 未列入白名单的其他 com.apple.* 应用（TextEdit / Pages / Terminal）及 Chrome / VS Code 一律安全放行！
        for passthroughApp in [
            "com.apple.TextEdit",
            "com.apple.iWork.Pages",
            "com.apple.Terminal",
            "com.google.Chrome",
            "com.microsoft.VSCode"
        ] {
            #expect(SideButtonRouter.route(
                buttonNumber: 3,
                isMouseDown: true,
                config: config,
                frontmostBundleID: passthroughApp
            ) == .passThrough)
        }
    }

    // MARK: - 7. 逆序时间戳守恒、双设备抢占、异常中断闭合与防丢包回退

    @Test("逆序帧时间戳零超调、触控板抢占闭合、CGEvent 零私有字段 137 与构造失败零吞包验证")
    func timestampInvariantsPreemptionAndSafeFallback() {
        let regularCfg = WheelGlideConfig(invertMouseScroll: false, mode: .smoothRegular, speedPreset: .medium)
        var regularSM = ScrollEngineStateMachine()
        let startOut = regularSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.0),
            config: regularCfg,
            frontmostBundleID: nil,
            frameRateHz: 120.0
        )
        #expect(startOut.scheduledTargetPixelsY == 36)

        func sumPixels(_ list: [SyntheticEventOutput]) -> Int {
            list.reduce(0) { acc, item in
                if case let .pixelScroll(py, _, _, _, _, _) = item { return acc + Int(py) }
                return acc
            }
        }

        var cumulative = sumPixels(startOut.immediateOutputs)
        cumulative += sumPixels(regularSM.stepFrame(at: 0.08))
        let snapshotAt008 = cumulative
        // 逆序时间戳 0.03 不得倒退或产生重复超调像素
        cumulative += sumPixels(regularSM.stepFrame(at: 0.03))
        #expect(cumulative == snapshotAt008)
        for t in [0.10, 0.14, 0.25] {
            cumulative += sumPixels(regularSM.stepFrame(at: t))
            #expect(cumulative <= 36)
        }
        #expect(cumulative == 36)

        // 触控板连续手势中途抢占外接鼠标阻尼动画：立即补发封口包
        let highCfg = WheelGlideConfig(invertMouseScroll: true, mode: .smoothHigh, speedPreset: .medium)
        var preemptSM = ScrollEngineStateMachine()
        _ = preemptSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.0),
            config: highCfg,
            frontmostBundleID: "com.apple.Safari"
        )
        _ = preemptSM.stepFrame(at: 0.02)
        let preempted = preemptSM.handleScrollEvent(
            RawScrollEventInput(isContinuous: 1, scrollPhase: Int64(CGScrollPhase.began.rawValue), pointDeltaAxis1: -8, timestampSeconds: 0.03),
            config: highCfg,
            frontmostBundleID: "com.apple.Safari"
        )
        #expect(preempted.classification == .passThroughContinuous)
        #expect(preempted.shouldSwallowOriginal == false)
        #expect(preempted.immediateOutputs.count == 3)

        // 验证合成 CGEvent 不写入未公开私有字段 137，且携带新 64 位魔数
        let src = CGEventSource(stateID: .privateState)
        src?.userData = ScrollEngineStateMachine.syntheticUserDataMagic
        let events = ScrollEventTapRuntime.makeCGEvent(
            for: .pixelScroll(
                pixelY: -15,
                pixelX: 0,
                scrollPhaseRaw: CGScrollPhase.changed.rawValue,
                momentumPhaseRaw: CGMomentumScrollPhase.none.rawValue,
                isDirectionInverted: true,
                flagsRawValue: 0
            ),
            source: src
        )
        #expect(events.count == 1)
        if let cgEv = events.first, let nsEv = NSEvent(cgEvent: cgEv) {
            #expect(cgEv.getIntegerValueField(.eventSourceUserData) == ScrollEngineStateMachine.syntheticUserDataMagic)
            #expect(nsEv.isDirectionInvertedFromDevice == false)
            #expect(nsEv.hasPreciseScrollingDeltas == true)
            #expect(nsEv.scrollingDeltaY == -15.0)
            #expect(abs(nsEv.deltaY - (-1.5)) < 0.05)
            #expect(nsEv.phase == .changed)
        } else {
            Issue.record("Failed to bridge synthetic CGEvent to NSEvent")
        }

        // 验证合成输出构造失败时零副作用中止并返回 false（供回调回退原样放行原事件）
        var postedCount = 0
        let failedDispatch = ScrollEventTapRuntime.buildAndPostOutputs(
            [
                .pixelScroll(pixelY: -5, pixelX: 0, scrollPhaseRaw: 1, momentumPhaseRaw: 0, isDirectionInverted: true, flagsRawValue: 0),
                .pixelScroll(pixelY: 0, pixelX: 0, scrollPhaseRaw: 4, momentumPhaseRaw: 0, isDirectionInverted: true, flagsRawValue: 0)
            ],
            source: nil,
            makeEvents: { output, _ in
                if case let .pixelScroll(py, _, _, _, _, _) = output, py != 0 {
                    return ScrollEventTapRuntime.makeCGEvent(for: output, source: nil)
                }
                return [] // 模拟第 2 包 CGEvent 构造失败
            },
            postEvent: { _ in postedCount += 1 }
        )
        #expect(failedDispatch == false)
        #expect(postedCount == 0)

        // 验证 TCC 重置安全护栏拦截空串与非法前缀，严防清空整机辅助功能权限
        #expect(SystemEnvironmentSupport.isSafeBundleIdentifierForTCCReset("") == false)
        #expect(SystemEnvironmentSupport.isSafeBundleIdentifierForTCCReset("   ") == false)
        #expect(SystemEnvironmentSupport.isSafeBundleIdentifierForTCCReset("All") == false)
        #expect(SystemEnvironmentSupport.isSafeBundleIdentifierForTCCReset("-rf") == false)
        #expect(SystemEnvironmentSupport.isSafeBundleIdentifierForTCCReset(AppIdentity.defaultBundleID) == true)
    }

    // MARK: - 8. 第三方冲突软件检测、诊断默认路径脱敏与 Controller 契约

    @Test("第三方滚轮工具冲突检测、诊断报告默认 ~ 脱敏与 --full 展开契约")
    @MainActor
    func conflictDetectionDiagnosticRedactionAndControllerContract() throws {
        // 1) 验证全部 6 类目标冲突工具检测与中英双语提示
        let simulatedRunning: [(bundleIdentifier: String, localizedName: String?)] = [
            ("com.lujjjh.LinearMouse", "LinearMouse"),
            ("com.caldis.Mos", nil),
            ("com.pilotmoon.scroll-reverser", "Scroll Reverser"),
            ("com.nuebling.mac-mouse-fix", "Mac Mouse Fix"),
            ("com.nuebling.mac-mouse-fix.helper", nil),
            ("com.logi.optionsplus", "Logi Options+"),
            ("com.apple.Safari", "Safari")
        ]
        let zhConflicts = ConflictDetector.detect(runningApps: simulatedRunning, chinese: true)
        let enConflicts = ConflictDetector.detect(runningApps: simulatedRunning, chinese: false)
        #expect(zhConflicts.count == 6)
        #expect(enConflicts.count == 6)
        #expect(zhConflicts.map(\.bundleIdentifier) == [
            "com.lujjjh.LinearMouse",
            "com.caldis.Mos",
            "com.pilotmoon.scroll-reverser",
            "com.nuebling.mac-mouse-fix",
            "com.nuebling.mac-mouse-fix.helper",
            "com.logi.optionsplus"
        ])
        #expect(zhConflicts[1].localizedName == "Mos")
        #expect(enConflicts[5].warningHint.contains("Smooth Scrolling"))

        // 2) 验证路径与外设实例键默认脱敏（替换用户主目录为 ~，隐藏 USB locationID）
        let sampleHome = "/Users/example_dev"
        let rawReport = DiagnosticsReport(
            bundleIdentifier: AppIdentity.defaultBundleID,
            macOSVersion: "macOS 14.7",
            refreshRateHz: 120,
            accessibilityTrusted: true,
            systemNaturalScrolling: true,
            eventTapActive: true,
            residentInstancePID: 9527,
            appBundlePath: "\(sampleHome)/Applications/WheelGlide.app",
            currentExecutablePath: "\(sampleHome)/Applications/WheelGlide.app/Contents/MacOS/WheelGlide",
            installedInApplications: false,
            launchAtLoginStatus: LaunchAgentStatus(
                label: AppIdentity.defaultBundleID,
                plistPath: "\(sampleHome)/Library/LaunchAgents/\(AppIdentity.defaultBundleID).plist",
                targetExecutablePath: "\(sampleHome)/Applications/WheelGlide.app/Contents/MacOS/WheelGlide",
                plistExists: true,
                servicePID: 9527
            ),
            connectedExternalMice: [
                ConnectedMouseInfo(
                    id: "046d:b034:14200000",
                    productName: "MX Master 3S",
                    manufacturer: "Logitech",
                    transport: "USB",
                    vendorID: 0x046D,
                    productID: 0xB034,
                    buttonCount: 7,
                    reportIntervalMicroseconds: 1000
                )
            ],
            conflictingApps: [enConflicts[0]],
            configPath: "\(sampleHome)/Library/Application Support/WheelGlide/config.json",
            currentConfig: WheelGlideConfig(
                invertMouseScroll: true,
                excludedBundleIDs: ["com.secret.InternalApp"]
            )
        )

        let redactedReport = rawReport.redacted(homeDirectoryPath: sampleHome)
        #expect(!redactedReport.configPath.contains("example_dev"))
        #expect(redactedReport.configPath == "~/Library/Application Support/WheelGlide/config.json")
        #expect(redactedReport.appBundlePath == "~/Applications/WheelGlide.app")
        #expect(redactedReport.launchAtLoginStatus.plistPath == "~/Library/LaunchAgents/\(AppIdentity.defaultBundleID).plist")
        #expect(redactedReport.connectedExternalMice.first?.id == "046d:b034:<redacted>")

        let redactedSummary = rawReport.formattedSummary(redacted: true, chinese: false)
        #expect(!redactedSummary.contains("example_dev"))
        #expect(!redactedSummary.contains("14200000"))
        #expect(!redactedSummary.contains("com.secret.InternalApp"))
        #expect(redactedSummary.contains("Trusted"))
        #expect(redactedSummary.contains("Active"))
        #expect(redactedSummary.contains("LinearMouse"))

        let fullSummary = rawReport.formattedSummary(redacted: false, chinese: false)
        #expect(fullSummary.contains(sampleHome))
        #expect(fullSummary.contains("14200000"))
        #expect(fullSummary.contains("com.secret.InternalApp"))

        // 3) 验证 ScrollEngineController 配置消毒、排除切换与冲突刷新
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WheelGlideControllerTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let configURL = tempDir.appendingPathComponent("config.json")
        let plistURL = tempDir.appendingPathComponent("\(AppIdentity.defaultBundleID).plist")

        let mockManager = LaunchAgentManager(
            uid: 501,
            label: AppIdentity.defaultBundleID,
            plistURL: plistURL,
            applicationsAppURL: tempDir.appendingPathComponent("WheelGlide.app"),
            fallbackExecutablePath: "/usr/bin/true",
            currentPIDProvider: { 4242 },
            executor: MockLaunchCtlExecutor()
        )
        let controller = ScrollEngineController(
            configURL: configURL,
            launchAgentManager: mockManager,
            autoStart: false
        )
        defer { controller.shutdown() }

        controller.refreshConflictingApps()
        controller.toggleExcludeApp(bundleID: AppIdentity.defaultBundleID)
        #expect(controller.config.excludedBundleIDs.isEmpty)

        controller.toggleExcludeApp(bundleID: "com.valvesoftware.steam")
        #expect(controller.config.excludedBundleIDs == ["com.valvesoftware.steam"])
        let reloaded = ConfigPersistence.load(from: configURL)
        #expect(reloaded == controller.config)
    }

    // MARK: - 9. LaunchAgent 登录自启管理与单实例锁防误判加固

    @Test("LaunchAgent 登录自启管理：动态身份、拦截 AppTranslocation 路径且自身受托管关闭时不自杀")
    func launchAgentManagerLifecycleAndTranslocationProtection() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WheelGlideLaunchAgent_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let testLabel = "io.github.wheelglide.test"
        let fakeAppExec = tempDir.appendingPathComponent("WheelGlide.app/Contents/MacOS/WheelGlide")
        try FileManager.default.createDirectory(at: fakeAppExec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeAppExec)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAppExec.path)

        // 验证未安装到 /Applications 且当前位于 AppTranslocation 随机路径时，不会把临时路径写入 LaunchAgent
        let translocatedMgr = LaunchAgentManager(
            uid: 501,
            label: testLabel,
            plistURL: tempDir.appendingPathComponent("translocated.plist"),
            applicationsAppURL: tempDir.appendingPathComponent("MissingApp.app"),
            fallbackExecutablePath: "/private/var/folders/xx/AppTranslocation/UUID/d/WheelGlide.app/Contents/MacOS/WheelGlide",
            currentPIDProvider: { 8888 },
            executor: MockLaunchCtlExecutor(serviceLabel: testLabel)
        )
        #expect(!translocatedMgr.resolvedTargetExecutablePath().contains("AppTranslocation"))

        let plistURL = tempDir.appendingPathComponent("LaunchAgents/\(testLabel).plist")
        let mockExec = MockLaunchCtlExecutor(serviceLabel: testLabel)
        let selfPID: Int32 = 8888
        let manager = LaunchAgentManager(
            uid: 501,
            label: testLabel,
            plistURL: plistURL,
            applicationsAppURL: tempDir.appendingPathComponent("WheelGlide.app"),
            fallbackExecutablePath: fakeAppExec.path,
            currentPIDProvider: { selfPID },
            executor: mockExec
        )

        let enabledStatus = try manager.setEnabled(true)
        #expect(enabledStatus.isEnabled == true)
        #expect(enabledStatus.plistMatchesExpected == true)

        mockExec.configure(isLoaded: true, isDisabled: false, loadedPID: selfPID)
        mockExec.clearRecordedCommands()

        let disabledSelfStatus = try manager.setEnabled(false)
        #expect(disabledSelfStatus.isEnabled == false)
        let cmdsWhenSelf = mockExec.recordedCommands.compactMap(\.first)
        #expect(cmdsWhenSelf.contains("disable"))
        #expect(!cmdsWhenSelf.contains("bootout"))
    }

    @Test("单实例排他锁加固：拒绝 fd<0 伪主锁、支持临时回退锁互斥，且并发只读探针不干扰 GUI 启动")
    func singleInstanceLockHardeningAndNonDestructiveProbe() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WheelGlideSingleInstance_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // 1) 非法路径（/dev/null 子路径无法创建文件）：tryAcquirePrimaryInstance(allowTemporaryFallback: false) 必须报 lockUnavailable，绝不返回伪主锁！
        let impossibleLock = URL(fileURLWithPath: "/dev/null/impossible_\(UUID().uuidString)/instance.lock")
        let impossibleStatus = URL(fileURLWithPath: "/dev/null/impossible_\(UUID().uuidString)/status.json")
        let strictResult = SingleInstanceCoordinator.tryAcquirePrimaryInstance(
            lockURL: impossibleLock,
            statusURL: impossibleStatus,
            pid: 9001,
            allowTemporaryFallback: false
        )
        if case .lockUnavailable = strictResult {
            // 符合预期：绝不在 fd < 0 时伪造主实例锁
        } else {
            Issue.record("Expected .lockUnavailable when lock path cannot be opened")
        }

        // 启用临时回退锁时，主路径损坏仍能在临时回退锁上保证双实例严格互斥（第 2 个实例识别为 alreadyRunning）
        let fallbackFirst = SingleInstanceCoordinator.acquirePrimaryInstance(
            lockURL: impossibleLock,
            statusURL: impossibleStatus,
            pid: 9001
        )
        guard case .acquired(let fbHandle) = fallbackFirst else {
            Issue.record("Expected fallback lock acquisition to succeed")
            return
        }
        #expect(fbHandle.isValidLock == true)
        #expect(fbHandle.lockFileDescriptor >= 0)

        let fallbackSecond = SingleInstanceCoordinator.acquirePrimaryInstance(
            lockURL: impossibleLock,
            statusURL: impossibleStatus,
            pid: 9002
        )
        if case .alreadyRunning = fallbackSecond {
            // 第二个实例准确被回退排他锁拦截，绝不双开 EventTap
        } else {
            Issue.record("Expected second instance on unwritable primary path to be blocked by fallback lock")
        }
        fbHandle.release()

        // 2) 正常锁生命周期与并发 probeRunningInstance 非破坏性验证
        let lockURL = tempDir.appendingPathComponent("instance.lock")
        let statusURL = tempDir.appendingPathComponent("runtime-status.json")
        try Data().write(to: lockURL)

        // 先连续运行多次非破坏性探针，紧接着启动主实例：主实例必须 100% 获锁成功
        for _ in 0..<10 {
            #expect(SingleInstanceCoordinator.probeRunningInstance(lockURL: lockURL, statusURL: statusURL) == nil)
        }

        let primary = SingleInstanceCoordinator.acquirePrimaryInstance(
            lockURL: lockURL,
            statusURL: statusURL,
            pid: 7331
        )
        guard case .acquired(let handle) = primary else {
            Issue.record("Expected primary instance to acquire lock cleanly")
            return
        }
        #expect(handle.isValidLock == true)
        handle.writeStatus(RuntimeInstanceStatus(
            pid: 7331,
            executablePath: "/Applications/WheelGlide.app/Contents/MacOS/WheelGlide",
            bundlePath: "/Applications/WheelGlide.app",
            eventTapActive: true,
            accessibilityTrusted: true
        ))

        let probed = SingleInstanceCoordinator.probeRunningInstance(lockURL: lockURL, statusURL: statusURL)
        #expect(probed?.pid == 7331)
        #expect(probed?.eventTapActive == true)

        handle.release()
        #expect(SingleInstanceCoordinator.probeRunningInstance(lockURL: lockURL, statusURL: statusURL) == nil)
    }

    @Test("有状态侧键跨应用配对追踪、损坏 JSON 自动备份与中途切排除应用封口保护")
    func statefulSideButtonPairingCorruptConfigBackupAndMidAnimationSeal() throws {
        let config = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium,
            sideButtonsBackForward: true,
            excludedBundleIDs: ["com.excluded.Host"]
        )
        var tracker = SideButtonStateTracker()

        // 1) 在 Xcode 按下侧键（被吞并转 ⌃⌘←），松开前切到 Chrome -> 配对 Up 仍被吞，不泄漏孤立 Up
        let downInXcode = tracker.handleEvent(
            buttonNumber: 3,
            isMouseDown: true,
            config: config,
            frontmostBundleID: "com.apple.dt.Xcode"
        )
        #expect(downInXcode == .emitShortcut(
            keyCode: 123,
            flagsRawValue: CGEventFlags.maskControl.union(.maskCommand).rawValue
        ))
        let upInChrome = tracker.handleEvent(
            buttonNumber: 3,
            isMouseDown: false,
            config: config,
            frontmostBundleID: "com.google.Chrome"
        )
        #expect(upInChrome == .swallowOnly)

        // 2) 在 TextEdit（未在白名单，原样放行）按下侧键，松开前切到 Safari -> 配对 Up 原样放行
        #expect(tracker.handleEvent(
            buttonNumber: 4,
            isMouseDown: true,
            config: config,
            frontmostBundleID: "com.apple.TextEdit"
        ) == .passThrough)
        #expect(tracker.handleEvent(
            buttonNumber: 4,
            isMouseDown: false,
            config: config,
            frontmostBundleID: "com.apple.Safari"
        ) == .passThrough)

        // 3) 动画中途切入排除应用：立即补发 3 个封口包并原样放行排除应用的事件
        var sm = ScrollEngineStateMachine()
        _ = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 1.0),
            config: config,
            frontmostBundleID: "com.apple.Safari"
        )
        _ = sm.stepFrame(at: 1.03)
        let excludedOut = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 1.05),
            config: config,
            frontmostBundleID: "com.excluded.Host"
        )
        #expect(excludedOut.classification == .passThroughExcludedApp(bundleID: "com.excluded.Host"))
        #expect(excludedOut.shouldSwallowOriginal == false)
        #expect(excludedOut.immediateOutputs.count == 3)
        #expect(sm.isAnimating == false)

        // 4) 损坏配置文件自动备份且回退智能默认值
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WheelGlideCorrupt_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let badURL = tempDir.appendingPathComponent("config.json")
        try Data("{ invalid_json".utf8).write(to: badURL)

        let recovered = ConfigPersistence.load(from: badURL, backupCorrupted: true, naturalScrollingProvider: { false })
        #expect(recovered.invertMouseScroll == false)
        #expect(recovered.fastScrollFlywheel == false)
        let backups = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("config.corrupt.") }
        #expect(backups.count == 1)
    }
}
