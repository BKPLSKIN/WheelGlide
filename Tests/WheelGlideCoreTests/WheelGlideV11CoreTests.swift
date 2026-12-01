import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import WheelGlideCore

@Suite("WheelGlideCore v1.1 双轴解耦、五大反例修复、MagSpeed 自适应短阻尼、Per-Device 与脱敏录制回放测试")
struct WheelGlideV11CoreTests {

    // MARK: - 1. Astra 五大反例与双轴独立极性 / 跨轴重入测试

    @Test("反例 C（P0）：1 px 微步首帧发完后必须继续驱动至完整封口回 .idle，绝不悬空 .began")
    func onePixelMicroStepAlwaysClosesGestureToIdle() {
        let config = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium,
            stepSizeMultiplier: 0.1,
            optionToPrecise: true
        )

        var sm = ScrollEngineStateMachine()
        let out = sm.handleScrollEvent(
            RawScrollEventInput(
                pointDeltaAxis1: 1,
                flagsRawValue: CGEventFlags.maskAlternate.rawValue,
                timestampSeconds: 1.0
            ),
            config: config,
            frontmostBundleID: "com.apple.dt.Xcode",
            frameRateHz: 120.0
        )

        // 首格目标 max(1, round(3 * 0.1)) == 1 px，首帧发出 Began(-1)，但线上相位已打开，必须要求启动帧定时器继续闭合！
        #expect(out.scheduledTargetPixelsY == -1)
        #expect(out.needsFrameTimer == true)
        #expect(sm.isAnimating == true)
        #expect(sm.wirePhase == .gesture)

        var packets = out.immediateOutputs
        var t = 1.0
        var steps = 0
        while sm.isAnimating && steps < 32 {
            t += 1.0 / 120.0
            steps += 1
            packets.append(contentsOf: sm.stepFrame(at: t, frameRateHz: 120.0))
        }

        #expect(sm.isAnimating == false)
        #expect(sm.wirePhase == .idle)
        #expect(sm.phaseLifecycle == .idle)
        #expect(steps <= 2)

        var sumY: Int32 = 0
        var scrollPhases: [UInt32] = []
        for pkt in packets {
            if case let .pixelScroll(py, px, sp, mp, _, _) = pkt {
                #expect(px == 0)
                #expect(sp == 0 || mp == 0)
                sumY += py
                scrollPhases.append(sp)
            }
        }
        #expect(sumY == -1)
        #expect(scrollPhases == [
            CGScrollPhase.began.rawValue,
            CGScrollPhase.ended.rawValue,
            CGScrollPhase.mayBegin.rawValue,
            CGScrollPhase.cancelled.rawValue
        ])
    }

    @Test("反例 D（P0）：帧定时器创建失败时零悬空 .began 原子回滚，已有打开手势时自动补发封口包")
    func failedTimerCreationAtomicallyRollsBackAndSealsPriorOpenPhase() {
        let config = WheelGlideConfig(invertMouseScroll: true, mode: .smoothHigh, speedPreset: .medium)

        // 1) 冷态起拨遇到帧定时器创建失败 -> 绝不发出 .began，状态机保持 .idle，原包安全放行
        var coldSM = ScrollEngineStateMachine()
        var postedCold: [[SyntheticEventOutput]] = []
        let (_, coldTx) = ScrollEventTapRuntime.executeTransactionalScrollStep(
            stateMachine: &coldSM,
            input: RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.0),
            config: config,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0,
            viewportHeight: 1080.0,
            viewportWidth: 1920.0,
            ensureTimer: { _ in false },
            stopTimer: {},
            postOutputs: { batch in
                postedCold.append(batch)
                return true
            }
        )
        #expect(coldTx.rolledBack == true)
        #expect(coldTx.shouldSwallowOriginal == false)
        #expect(postedCold.isEmpty)
        #expect(coldSM.wirePhase == .idle)
        #expect(coldSM.isAnimating == false)

        // 2) 热态已有打开手势（.gestureActive），跨屏重设帧定时器失败 -> 不发新运动包，自动发出 3 个封口包闭合旧手势并放行原包
        var activeSM = ScrollEngineStateMachine()
        let firstOut = activeSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 1.0),
            config: config,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        #expect(!firstOut.immediateOutputs.isEmpty)
        #expect(activeSM.wirePhase == .gesture)

        var postedRecovery: [[SyntheticEventOutput]] = []
        let (_, hotTx) = ScrollEventTapRuntime.executeTransactionalScrollStep(
            stateMachine: &activeSM,
            input: RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 1.02),
            config: config,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 60.0,
            viewportHeight: 1080.0,
            viewportWidth: 1920.0,
            ensureTimer: { _ in false },
            stopTimer: {},
            postOutputs: { batch in
                postedRecovery.append(batch)
                return true
            }
        )
        #expect(hotTx.rolledBack == true)
        #expect(hotTx.shouldSwallowOriginal == false)
        #expect(hotTx.postedOutputs.count == 3)
        #expect(postedRecovery.count == 1)
        #expect(activeSM.wirePhase == .idle)
        #expect(activeSM.isAnimating == false)
    }

    @Test("反例 A & 跨轴惯性重入（catchOtherAxis）：未触碰轴不篡改首步取整，惯性期跨轴输入先 MomentumEnd 截断旧轴再发新轴 Began")
    func untouchedAxisKeepsRoundingFlagAndCrossAxisMomentumCatchesCleanly() {
        let config = WheelGlideConfig(
            invertMouseScroll: false,
            mode: .smoothHigh,
            speedPreset: .medium,
            invertHorizontalScroll: false
        )

        // 1) 验证反例 A（carry 模式下跨轴输入绝不把未拨轴 Y 的 isFirstStepInCycle 改回 true 导致 0.199px 被 ceil 成 1px）
        var smCarry = ScrollEngineStateMachine(crossAxisMomentumPolicy: .carry)
        _ = smCarry.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.0),
            config: config,
            frontmostBundleID: "com.google.Chrome",
            frameRateHz: 120.0
        )
        let dt = 1.0 / 120.0
        var t = 0.0
        while t + dt <= 0.150 + 1e-9 {
            t += dt
            _ = smCarry.stepFrame(at: t, frameRateHz: 120.0)
        }
        #expect(smCarry.wirePhase == .momentum)
        #expect(smCarry.subPixel.isFirstStepInCycle == false)

        // 151ms 仅拨水平轴 X：Y 自 150ms 仅微增 ~0.067px，累加不足 1px，Y 在该重入帧必须输出 0 px（不被误 ceil 为 1 px）！
        let crossCarryOut = smCarry.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis2: 1, timestampSeconds: 0.151),
            config: config,
            frontmostBundleID: "com.google.Chrome",
            frameRateHz: 120.0
        )
        #expect(smCarry.subPixel.isFirstStepInCycle == false)
        if crossCarryOut.immediateOutputs.count >= 2,
           case let .pixelScroll(pyBegan, pxBegan, spBegan, _, _, _) = crossCarryOut.immediateOutputs[1]
        {
            #expect(spBegan == CGScrollPhase.began.rawValue)
            #expect(pyBegan == 0)
            #expect(pxBegan > 0)
        } else {
            Issue.record("Expected MomentumEnd followed by Began packet")
        }

        // 2) 验证默认 catchOtherAxis：Y 处于 momentum 时拨 X -> 先发 MomentumEnd(0,0)，截断丢弃 Y 残量记入 dropped，紧跟纯 X Began
        var smCatch = ScrollEngineStateMachine()
        var emittedY = 0
        var emittedX = 0

        let yStart = smCatch.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.0),
            config: config,
            frontmostBundleID: "com.google.Chrome",
            frameRateHz: 120.0
        )
        for pkt in yStart.immediateOutputs {
            if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                emittedY += Int(py); emittedX += Int(px)
            }
        }
        var now = 0.0
        while now < 0.160 {
            now += dt
            for pkt in smCatch.stepFrame(at: now, frameRateHz: 120.0) {
                if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                    emittedY += Int(py); emittedX += Int(px)
                }
            }
        }
        #expect(smCatch.wirePhase == .momentum)

        let xCatch = smCatch.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis2: 1, timestampSeconds: 0.165),
            config: config,
            frontmostBundleID: "com.google.Chrome",
            frameRateHz: 120.0
        )
        #expect(xCatch.immediateOutputs.count == 2)
        if xCatch.immediateOutputs.count == 2 {
            #expect(xCatch.immediateOutputs[0] == .pixelScroll(
                pixelY: 0,
                pixelX: 0,
                scrollPhaseRaw: 0,
                momentumPhaseRaw: CGMomentumScrollPhase.end.rawValue,
                isDirectionInverted: false,
                flagsRawValue: 0
            ))
            if case let .pixelScroll(py1, px1, sp1, mp1, _, _) = xCatch.immediateOutputs[1] {
                #expect(py1 == 0)
                #expect(px1 > 0)
                #expect(sp1 == CGScrollPhase.began.rawValue)
                #expect(mp1 == 0)
            }
        }
        for pkt in xCatch.immediateOutputs {
            if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                emittedY += Int(py); emittedX += Int(px)
            }
        }

        now = 0.165
        var guardSteps = 0
        while smCatch.isAnimating && guardSteps < 120 {
            now += dt
            guardSteps += 1
            for pkt in smCatch.stepFrame(at: now, frameRateHz: 120.0) {
                if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                    emittedY += Int(py); emittedX += Int(px)
                }
            }
        }
        #expect(smCatch.totalDroppedSignedPixelsY > 0)
        #expect(emittedY + smCatch.totalDroppedSignedPixelsY == 36)
        #expect(emittedX == 36)
        #expect(smCatch.wirePhase == .idle)
    }

    @Test("反例 B：双轴同时活跃收到 [Y-, X+] 时仅清空反向 Y 轴并继续处理 X+，不发全局封口包")
    func singleAxisReverseBrakePreservesOtherActiveAxisAndSamePacketInput() {
        let config = WheelGlideConfig(
            invertMouseScroll: false,
            mode: .smoothHigh,
            speedPreset: .medium,
            instantReverseStop: true,
            invertHorizontalScroll: false
        )

        var sm = ScrollEngineStateMachine()
        var emittedY = 0
        var emittedX = 0

        // t=0: 同时启动 [Y+, X+]（各 +36 px）
        let out1 = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, pointDeltaAxis2: 1, timestampSeconds: 0.0),
            config: config,
            frontmostBundleID: "com.apple.dt.Xcode",
            frameRateHz: 120.0
        )
        #expect(out1.scheduledTargetPixelsY == 36)
        #expect(out1.scheduledTargetPixelsX == 36)
        for pkt in out1.immediateOutputs {
            if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                emittedY += Int(py); emittedX += Int(px)
            }
        }

        // t=0.025s: 推进几帧后收到混合包 [Y-, X+]
        var t = 0.0
        for _ in 0..<3 {
            t += 1.0 / 120.0
            for pkt in sm.stepFrame(at: t, frameRateHz: 120.0) {
                if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                    emittedY += Int(py); emittedX += Int(px)
                }
            }
        }

        let mixedOut = sm.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: -1, pointDeltaAxis2: 1, timestampSeconds: 0.030),
            config: config,
            frontmostBundleID: "com.apple.dt.Xcode",
            frameRateHz: 120.0
        )

        // Y 被急停吞掉（scheduledTargetPixelsY == 0），X+ 正常入账（scheduledTargetPixelsX > 0），且绝不发出 Ended 封口包！
        #expect(mixedOut.wasInstantReverseStop == true)
        #expect(mixedOut.scheduledTargetPixelsY == 0)
        #expect(mixedOut.scheduledTargetPixelsX > 0)
        #expect(sm.wirePhase == .gesture)

        for pkt in mixedOut.immediateOutputs {
            if case let .pixelScroll(py, px, sp, _, _, _) = pkt {
                #expect(sp != CGScrollPhase.ended.rawValue)
                #expect(py == 0)
                emittedY += Int(py); emittedX += Int(px)
            }
        }

        let totalExpectedX = Int(out1.scheduledTargetPixelsX + mixedOut.scheduledTargetPixelsX)
        t = 0.030
        var yAfterBrake = 0
        var steps = 0
        while sm.isAnimating && steps < 120 {
            t += 1.0 / 120.0
            steps += 1
            for pkt in sm.stepFrame(at: t, frameRateHz: 120.0) {
                if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                    yAfterBrake += Int(py)
                    emittedY += Int(py)
                    emittedX += Int(px)
                }
            }
        }

        #expect(yAfterBrake == 0)
        #expect(emittedY + sm.totalDroppedSignedPixelsY == 36)
        #expect(emittedX == totalExpectedX)
        #expect(sm.wirePhase == .idle)
    }

    @Test("反例 E & 物理源极性：半帧门节流将高频交替输入合成为单包二维 Changed，且 Shift+Y 跟随垂直极性")
    func halfFrameGateCoalescesDenseAlternatingTicksAndShiftFollowsVerticalPolarity() {
        // 1) 验证物理源极性：invertMouseScroll = true, invertHorizontalScroll = false
        let polarityCfg = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium,
            shiftToHorizontal: true,
            invertHorizontalScroll: false
        )
        var polSM = ScrollEngineStateMachine()

        // Shift + 纯垂直滚轮 +1 -> 拨的是主垂直轮，极性服从 invertMouseScroll=true 得到 X 负向，且剥离 Shift
        let shiftOut = polSM.handleScrollEvent(
            RawScrollEventInput(
                pointDeltaAxis1: 1,
                flagsRawValue: CGEventFlags.maskShift.rawValue,
                timestampSeconds: 0.0
            ),
            config: polarityCfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        #expect(shiftOut.scheduledTargetPixelsY == 0)
        #expect(shiftOut.scheduledTargetPixelsX == -36)
        if case let .pixelScroll(_, _, _, _, _, flags) = shiftOut.immediateOutputs.first {
            #expect(flags == 0)
        }

        // 松开 Shift 后拨真实拇指轮 -1：因 invertHorizontalScroll=false，有效方向同为 X 负向 -> 无缝续接同一手势不封口！
        let thumbContinue = polSM.handleScrollEvent(
            RawScrollEventInput(
                pointDeltaAxis2: -1,
                flagsRawValue: 0,
                timestampSeconds: 0.020
            ),
            config: polarityCfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        #expect(thumbContinue.wasInstantReverseStop == false)
        #expect(thumbContinue.scheduledTargetPixelsX < 0)
        #expect(polSM.wirePhase == .gesture)

        // 2) 验证半帧门防超频（120Hz 下 minImmediateInterval = 0.5 / 120 ≈ 4.167ms）：
        // Y@0ms 直发 Began -> X@1.5ms 节流不直发 -> Y@3.0ms 节流不直发 -> 定时器 @8.33ms 合并为单包二维 (dy, dx, Changed)！
        let gateCfg = WheelGlideConfig(invertMouseScroll: false, mode: .smoothHigh, speedPreset: .medium)
        var gateSM = ScrollEngineStateMachine()

        let g0 = gateSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.000),
            config: gateCfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        let g1 = gateSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis2: 1, timestampSeconds: 0.0015),
            config: gateCfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        let g2 = gateSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.0030),
            config: gateCfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )

        #expect(g0.immediateOutputs.count == 1)
        #expect(g1.immediateOutputs.isEmpty)
        #expect(g2.immediateOutputs.isEmpty)

        let coalescedTimerFrame = gateSM.stepFrame(at: 1.0 / 120.0, frameRateHz: 120.0)
        #expect(coalescedTimerFrame.count == 1)
        if case let .pixelScroll(py, px, sp, mp, _, _) = coalescedTimerFrame.first {
            #expect(py > 0)
            #expect(px > 0)
            #expect(sp == CGScrollPhase.changed.rawValue)
            #expect(mp == 0)
        } else {
            Issue.record("Expected single coalesced 2D Changed frame")
        }

        // 跑完剩余帧核验双轴总像素精确守恒
        var totalY: Int32 = 0
        var totalX: Int32 = 0
        for pkt in (g0.immediateOutputs + coalescedTimerFrame) {
            if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                totalY += py; totalX += px
            }
        }
        var t = 1.0 / 120.0
        var steps = 0
        while gateSM.isAnimating && steps < 120 {
            t += 1.0 / 120.0
            steps += 1
            for pkt in gateSM.stepFrame(at: t, frameRateHz: 120.0) {
                if case let .pixelScroll(py, px, _, _, _, _) = pkt {
                    totalY += py; totalX += px
                }
            }
        }
        #expect(totalY == g0.scheduledTargetPixelsY + g2.scheduledTargetPixelsY)
        #expect(totalX == g1.scheduledTargetPixelsX)
        #expect(gateSM.wirePhase == .idle)
    }

    // MARK: - 2. MagSpeed 自由飞轮自适应短阻尼与手指按停急刹测试

    @Test("MagSpeed 自由飞轮：普通 3~6 格快刷与 BLE 合包假突发零误触发，持续飞轮进入短尾且手指按停 < 45ms 收敛闭合")
    func magSpeedFreeSpinAdaptiveShortDampingAndFingerCatchStop() {
        let config = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium,
            fastScrollFlywheel: true,
            freeSpinAdaptiveDamping: true
        )

        // 1) 普通棘轮鼠标 6 格高速快刷（间隔 10ms = 100 ticks/s，但格数 6 < 8）：绝不触发 freeSpin！
        var ratchetSM = ScrollEngineStateMachine()
        for idx in 0..<6 {
            _ = ratchetSM.handleScrollEvent(
                RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: Double(idx) * 0.010),
                config: config,
                frontmostBundleID: "com.apple.Safari",
                frameRateHz: 120.0
            )
        }
        #expect(ratchetSM.verticalFreeSpinState == .ratchet)

        // 2) BLE 单次无线窗口 3 包 < 1ms 突发合包：分簇合并为 1 簇，绝不虚高频率或误触发 freeSpin
        var bleBurstDetector = FreeSpinDetector()
        bleBurstDetector.recordTick(sign: -1, at: 0.0000)
        bleBurstDetector.recordTick(sign: -1, at: 0.0003)
        bleBurstDetector.recordTick(sign: -1, at: 0.0007)
        #expect(bleBurstDetector.effectiveFrequency == 0.0)
        #expect(bleBurstDetector.state == .ratchet)

        // 3) MX Master BLE 15ms 合包持续自由飞轮（每 15ms 连接窗口到达 2 包 ≈ 133 ticks/s，共 10 窗 20 格）+ 手指按停急刹
        var freeSpinSM = ScrollEngineStateMachine()
        let dtFrame = 1.0 / 120.0
        var simTime = 0.0
        var lastInputTime = 0.0

        for window in 0..<10 {
            let winStart = Double(window) * 0.015
            while simTime + dtFrame <= winStart {
                simTime += dtFrame
                _ = freeSpinSM.stepFrame(at: simTime, frameRateHz: 120.0)
            }
            for sub in 0..<2 {
                let tickTime = winStart + Double(sub) * 0.0004
                lastInputTime = tickTime
                _ = freeSpinSM.handleScrollEvent(
                    RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: tickTime),
                    config: config,
                    frontmostBundleID: "com.apple.Safari",
                    frameRateHz: 120.0
                )
            }
        }

        #expect(freeSpinSM.verticalFreeSpinState == .freeSpin)

        // 校验几何插值稳态压缩终点精确命中 (10ms, 32ms)
        let compressed = FreeSpinPhysics.interpolatedCurveParameters(for: .smoothHigh, weight: 1.0)
        #expect(abs(compressed.tau - 0.010) < 1e-9)
        #expect(abs(compressed.duration - 0.032) < 1e-9)

        // 用户手指在末次刻度后按住飞轮（不再有新刻度进入）：验证从末次刻度起 < 45ms 内彻底停稳闭合回 .idle！
        simTime = lastInputTime
        var guardFrames = 0
        while freeSpinSM.isAnimating && guardFrames < 60 {
            simTime += dtFrame
            guardFrames += 1
            _ = freeSpinSM.stepFrame(at: simTime, frameRateHz: 120.0)
        }

        let settleDurationSeconds = simTime - lastInputTime
        #expect(freeSpinSM.isAnimating == false)
        #expect(freeSpinSM.wirePhase == .idle)
        #expect(settleDurationSeconds < 0.045)
    }

    // MARK: - 3. Per-Device 归属、MousePresetCatalog 与 v1->v2 容错配置迁移测试

    @Test("Per-Device 归属、6 套主流鼠标预设、Bolt/Unifying 接收器识别与 v1->v2 损坏容错迁移")
    @MainActor
    func perDeviceResolutionPresetsAndV1ToV2ConfigMigration() throws {
        // 1) 校验至少 6 套必备预设 ID 与轨迹球关闭飞轮自适应保护
        let requiredIDs: Set<String> = [
            "logitech.mx-master",
            "logitech.mx-anywhere",
            "logitech.g-series",
            "razer.generic",
            "keychron.generic",
            "trackball.generic"
        ]
        let actualIDs = Set(MousePresetCatalog.allPresets.map(\.id))
        #expect(requiredIDs.isSubset(of: actualIDs))

        let trackballPreset = try #require(MousePresetCatalog.preset(withID: "trackball.generic"))
        #expect(trackballPreset.freeSpinAdaptiveDamping == false)

        // 2) 设备键格式化、接收器识别与推荐预设匹配
        let mxMasterBLE = ConnectedMouseInfo(
            id: "046d:b034:MX Master 3S",
            productName: "MX Master 3S",
            manufacturer: "Logitech",
            transport: "Bluetooth Low Energy",
            vendorID: 0x046D,
            productID: 0xB034,
            buttonCount: 7
        )
        let boltReceiver = ConnectedMouseInfo(
            id: "046d:c548:14100000",
            productName: "USB Receiver",
            manufacturer: "Logitech",
            transport: "USB",
            vendorID: 0x046D,
            productID: 0xC548,
            buttonCount: 8
        )
        let unifyingReceiver = ConnectedMouseInfo(
            id: "046d:c52b:14200000",
            productName: "USB Receiver",
            manufacturer: "Logitech",
            transport: "USB",
            vendorID: 0x046D,
            productID: 0xC52B,
            buttonCount: 8
        )
        let razerMouse = ConnectedMouseInfo(
            id: "1532:00b6:14300000",
            productName: "Razer Viper V3 Pro",
            manufacturer: "Razer",
            transport: "USB",
            vendorID: 0x1532,
            productID: 0x00B6,
            buttonCount: 5
        )

        #expect(mxMasterBLE.deviceKey == "046d:b034")
        #expect(mxMasterBLE.isWirelessReceiver == false)
        #expect(MousePresetCatalog.recommendedPreset(for: mxMasterBLE)?.id == "logitech.mx-master")

        #expect(boltReceiver.deviceKey == "046d:c548")
        #expect(boltReceiver.isWirelessReceiver == true)
        #expect(unifyingReceiver.isWirelessReceiver == true)
        #expect(MousePresetCatalog.recommendedPreset(for: boltReceiver) == nil)
        #expect(MousePresetCatalog.recommendedPreset(for: razerMouse)?.id == "razer.generic")

        // 滤除纯键盘复合空壳
        #expect(HIDDeviceDetector.shouldIncludeDevice(
            productName: "Keychron Q1 Pro Keyboard",
            transport: "Bluetooth",
            vendorID: 0x3434,
            productID: 0x0211,
            isBuiltIn: false,
            supportsGestureScrolling: false
        ) == false)

        // 3) v1.0 JSON 无损升级迁移 + deviceProfiles 逐条容错解码（单条损坏不重置全局与其他设备）
        let v1AndPartialCorruptJSON = """
        {
          "isEnabled": true,
          "invertMouseScroll": true,
          "mode": "smoothRegular",
          "speedPreset": "high",
          "stepSizeMultiplier": 1.25,
          "excludedBundleIDs": ["com.valvesoftware.steam"],
          "deviceProfiles": {
            "046D:B034": {
              "presetID": "logitech.mx-master",
              "stepSizeMultiplier": 0.9
            },
            "1532:00b6": "CORRUPTED_STRING_ENTRY",
            "invalid-key": {
              "mode": "linear"
            }
          }
        }
        """
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WheelGlideV11Migration_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let configURL = tempDir.appendingPathComponent("config.json")
        try Data(v1AndPartialCorruptJSON.utf8).write(to: configURL)

        let migrated = ConfigPersistence.load(from: configURL, backupCorrupted: true, naturalScrollingProvider: { false })
        #expect(migrated.configSchemaVersion == 2)
        #expect(migrated.invertMouseScroll == true)
        // Opus [P1-1]: v1.0 存量配置升级（无 configSchemaVersion 且含旧 invertMouseScroll=true）沿用旧值保持横轮零手感突变
        #expect(migrated.invertHorizontalScroll == true)
        #expect(migrated.freeSpinAdaptiveDamping == true)
        #expect(migrated.mode == .smoothRegular)
        #expect(migrated.speedPreset == .high)
        #expect(migrated.stepSizeMultiplier == 1.25)
        #expect(migrated.excludedBundleIDs == ["com.valvesoftware.steam"])
        #expect(migrated.deviceProfiles.count == 1)
        #expect(migrated.deviceProfiles["046d:b034"]?.presetID == "logitech.mx-master")

        // 全新安装（无配置文件或 v2 JSON 缺省）默认 invertHorizontalScroll == false
        let freshInstall = ConfigPersistence.load(
            from: tempDir.appendingPathComponent("non_existent_fresh.json"),
            naturalScrollingProvider: { true }
        )
        #expect(freshInstall.invertMouseScroll == true)
        #expect(freshInstall.invertHorizontalScroll == false)

        // 畸形双冒号键拒绝规范化，严防连坐删除合法配置；无滚轮空壳 QMK MacroPad 拦截
        #expect(DeviceKey.normalize("046d::b034") == nil)
        #expect(HIDDeviceDetector.shouldIncludeDevice(
            productName: "QMK MacroPad",
            transport: "USB",
            vendorID: 0xFEED,
            productID: 0x6060,
            isBuiltIn: false,
            supportsGestureScrolling: false,
            hasScrollWheelCapability: false
        ) == false)

        // 未来高版本配置（configSchemaVersion > 2）只读保护：save 返回 false 拒绝降级覆盖
        let futureURL = tempDir.appendingPathComponent("future_v99.json")
        try Data("{\"configSchemaVersion\": 99, \"futureField\": \"keep_me\"}".utf8).write(to: futureURL)
        #expect(ConfigPersistence.save(WheelGlideConfig(), to: futureURL) == false)
        let preservedFutureText = try String(contentsOf: futureURL, encoding: .utf8)
        #expect(preservedFutureText.contains("keep_me"))

        let effMX = migrated.effectiveConfig(forDeviceKey: "046d:b034")
        #expect(effMX.mode == .smoothHigh)
        #expect(effMX.speedPreset == .medium)
        #expect(effMX.stepSizeMultiplier == 0.9)
        #expect(effMX.invertMouseScroll == true) // 继承全局垂直方向

        // 预设基线具化保护（Astra [P1-7]）：清理 presetID 前具化推荐基线，单项修改不丢模式与速度档
        var partialOverride = DeviceProfileOverride(presetID: "logitech.mx-master", stepSizeMultiplier: 0.9)
        partialOverride.invertHorizontalScroll = true
        let materialized = partialOverride.materializingPresetBaseline(clearingPresetID: true)
        #expect(materialized.presetID == nil)
        #expect(materialized.mode == .smoothHigh)
        #expect(materialized.speedPreset == .medium)
        #expect(materialized.stepSizeMultiplier == 0.9)
        #expect(materialized.invertHorizontalScroll == true)

        // 4) ScrollEngineController 单鼠绑定、双鼠歧义回退、在线/离线 pinnedDeviceKey 切换与 runtime 实收配置校验（Astra [P1-5] & [P1-6]）
        let controller = ScrollEngineController(configURL: configURL, autoStart: false)
        defer { controller.shutdown() }

        let keychronMouse = ConnectedMouseInfo(
            id: "3434:d028:14400000",
            productName: "Keychron M6",
            manufacturer: "Keychron",
            transport: "USB",
            vendorID: 0x3434,
            productID: 0xD028,
            buttonCount: 5
        )

        controller.simulateConnectedMiceForTesting([mxMasterBLE])
        #expect(controller.activeDeviceKey == "046d:b034")
        #expect(controller.isMultiMouseAmbiguous == false)
        #expect(controller.inspectRuntimeStateForTesting()?.config.mode == .smoothHigh)

        // 同时连接 MX Master（已定制独立 profile）与 Razer（走全局）：有效配置不同且未 pin -> ambiguous = true, 回退全局
        controller.simulateConnectedMiceForTesting([mxMasterBLE, razerMouse])
        #expect(controller.isMultiMouseAmbiguous == true)
        #expect(controller.activeDeviceKey == nil)
        #expect(controller.inspectRuntimeStateForTesting()?.config.mode == .smoothRegular)

        // 锁定 MX Master（在线 A+B）-> 绑定 046d:b034；依次切换 B -> B+C -> 空 -> 重新插回 A+B，验证离线 A 绝不幽灵接管！
        controller.config.pinnedDeviceKey = "046D:B034"
        #expect(controller.activeDeviceKey == "046d:b034")
        #expect(controller.isMultiMouseAmbiguous == false)

        controller.simulateConnectedMiceForTesting([razerMouse]) // 仅 B 在线
        #expect(controller.activeDeviceKey == "1532:00b6")
        #expect(controller.inspectRuntimeStateForTesting()?.config.mode == .smoothRegular)

        controller.simulateConnectedMiceForTesting([razerMouse, keychronMouse]) // B+C 在线（均无覆盖，等值多鼠），A 离线
        #expect(controller.activeDeviceKey == nil) // 等值多鼠不虚构首键归属，也不被离线 A 接管！
        #expect(controller.isMultiMouseAmbiguous == false)
        #expect(controller.inspectRuntimeStateForTesting()?.config.mode == .smoothRegular)

        controller.simulateConnectedMiceForTesting([]) // 0 鼠在线
        #expect(controller.activeDeviceKey == nil)

        controller.simulateConnectedMiceForTesting([mxMasterBLE, razerMouse]) // A 重新上线 -> 自动恢复锁定 A
        #expect(controller.activeDeviceKey == "046d:b034")
        #expect(controller.inspectRuntimeStateForTesting()?.config.mode == .smoothHigh)

        // 非法非空 deviceKey 调 applyPreset 直接忽略，不污染全局配置
        if let razerPreset = MousePresetCatalog.recommendedPreset(for: razerMouse) {
            controller.applyPreset(razerPreset, forDeviceKey: "bad::key")
            #expect(controller.config.mode == .smoothRegular)
            controller.applyPreset(razerPreset, forDeviceKey: razerMouse.deviceKey)
        }
        #expect(controller.config.deviceProfiles["1532:00b6"]?.presetID == "razer.generic")

        controller.updateDeviceOverride(nil, forDeviceKey: "1532:00b6")
        #expect(controller.config.deviceProfiles["1532:00b6"] == nil)
    }

    // MARK: - 4. 预分配 512 槽零隐私轨迹录制器与 ScrollTraceReplayer 强不变量回放测试

    @Test("512 槽预分配脱敏录制器与 ScrollTraceReplayer：零隐私泄漏、相位严格互斥、1px 闭合与按轴像素守恒")
    @MainActor
    func preallocatedZeroPrivacyTraceRecordingAndDeterministicReplay() async throws {
        let cfg = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium,
            excludedBundleIDs: ["com.secret.PrivateClientApp"],
            invertHorizontalScroll: false,
            freeSpinAdaptiveDamping: true
        )
        let mxHint = TraceDeviceHint(vidPid: "046d:b034", transport: .bluetoothLE, reportRateHz: 133)
        let display = TraceDisplayContext(viewportWidth: 1512, viewportHeight: 982, refreshRateHz: 120)

        let buffer = PreallocatedTraceBuffer()
        _ = buffer.begin(
            atMonotonicNs: 1_000_000_000,
            epochOffsetNs: 500_000_000,
            durationLimitNs: 3_000_000_000,
            startedFromIdle: true,
            initialConfig: TraceSanitizedConfig(from: cfg),
            initialDisplay: display,
            deviceHint: mxHint
        )

        var sm = ScrollEngineStateMachine()
        let baseEpochSec = 0.5 // 500_000_000 ns

        func recordInput(_ raw: RawScrollEventInput, elapsedNs: UInt64, excluded: Bool = false) {
            var adjusted = raw
            adjusted.timestampSeconds = baseEpochSec + Double(elapsedNs) * 1e-9
            let dropBeforeY = sm.totalDroppedSignedPixelsY
            let dropBeforeX = sm.totalDroppedSignedPixelsX
            let out = sm.handleScrollEvent(
                adjusted,
                config: cfg,
                frontmostBundleID: excluded ? "com.secret.PrivateClientApp" : "com.apple.Safari",
                frameRateHz: display.refreshRateHz,
                viewportHeight: display.viewportHeight,
                viewportWidth: display.viewportWidth
            )
            var slot = RawTraceSlotPOD()
            slot.elapsedNs = elapsedNs
            slot.kindRaw = (out.classification == .passThroughContinuous) ? 1 : 0
            slot.isExcludedApp = excluded ? 1 : 0
            slot.swallowedOriginal = out.shouldSwallowOriginal ? 1 : 0
            slot.isContinuous = (raw.isContinuous != 0) ? 1 : 0
            slot.modifiersMask = TraceModifierBits.pack(raw.flagsRawValue)
            slot.inputScrollPhase = raw.scrollPhase
            slot.inputMomentumPhase = raw.momentumPhase
            slot.pointDeltaY = raw.pointDeltaAxis1
            slot.pointDeltaX = raw.pointDeltaAxis2
            slot.lineDeltaY = raw.lineDeltaAxis1
            slot.lineDeltaX = raw.lineDeltaAxis2
            slot.fixedDeltaY = raw.fixedPtDeltaAxis1
            slot.fixedDeltaX = raw.fixedPtDeltaAxis2
            slot.scheduledPixelsY = out.scheduledTargetPixelsY
            slot.scheduledPixelsX = out.scheduledTargetPixelsX
            slot.droppedPixelsY = Int32(clamping: sm.totalDroppedSignedPixelsY - dropBeforeY)
            slot.droppedPixelsX = Int32(clamping: sm.totalDroppedSignedPixelsX - dropBeforeX)
            slot.setOutputs(out.immediateOutputs)
            _ = buffer.appendSlot(slot)
        }

        func recordTimerTick(elapsedNs: UInt64) {
            let tSec = baseEpochSec + Double(elapsedNs) * 1e-9
            let dropBeforeY = sm.totalDroppedSignedPixelsY
            let dropBeforeX = sm.totalDroppedSignedPixelsX
            let frames = sm.stepFrame(at: tSec, frameRateHz: display.refreshRateHz)
            var slot = RawTraceSlotPOD()
            slot.elapsedNs = elapsedNs
            slot.kindRaw = 2
            slot.refreshRateHz = display.refreshRateHz
            slot.droppedPixelsY = Int32(clamping: sm.totalDroppedSignedPixelsY - dropBeforeY)
            slot.droppedPixelsX = Int32(clamping: sm.totalDroppedSignedPixelsX - dropBeforeX)
            slot.setOutputs(frames)
            _ = buffer.appendSlot(slot)
        }

        // 组合复杂轨迹：Y 滚动进入惯性 -> X 拇指轮跨轴重入截断 Y -> 双轴叠加 -> 单轴反向急停 -> 录制在尾流中途截断测试自动排空！
        let frameStepNs: UInt64 = 8_333_333
        var curNs: UInt64 = 0
        recordInput(RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0), elapsedNs: curNs)

        for _ in 0..<20 {
            curNs += frameStepNs
            recordTimerTick(elapsedNs: curNs)
        }
        // 此时 > 160ms，Y 处于 momentum，注入 X 跨轴重入 + 紧跟 Y 同向叠加
        curNs += 2_000_000
        recordInput(RawScrollEventInput(pointDeltaAxis2: 1, timestampSeconds: 0), elapsedNs: curNs)
        curNs += 6_000_000
        recordInput(RawScrollEventInput(pointDeltaAxis1: 1, pointDeltaAxis2: 1, timestampSeconds: 0), elapsedNs: curNs)
        curNs += frameStepNs
        recordTimerTick(elapsedNs: curNs)
        // 混合包 [Y-, X+] 触发单轴反向急停 Y、保留 X+
        curNs += 5_000_000
        recordInput(RawScrollEventInput(pointDeltaAxis1: -1, pointDeltaAxis2: 1, timestampSeconds: 0), elapsedNs: curNs)
        // 故意在动画尚未结束时提前停止录制，验证 Replayer 前缀逐帧一致 + 尾流排空至 .idle + 像素账严格守恒！
        let snapshot = try #require(buffer.finishAndSnapshot(atMonotonicNs: 1_000_000_000 + curNs, reason: .manual))
        let recording = snapshot.buildRecording()
        let jsonString = try recording.encodePrettyJSON()

        // 隐私红线强校验：严禁出现任何排除应用 Bundle ID、路径、产品名
        #expect(!jsonString.contains("PrivateClientApp"))
        #expect(!jsonString.contains("MX Master"))
        #expect(ScrollTraceReplayer.scanPrivacyViolations(inJSON: jsonString).isEmpty)

        let report = try ScrollTraceReplayer.replayJSON(jsonString, drainRemainingFrames: true)
        #expect(report.isValid == true)
        #expect(report.violations.isEmpty)
        #expect(report.frameMismatches.isEmpty)
        #expect(report.privacyViolations.isEmpty)
        #expect(report.finalWirePhase == .idle)
        #expect(report.finalIsAnimating == false)
        #expect(report.drainedExtraFramesCount > 0)
        #expect(report.scheduledPixelsY == report.emittedPixelsY + report.droppedPixelsY)
        #expect(report.scheduledPixelsX == report.emittedPixelsX + report.droppedPixelsX)

        // 验证 ScrollEngineController 端到端异步录制与提前结束导出
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WheelGlideControllerTrace_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let controller = ScrollEngineController(
            configURL: tempDir.appendingPathComponent("config.json"),
            autoStart: false
        )
        defer { controller.shutdown() }

        controller.simulateConnectedMiceForTesting([
            ConnectedMouseInfo(
                id: "046d:b034:secret_location_9988",
                productName: "User Personal Mouse Name",
                manufacturer: "Logitech",
                transport: "Bluetooth Low Energy",
                vendorID: 0x046D,
                productID: 0xB034,
                buttonCount: 7,
                reportIntervalMicroseconds: 7500
            )
        ])
        controller.startTraceRecording(durationSeconds: 2.0)
        #expect(controller.isRecordingTrace == true)
        controller.stopTraceRecordingEarly()

        for _ in 0..<40 {
            if !controller.isRecordingTrace && controller.lastRecordedTraceJSON != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        let exportedJSON = try #require(controller.lastRecordedTraceJSON)
        #expect(controller.isRecordingTrace == false)
        #expect(!exportedJSON.contains("User Personal Mouse Name"))
        #expect(!exportedJSON.contains("secret_location_9988"))
        let controllerReplay = try ScrollTraceReplayer.replayJSON(exportedJSON)
        #expect(controllerReplay.isValid == true)
    }

    @Test("录制器 512 槽容量边界截断与 ScrollTraceReplayer 非法相位/未闭合检出验证")
    func traceBufferCapacityCeilingAndReplayerViolationDetection() throws {
        // 1) 连续写入超过 512 槽：精确停在 512 条，stopReason == .capacity，零越界崩溃
        let capBuffer = PreallocatedTraceBuffer()
        _ = capBuffer.begin(
            atMonotonicNs: 0,
            epochOffsetNs: 0,
            durationLimitNs: 3_000_000_000,
            startedFromIdle: true,
            initialConfig: TraceSanitizedConfig(from: WheelGlideConfig(invertMouseScroll: true)),
            initialDisplay: TraceDisplayContext(viewportWidth: 1920, viewportHeight: 1080, refreshRateHz: 120),
            deviceHint: nil
        )

        var hitCapacityAt: Int?
        for idx in 0..<520 {
            var slot = RawTraceSlotPOD()
            slot.elapsedNs = UInt64(idx * 1_000_000)
            slot.kindRaw = 2 // timerFrame (空帧)
            if capBuffer.appendSlot(slot), hitCapacityAt == nil {
                hitCapacityAt = idx
            }
        }
        #expect(hitCapacityAt == 511)
        #expect(capBuffer.writeCount == 512)
        let capSnap = try #require(capBuffer.finishAndSnapshot(atMonotonicNs: 600_000_000, reason: .capacity))
        let capRec = capSnap.buildRecording()
        #expect(capRec.entries.count == 512)
        #expect(capRec.stopReason == .capacity)

        // 2) Replayer 能够准确检出人工伪造的相位互斥违例（scrollPhase != 0 && momentumPhase != 0）与未闭合终态
        let malformedRecording = ScrollTraceRecording(
            durationLimitNs: 3_000_000_000,
            stoppedAtNs: 100_000_000,
            stopReason: .manual,
            startedFromIdleState: true,
            initialConfig: TraceSanitizedConfig(from: WheelGlideConfig(invertMouseScroll: true)),
            initialDisplay: TraceDisplayContext(viewportWidth: 1920, viewportHeight: 1080, refreshRateHz: 120),
            entries: [
                TraceEntry(
                    index: 0,
                    elapsedNs: 0,
                    kind: .scrollInput,
                    swallowedOriginal: true,
                    input: TraceRawInputPayload(
                        hardwareRelativeNs: 0,
                        isContinuous: false,
                        isTablet: false,
                        scrollPhaseRaw: 0,
                        momentumPhaseRaw: 0,
                        modifiersMask: 0,
                        vertical: TraceAxisRawDelta(point: 1, line: 1, fixed: 0.1),
                        horizontal: TraceAxisRawDelta(point: 0, line: 0, fixed: 0.0)
                    ),
                    scheduledPixelsY: -36,
                    submittedFrames: [
                        TraceSubmittedFrame(kind: .pixel, pixelY: -4, pixelX: 0, scrollPhaseRaw: 1, momentumPhaseRaw: 1)
                    ]
                )
            ]
        )
        // 校验 replay 与 validateRecordedFrames 准确检出相位互斥违例（sp!=0 && mp!=0）及未闭合终态
        let noDrainReport = ScrollTraceReplayer.replay(malformedRecording, drainRemainingFrames: false)
        #expect(noDrainReport.isValid == false)
        #expect(!noDrainReport.frameMismatches.isEmpty)
        #expect(noDrainReport.violations.contains(.phaseMutualExclusion(entryIndex: 0, frameIndex: 0)))

        let unclosedRecording = ScrollTraceRecording(
            durationLimitNs: 3_000_000_000,
            stoppedAtNs: 100_000_000,
            stopReason: .duration,
            startedFromIdleState: true,
            initialConfig: TraceSanitizedConfig(from: WheelGlideConfig(invertMouseScroll: true)),
            initialDisplay: TraceDisplayContext(viewportWidth: 1920, viewportHeight: 1080, refreshRateHz: 120),
            entries: [
                TraceEntry(
                    index: 0,
                    elapsedNs: 0,
                    kind: .scrollInput,
                    swallowedOriginal: true,
                    submittedFrames: [
                        TraceSubmittedFrame(kind: .pixel, pixelY: -4, pixelX: 0, scrollPhaseRaw: 1, momentumPhaseRaw: 0)
                    ]
                )
            ]
        )
        let recordedViolations = ScrollTraceReplayer.validateRecordedFrames(unclosedRecording, requireTerminalIdle: true)
        #expect(recordedViolations == [.unclosedTerminalWirePhase(.gesture)])
        #expect(ScrollTraceReplayer.scanPrivacyViolations(inJSON: "{\"leak\":\"/Users/alice/file\"}") == ["leaked_filesystem_path"])
    }

    // MARK: - 5. 发版前双模型（Opus + Astra）联合复审实测反例闭环回归套件

    @Test("复审回归 P0-1：首批 CGEvent 投递构造失败时从旧冷态回滚，绝不捏造无前置 Began 的孤儿 Ended")
    func transactionalPostFailureNeverEmitsOrphanEnded() {
        let cfg = WheelGlideConfig(invertMouseScroll: true, mode: .smoothHigh, speedPreset: .medium)
        var sm = ScrollEngineStateMachine()
        var emittedBatches: [[SyntheticEventOutput]] = []

        // 模拟首批非零运动包构造失败返回 false，而零位移恢复封口包允许成功：
        // 若错误地在已推进状态上恢复就会发出 [Ended, MayBegin, Cancelled]；正确回滚 savedMachine 必须发出 0 包！
        let (_, tx) = ScrollEventTapRuntime.executeTransactionalScrollStep(
            stateMachine: &sm,
            input: RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.0),
            config: cfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0,
            viewportHeight: 1080.0,
            viewportWidth: 1920.0,
            ensureTimer: { _ in true },
            stopTimer: {},
            postOutputs: { batch in
                let hasNonZeroMotion = batch.contains { pkt in
                    if case let .pixelScroll(py, px, _, _, _, _) = pkt { return py != 0 || px != 0 }
                    return false
                }
                if hasNonZeroMotion {
                    return false
                }
                emittedBatches.append(batch)
                return true
            }
        )

        #expect(tx.rolledBack == true)
        #expect(tx.shouldSwallowOriginal == false)
        #expect(tx.postedOutputs.isEmpty)
        #expect(emittedBatches.isEmpty)
        #expect(sm.wirePhase == .idle)
        #expect(sm.isAnimating == false)
    }

    @Test("复审回归 P1-1/P1-2/P1-3：共享帧门拦截 1ms 早醒旧表、跨屏缩容 816px 精确记账、关闭急停反向保另一惯性轴")
    func sharedFrameGateViewportShrinkage816PxAndNonInstantReversePreservesOtherAxis() {
        // 1) P1-1: 120Hz 下 Y@0 发包后旧定时器 @1ms 早醒及 Y@0,X@2,Y@4,X@6 后的 @8.333ms 定时器均守共享半帧门
        let cfg = WheelGlideConfig(invertMouseScroll: false, mode: .smoothHigh, speedPreset: .medium)
        var gateSM = ScrollEngineStateMachine()
        let out0 = gateSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.0),
            config: cfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        #expect(out0.immediateOutputs.count == 1)
        // 旧定时器在 1ms 抢醒：未过 nextAllowedMotionTimestamp (4.167ms)，必须返回空！
        #expect(gateSM.stepFrame(at: 0.001, frameRateHz: 120.0).isEmpty)

        _ = gateSM.handleScrollEvent(RawScrollEventInput(pointDeltaAxis2: 1, timestampSeconds: 0.002), config: cfg, frontmostBundleID: nil, frameRateHz: 120.0)
        _ = gateSM.handleScrollEvent(RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.004), config: cfg, frontmostBundleID: nil, frameRateHz: 120.0)
        let out6 = gateSM.handleScrollEvent(RawScrollEventInput(pointDeltaAxis2: 1, timestampSeconds: 0.006), config: cfg, frontmostBundleID: nil, frameRateHz: 120.0)
        #expect(out6.immediateOutputs.count == 1)
        // @6ms 刚发包，nextAllowed 推进至 10.167ms -> @8.333ms 定时器帧不再发出仅隔 2.333ms 的第 3 个包！
        #expect(gateSM.stepFrame(at: 1.0 / 120.0, frameRateHz: 120.0).isEmpty)

        // 2) P1-2: Astra 816px 实测算例（2160p 大屏 Control 4x 批准 3888px -> 1ms 后移入 1080p 小屏上限 2700px）
        let shrinkCfg = WheelGlideConfig(
            invertMouseScroll: false,
            mode: .smoothHigh,
            speedPreset: .medium,
            stepSizeMultiplier: 4.0,
            controlToFastPage: true
        )
        var shrinkSM = ScrollEngineStateMachine()
        var shrinkEmittedY = 0

        let bigOut = shrinkSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, flagsRawValue: CGEventFlags.maskControl.rawValue, timestampSeconds: 0.0),
            config: shrinkCfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0,
            viewportHeight: 2160.0
        )
        #expect(bigOut.scheduledTargetPixelsY == 3888)
        for pkt in bigOut.immediateOutputs {
            if case let .pixelScroll(py, _, _, _, _, _) = pkt { shrinkEmittedY += Int(py) }
        }

        let smallOut = shrinkSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, flagsRawValue: CGEventFlags.maskControl.rawValue, timestampSeconds: 0.001),
            config: shrinkCfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0,
            viewportHeight: 1080.0
        )
        #expect(smallOut.scheduledTargetPixelsY == 0)
        for pkt in smallOut.immediateOutputs {
            if case let .pixelScroll(py, _, _, _, _, _) = pkt { shrinkEmittedY += Int(py) }
        }

        var tShrink = 0.001
        while shrinkSM.isAnimating {
            tShrink += 1.0 / 120.0
            for pkt in shrinkSM.stepFrame(at: tShrink, frameRateHz: 120.0) {
                if case let .pixelScroll(py, _, _, _, _, _) = pkt { shrinkEmittedY += Int(py) }
            }
        }
        #expect(shrinkSM.totalDroppedSignedPixelsY == 816)
        #expect(shrinkEmittedY + shrinkSM.totalDroppedSignedPixelsY == Int(bigOut.scheduledTargetPixelsY + smallOut.scheduledTargetPixelsY))

        // 3) P1-3: 关闭反向急停（instantReverseStop = false）时，惯性期仅 Y 反向重起不得误杀正在滑行的 X+！
        let noBrakeCfg = WheelGlideConfig(
            invertMouseScroll: false,
            mode: .smoothHigh,
            speedPreset: .medium,
            instantReverseStop: false,
            invertHorizontalScroll: false
        )
        var nbSM = ScrollEngineStateMachine()
        var nbEmittedX = 0
        let nbStart = nbSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, pointDeltaAxis2: 1, timestampSeconds: 0.0),
            config: noBrakeCfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        for pkt in nbStart.immediateOutputs {
            if case let .pixelScroll(_, px, _, _, _, _) = pkt { nbEmittedX += Int(px) }
        }
        var tNB = 0.0
        while tNB + (1.0 / 120.0) <= 0.150 + 1e-9 {
            tNB += 1.0 / 120.0
            for pkt in nbSM.stepFrame(at: tNB, frameRateHz: 120.0) {
                if case let .pixelScroll(_, px, _, _, _, _) = pkt { nbEmittedX += Int(px) }
            }
        }
        #expect(nbSM.wirePhase == .momentum)

        let nbRevY = nbSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: -1, timestampSeconds: 0.151),
            config: noBrakeCfg,
            frontmostBundleID: "com.apple.Safari",
            frameRateHz: 120.0
        )
        for pkt in nbRevY.immediateOutputs {
            if case let .pixelScroll(_, px, _, _, _, _) = pkt { nbEmittedX += Int(px) }
        }
        tNB = 0.151
        while nbSM.isAnimating {
            tNB += 1.0 / 120.0
            for pkt in nbSM.stepFrame(at: tNB, frameRateHz: 120.0) {
                if case let .pixelScroll(_, px, _, _, _, _) = pkt { nbEmittedX += Int(px) }
            }
        }
        #expect(nbSM.totalDroppedSignedPixelsX == 0)
        #expect(nbEmittedX == 36)

        // 4) P2: .smoothRegular 下 1px 微步首帧发完后 phaseLifecycle 立即归回 .idle
        let regMicroCfg = WheelGlideConfig(invertMouseScroll: true, mode: .smoothRegular, speedPreset: .medium, stepSizeMultiplier: 0.1, optionToPrecise: true)
        var regSM = ScrollEngineStateMachine()
        let regOut = regSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, flagsRawValue: CGEventFlags.maskAlternate.rawValue, timestampSeconds: 0.0),
            config: regMicroCfg,
            frontmostBundleID: nil,
            frameRateHz: 120.0
        )
        #expect(regOut.needsFrameTimer == false)
        #expect(regSM.phaseLifecycle == .idle)
    }

    @Test("复审回归 P1-9 & Opus P1-2：60Hz/120Hz 飞轮末输入 < 50ms 收敛封口，且静默 1s 后单格棘轮零短尾残留")
    func freeSpinStrict50msCeilingAt60And120HzAndZeroResidualRampAfterIdlePause() {
        let cfg = WheelGlideConfig(
            invertMouseScroll: true,
            mode: .smoothHigh,
            speedPreset: .medium,
            freeSpinAdaptiveDamping: true
        )

        // 1) Astra 8 格 BLE 序列与 30 格 USB 160Hz 序列在 60Hz 和 120Hz 下均在 < 50ms（120Hz < 45ms）内交清并封口
        for hz in [60.0, 120.0] {
            let dt = 1.0 / hz

            // 8 格 BLE（窗 0, 3 各双包 +0.4ms，其余单包，第 8 格在 75ms 即停）
            let bleTimestamps: [Double] = [0.000, 0.0004, 0.015, 0.030, 0.045, 0.0454, 0.060, 0.075]
            var bleSM = ScrollEngineStateMachine()
            var gridT = 0.0
            for tickT in bleTimestamps {
                while gridT + dt <= tickT {
                    gridT += dt
                    _ = bleSM.stepFrame(at: gridT, frameRateHz: hz)
                }
                _ = bleSM.handleScrollEvent(RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: tickT), config: cfg, frontmostBundleID: nil, frameRateHz: hz)
            }
            #expect(bleSM.verticalFreeSpinState == .freeSpin)
            let lastBLETick = bleTimestamps.last!
            while bleSM.isAnimating {
                gridT += dt
                _ = bleSM.stepFrame(at: gridT, frameRateHz: hz)
            }
            let bleSettle = gridT - lastBLETick
            #expect(bleSettle < (hz >= 120.0 ? 0.045 : 0.050))
            #expect(bleSM.wirePhase == .idle)

            // 30 格 USB 160Hz（间隔 6.25ms，末格在 181.25ms）
            var usbSM = ScrollEngineStateMachine()
            var usbGridT = 0.0
            var lastUSBTick = 0.0
            for i in 0..<30 {
                let tickT = Double(i) * 0.00625
                lastUSBTick = tickT
                while usbGridT + dt <= tickT {
                    usbGridT += dt
                    _ = usbSM.stepFrame(at: usbGridT, frameRateHz: hz)
                }
                _ = usbSM.handleScrollEvent(RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: tickT), config: cfg, frontmostBundleID: nil, frameRateHz: hz)
            }
            while usbSM.isAnimating {
                usbGridT += dt
                _ = usbSM.stepFrame(at: usbGridT, frameRateHz: hz)
            }
            let usbSettle = usbGridT - lastUSBTick
            #expect(usbSettle < (hz >= 120.0 ? 0.045 : 0.050))
            #expect(usbSM.wirePhase == .idle)

            // 2) Opus [P1-2] & Astra [P1-9]：飞轮停稳 1.0 秒后慢拨 1 格普通棘轮（-36 px），
            //    120Hz 首帧必须精确输出正常 (85ms, 320ms) 曲线的 -4 px（绝不能残留短阻尼输出 -22 px！）
            if hz == 120.0 {
                let singleAfterPauseTime = usbGridT + 1.0
                let singleOut = usbSM.handleScrollEvent(
                    RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: singleAfterPauseTime),
                    config: cfg,
                    frontmostBundleID: nil,
                    frameRateHz: 120.0
                )
                #expect(usbSM.verticalFreeSpinState == .ratchet)
                #expect(singleOut.scheduledTargetPixelsY == -36)
                if case let .pixelScroll(firstPy, _, _, _, _, _) = singleOut.immediateOutputs.first {
                    #expect(firstPy == -4)
                } else {
                    Issue.record("Expected initial pixelScroll packet")
                }
            }
        }
    }

    @Test("复审回归 P1-10 & P1-11：双缓冲零拷贝页回收、20ms 热测速种子 73px 复现、跨屏 A->B->A、切反转封口与三大篡改轨迹检出")
    func traceReplayerWarmSeedCrossDisplayReturnAndTamperDetection() throws {
        // 1) 起录前 20ms 刚拨过一格 .linear（TickRateAnalyzer 尚热），通过 initialWarmSeed 精确复现首格 73 px！
        let linearCfg = WheelGlideConfig(invertMouseScroll: false, mode: .linear, speedPreset: .medium)
        var warmSM = ScrollEngineStateMachine()
        _ = warmSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 0.980, hardwareTimestampSeconds: 0.980),
            config: linearCfg,
            frontmostBundleID: nil
        )
        let seed = warmSM.exportIdleWarmSeed(atMonotonicSeconds: 1.000, atHardwareSeconds: 1.000)
        #expect(seed != nil)

        let hotFirstOut = warmSM.handleScrollEvent(
            RawScrollEventInput(pointDeltaAxis1: 1, timestampSeconds: 1.000, hardwareTimestampSeconds: 1.000),
            config: linearCfg,
            frontmostBundleID: nil
        )
        #expect(hotFirstOut.scheduledTargetPixelsY > 36) // 热态加速步幅（~73 px）

        let warmRec = ScrollTraceRecording(
            epochOffsetNs: 1_000_000_000,
            durationLimitNs: 3_000_000_000,
            stoppedAtNs: 100_000_000,
            stopReason: .manual,
            startedFromIdleState: true,
            initialWarmSeed: seed,
            initialConfig: TraceSanitizedConfig(from: linearCfg),
            initialDisplay: TraceDisplayContext(viewportWidth: 1920, viewportHeight: 1080, refreshRateHz: 120),
            entries: [
                TraceEntry(
                    index: 0,
                    elapsedNs: 0,
                    kind: .scrollInput,
                    swallowedOriginal: true,
                    input: TraceRawInputPayload(
                        hardwareRelativeNs: 0,
                        isContinuous: false,
                        isTablet: false,
                        scrollPhaseRaw: 0,
                        momentumPhaseRaw: 0,
                        modifiersMask: 0,
                        vertical: TraceAxisRawDelta(point: 1, line: 1, fixed: 0.1),
                        horizontal: TraceAxisRawDelta(point: 0, line: 0, fixed: 0.0)
                    ),
                    scheduledPixelsY: hotFirstOut.scheduledTargetPixelsY,
                    submittedFrames: hotFirstOut.immediateOutputs.map { RawTracePacketPOD.from($0).toSubmittedFrame() }
                )
            ]
        )
        let warmReport = ScrollTraceReplayer.replay(warmRec)
        #expect(warmReport.isValid == true)
        #expect(warmReport.scheduledPixelsY == Int(hotFirstOut.scheduledTargetPixelsY))

        // 2) 跨屏 A (1080p) -> B (900p) -> A (1080p) Control 快滚 [486, 405, 486] + 中途切换反转触发封口
        let pageCfg = WheelGlideConfig(invertMouseScroll: false, mode: .linear, speedPreset: .medium, controlToFastPage: true)
        let dispA = TraceDisplayContext(viewportWidth: 1920, viewportHeight: 1080, refreshRateHz: 120)
        let dispB = TraceDisplayContext(viewportWidth: 1440, viewportHeight: 900, refreshRateHz: 60)
        let ctrlMask = TraceModifierBits.controlBit
        let ctrlInput = TraceRawInputPayload(
            hardwareRelativeNs: nil,
            isContinuous: false,
            isTablet: false,
            scrollPhaseRaw: 0,
            momentumPhaseRaw: 0,
            modifiersMask: ctrlMask,
            vertical: TraceAxisRawDelta(point: 1, line: 1, fixed: 0.1),
            horizontal: TraceAxisRawDelta(point: 0, line: 0, fixed: 0.0)
        )
        let crossDisplayRec = ScrollTraceRecording(
            durationLimitNs: 3_000_000_000,
            stoppedAtNs: 500_000_000,
            stopReason: .manual,
            startedFromIdleState: true,
            initialConfig: TraceSanitizedConfig(from: pageCfg),
            initialDisplay: dispA,
            entries: [
                TraceEntry(
                    index: 0,
                    elapsedNs: 0,
                    kind: .scrollInput,
                    swallowedOriginal: true,
                    display: nil, // 屏幕 A -> 486 px
                    input: ctrlInput,
                    scheduledPixelsY: 486,
                    submittedFrames: [TraceSubmittedFrame(kind: .line, pixelY: 486, lineY: 48)]
                ),
                TraceEntry(
                    index: 1,
                    elapsedNs: 200_000_000,
                    kind: .scrollInput,
                    swallowedOriginal: true,
                    display: dispB, // 移至屏幕 B -> 405 px
                    input: ctrlInput,
                    scheduledPixelsY: 405,
                    submittedFrames: [TraceSubmittedFrame(kind: .line, pixelY: 405, lineY: 40)]
                ),
                TraceEntry(
                    index: 2,
                    elapsedNs: 400_000_000,
                    kind: .scrollInput,
                    swallowedOriginal: true,
                    display: nil, // 移回屏幕 A（无 override）-> 必须还原回 486 px，绝不卡在 405 px！
                    input: ctrlInput,
                    scheduledPixelsY: 486,
                    submittedFrames: [TraceSubmittedFrame(kind: .line, pixelY: 486, lineY: 48)]
                )
            ]
        )
        let crossDisplayReport = ScrollTraceReplayer.replay(crossDisplayRec)
        #expect(crossDisplayReport.isValid == true)
        #expect(crossDisplayReport.emittedPixelsY == 486 + 405 + 486)

        // 3) 篡改冷态已录账（scheduled=999, dropped=99, swallowed=false）但保留真实 36px 输出 -> 必须检出 entryAccountingMismatch！
        var tamperedAccounting = crossDisplayRec
        tamperedAccounting.entries = [
            TraceEntry(
                index: 0,
                elapsedNs: 0,
                kind: .scrollInput,
                swallowedOriginal: false,
                input: TraceRawInputPayload(
                    hardwareRelativeNs: nil,
                    isContinuous: false,
                    isTablet: false,
                    scrollPhaseRaw: 0,
                    momentumPhaseRaw: 0,
                    modifiersMask: 0,
                    vertical: TraceAxisRawDelta(point: 1, line: 1, fixed: 0.1),
                    horizontal: TraceAxisRawDelta(point: 0, line: 0, fixed: 0.0)
                ),
                scheduledPixelsY: 999,
                droppedPixelsY: 99,
                submittedFrames: [TraceSubmittedFrame(kind: .line, pixelY: 36, lineY: 3)]
            )
        ]
        let tamperedReport = ScrollTraceReplayer.replay(tamperedAccounting)
        #expect(tamperedReport.isValid == false)
        #expect(tamperedReport.violations.contains {
            if case .entryAccountingMismatch = $0 { return true }
            return false
        })

        // 4) 热态起点（startedFromIdleState == false）注入双非零相位 (sp=1, mp=1) -> 必须无条件检出 phaseMutualExclusion！
        let hotDualPhaseRec = ScrollTraceRecording(
            durationLimitNs: 3_000_000_000,
            stoppedAtNs: 50_000_000,
            stopReason: .manual,
            startedFromIdleState: false,
            initialWirePhase: .gesture,
            initialConfig: TraceSanitizedConfig(from: WheelGlideConfig()),
            initialDisplay: dispA,
            entries: [
                TraceEntry(
                    index: 0,
                    elapsedNs: 10_000_000,
                    kind: .timerFrame,
                    submittedFrames: [TraceSubmittedFrame(kind: .pixel, pixelY: -5, scrollPhaseRaw: 2, momentumPhaseRaw: 2)]
                )
            ]
        )
        let hotDualReport = ScrollTraceReplayer.replay(hotDualPhaseRec, drainRemainingFrames: false)
        #expect(hotDualReport.isValid == false)
        #expect(hotDualReport.violations.contains(.phaseMutualExclusion(entryIndex: 0, frameIndex: 0)))

        // 5) 同批 Began -> Ended -> Began -> Ended -> MayBegin -> Cancelled（漏掉首段 Ended 的紧邻后继义务）-> 必须检出 gestureEndedWithoutFollowupInBatch！
        let missingFollowupRec = ScrollTraceRecording(
            durationLimitNs: 3_000_000_000,
            stoppedAtNs: 50_000_000,
            stopReason: .manual,
            startedFromIdleState: true,
            initialConfig: TraceSanitizedConfig(from: WheelGlideConfig()),
            initialDisplay: dispA,
            entries: [
                TraceEntry(
                    index: 0,
                    elapsedNs: 0,
                    kind: .sealControl,
                    submittedFrames: [
                        TraceSubmittedFrame(kind: .pixel, pixelY: -4, scrollPhaseRaw: GesturePhase.began.rawValue),
                        TraceSubmittedFrame(kind: .pixel, pixelY: 0, scrollPhaseRaw: GesturePhase.ended.rawValue),
                        TraceSubmittedFrame(kind: .pixel, pixelY: -4, scrollPhaseRaw: GesturePhase.began.rawValue),
                        TraceSubmittedFrame(kind: .pixel, pixelY: 0, scrollPhaseRaw: GesturePhase.ended.rawValue),
                        TraceSubmittedFrame(kind: .pixel, pixelY: 0, scrollPhaseRaw: GesturePhase.mayBegin.rawValue),
                        TraceSubmittedFrame(kind: .pixel, pixelY: 0, scrollPhaseRaw: GesturePhase.cancelled.rawValue)
                    ]
                )
            ]
        )
        let followupViolations = ScrollTraceReplayer.validateRecordedFrames(missingFollowupRec)
        #expect(followupViolations.contains(.gestureEndedWithoutFollowupInBatch(entryIndex: 0)))
    }
}
