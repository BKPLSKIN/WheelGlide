import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

// MARK: - 多屏幕刷新率与逻辑视口快照

public struct DisplayMetricSnapshot: Equatable, Sendable {
    public var displayID: CGDirectDisplayID
    public var bounds: CGRect
    public var logicalSize: CGSize
    public var refreshRateHz: Double

    public init(
        displayID: CGDirectDisplayID,
        bounds: CGRect,
        logicalSize: CGSize,
        refreshRateHz: Double
    ) {
        self.displayID = displayID
        self.bounds = bounds
        self.logicalSize = logicalSize
        self.refreshRateHz = max(30.0, min(refreshRateHz, 480.0))
    }
}

// MARK: - 系统环境、辅助功能权限与只读探测工具

public enum SystemEnvironmentSupport {
    /// 静默或带系统弹窗检查当前进程是否具备辅助功能（Accessibility）权限
    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if !prompt {
            return AXIsProcessTrusted()
        }
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: prompt as CFBoolean] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// 打开系统设置 -> 隐私与安全性 -> 辅助功能面板
    @MainActor
    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 校验目标 Bundle ID 是否可安全传递给 `tccutil reset`（严禁空串或无点号标识，防止误清空整机辅助功能授权）
    public static func isSafeBundleIdentifierForTCCReset(_ bundleIdentifier: String) -> Bool {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("."), !trimmed.hasPrefix("-") else {
            return false
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// 调用 `/usr/bin/tccutil reset Accessibility <bundleID>` 仅清除当前应用自身的旧授权记录
    @discardableResult
    public static func resetAccessibilityTCC(
        bundleIdentifier: String = AppIdentity.currentBundleID
    ) -> Bool {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeBundleIdentifierForTCCReset(trimmed) else {
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", trimmed]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// 纯函数解析系统自然滚动偏好值（未显式落盘时 macOS 默认值为 `true`）
    public static func parseNaturalScrollingPreference(_ rawValue: Any?) -> Bool {
        guard let rawValue else {
            return true
        }
        if let number = rawValue as? NSNumber {
            return number.boolValue
        }
        if let boolVal = rawValue as? Bool {
            return boolVal
        }
        return true
    }

    /// 只读读取系统全局「自然滚动」开关
    public static func isSystemNaturalScrollingEnabled() -> Bool {
        let key = "com.apple.swipescrolldirection" as CFString
        let rawValue = CFPreferencesCopyAppValue(key, kCFPreferencesAnyApplication)
        return parseNaturalScrollingPreference(rawValue)
    }

    /// 只读获取当前主屏幕刷新率（适配 120Hz ProMotion 与外接高刷显示器）
    public static func currentMainDisplayRefreshRateHz() -> Int {
        if Thread.isMainThread {
            let primaryFPS = MainActor.assumeIsolated {
                NSScreen.screens.first?.maximumFramesPerSecond ?? 0
            }
            if primaryFPS > 0 {
                return primaryFPS
            }
        }
        if let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()) {
            let rate = Int(mode.refreshRate.rounded())
            if rate > 0 {
                return rate
            }
        }
        return 120
    }

    /// 只读获取主屏幕逻辑点尺寸
    public static func currentMainDisplaySize() -> CGSize {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        if bounds.width > 0 && bounds.height > 0 {
            return bounds.size
        }
        return CGSize(width: 1920, height: 1080)
    }

    /// 在主线程采集全部在线屏幕的 Quartz 全局坐标框、逻辑尺寸与刷新率快照
    @MainActor
    public static func collectDisplaySnapshots() -> [DisplayMetricSnapshot] {
        var result: [DisplayMetricSnapshot] = []
        for screen in NSScreen.screens {
            let idKey = NSDeviceDescriptionKey("NSScreenNumber")
            let displayID = (screen.deviceDescription[idKey] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            let cgBounds = CGDisplayBounds(displayID)
            let bounds = (cgBounds.width > 0 && cgBounds.height > 0) ? cgBounds : screen.frame
            let fps = screen.maximumFramesPerSecond > 0
                ? Double(screen.maximumFramesPerSecond)
                : Double(currentMainDisplayRefreshRateHz())
            result.append(DisplayMetricSnapshot(
                displayID: displayID,
                bounds: bounds,
                logicalSize: bounds.size,
                refreshRateHz: fps
            ))
        }
        if result.isEmpty {
            let mainID = CGMainDisplayID()
            let bounds = CGDisplayBounds(mainID)
            let size = (bounds.width > 0 && bounds.height > 0) ? bounds.size : CGSize(width: 1920, height: 1080)
            result.append(DisplayMetricSnapshot(
                displayID: mainID,
                bounds: CGRect(origin: .zero, size: size),
                logicalSize: size,
                refreshRateHz: Double(currentMainDisplayRefreshRateHz())
            ))
        }
        return result
    }

    /// 单调高精度时钟（秒，基于 `CLOCK_UPTIME_RAW`）
    @inline(__always)
    public static func monotonicSeconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) * 1e-9
    }
}

// MARK: - 实时 CGEventTap 与专用 RunLoop 高精度帧驱动运行时

final class ScrollEventTapRuntime: @unchecked Sendable {
    struct TelemetryBatch: Sendable {
        let generation: UInt64
        let sample: ScrollTelemetrySample?
        let totalIntercepted: Int
        let totalPassedThrough: Int
    }

    private static let activeTapCounter = OSAllocatedUnfairLock<Int>(initialState: 0)

    static var hasAnyActiveTap: Bool {
        activeTapCounter.withLock { $0 > 0 }
    }

    private struct ProtectedState {
        var config: WheelGlideConfig
        var frontmostBundleID: String?
        var telemetryEnabled: Bool = false
        var telemetryGeneration: UInt64 = 1
        var primaryRefreshRateHz: Double = 120.0
        var primaryViewportSize: CGSize = CGSize(width: 1920, height: 1080)
        var displays: [DisplayMetricSnapshot] = []

        var stateMachine = ScrollEngineStateMachine()
        var sideButtonTracker = SideButtonStateTracker()

        var tapPort: CFMachPort?
        var runLoopSource: CFRunLoopSource?
        var tapRunLoop: CFRunLoop?
        var subscribedSideButtons: Bool = false
        var isTapEnabled: Bool = false
        var isShuttingDown: Bool = false

        var frameTimer: CFRunLoopTimer?
        var activeTimerRefreshRateHz: Double = 0.0

        var interceptedCount: Int = 0
        var passedThroughCount: Int = 0
        var lastSampleTime: Double = 0.0
        var lastCountPushTime: Double = 0.0
        var recentTimeoutTimestamps: (Double, Double, Double) = (0, 0, 0)
        var timeoutWriteIdx: Int = 0
    }

    private let lock: OSAllocatedUnfairLock<ProtectedState>
    private let emissionLock = OSAllocatedUnfairLock<Void>(initialState: ())
    private let eventSource: CGEventSource?
    private let onTelemetry: @Sendable (TelemetryBatch) -> Void
    private let onTapNeedsRecreation: @Sendable () -> Void

    private var workerThread: Thread?
    private let runLoopReadySemaphore = DispatchSemaphore(value: 0)

    init(
        initialConfig: WheelGlideConfig,
        initialFrontmostBundleID: String?,
        onTelemetry: @escaping @Sendable (TelemetryBatch) -> Void,
        onTapNeedsRecreation: @escaping @Sendable () -> Void = {}
    ) {
        let hz = Double(SystemEnvironmentSupport.currentMainDisplayRefreshRateHz())
        let size = SystemEnvironmentSupport.currentMainDisplaySize()
        let state = ProtectedState(
            config: initialConfig.normalized(),
            frontmostBundleID: initialFrontmostBundleID,
            primaryRefreshRateHz: hz,
            primaryViewportSize: size,
            displays: [
                DisplayMetricSnapshot(
                    displayID: CGMainDisplayID(),
                    bounds: CGRect(origin: .zero, size: size),
                    logicalSize: size,
                    refreshRateHz: hz
                )
            ]
        )
        self.lock = OSAllocatedUnfairLock(uncheckedState: state)
        self.onTelemetry = onTelemetry
        self.onTapNeedsRecreation = onTapNeedsRecreation

        let src = CGEventSource(stateID: .privateState)
        src?.userData = ScrollEngineStateMachine.syntheticUserDataMagic
        self.eventSource = src
    }

    deinit {
        shutdown()
    }

    // MARK: - 健康自检

    func isTapHealthy() -> Bool {
        lock.withLockUnchecked { state in
            guard state.isTapEnabled, let port = state.tapPort else {
                return false
            }
            return CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port)
        }
    }

    // MARK: - 配置与上下文热更新（统一调度至专用 tapRunLoop 保持事件严格保序）

    func updateConfig(_ newConfig: WheelGlideConfig) {
        let sanitized = newConfig.normalized()
        let tapRL = lock.withLockUnchecked { state -> CFRunLoop? in
            if state.tapRunLoop == nil {
                state.config = sanitized
            }
            return state.tapRunLoop
        }

        guard let tapRL else { return }
        CFRunLoopPerformBlock(tapRL, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.applyConfigOnTapRunLoop(sanitized)
        }
        CFRunLoopWakeUp(tapRL)
    }

    private func applyConfigOnTapRunLoop(_ newConfig: WheelGlideConfig) {
        let (sealPackets, needsReinstall) = lock.withLockUnchecked { state -> ([SyntheticEventOutput], Bool) in
            let prevSideButtons = state.subscribedSideButtons
            let prevEnabled = state.config.isEnabled
            let prevMode = state.config.mode
            state.config = newConfig

            let nowExcluded: Bool
            if let frontID = state.frontmostBundleID, !frontID.isEmpty {
                nowExcluded = newConfig.excludedBundleIDs.contains(frontID)
            } else {
                nowExcluded = false
            }

            let shouldSealActiveAnimation = (!newConfig.isEnabled && prevEnabled)
                || (prevMode != newConfig.mode)
                || nowExcluded

            if !newConfig.isEnabled || !newConfig.sideButtonsBackForward || nowExcluded {
                state.sideButtonTracker.reset()
            }

            var packets: [SyntheticEventOutput] = []
            if shouldSealActiveAnimation {
                packets = state.stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: true)
                Self.stopFrameTimerLocked(&state)
            }
            let reinstall = state.isTapEnabled && (prevSideButtons != newConfig.sideButtonsBackForward)
            return (packets, reinstall)
        }

        if !sealPackets.isEmpty {
            _ = postSyntheticOutputs(sealPackets)
        }

        if needsReinstall {
            stopTap()
            if !startTap() {
                onTapNeedsRecreation()
            }
        }
    }

    func sealActiveGestureIfNeeded() {
        let tapRL = lock.withLockUnchecked { $0.tapRunLoop }
        guard let tapRL else { return }
        CFRunLoopPerformBlock(tapRL, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self else { return }
            let packets = self.lock.withLockUnchecked { state -> [SyntheticEventOutput] in
                guard state.stateMachine.isAnimating || state.stateMachine.phaseLifecycle != .idle else {
                    return []
                }
                Self.stopFrameTimerLocked(&state)
                return state.stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: true)
            }
            if !packets.isEmpty {
                _ = self.postSyntheticOutputs(packets)
            }
        }
        CFRunLoopWakeUp(tapRL)
    }

    func updateDisplaySnapshots(
        _ snapshots: [DisplayMetricSnapshot],
        primaryRefreshRateHz: Int,
        primaryViewportSize: CGSize
    ) {
        let safePrimaryHz = Double(max(30, min(primaryRefreshRateHz, 480)))
        let tapRL = lock.withLockUnchecked { state -> CFRunLoop? in
            state.displays = snapshots
            state.primaryRefreshRateHz = safePrimaryHz
            state.primaryViewportSize = primaryViewportSize
            return state.tapRunLoop
        }

        if let tapRL {
            CFRunLoopPerformBlock(tapRL, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                guard let self else { return }
                self.lock.withLockUnchecked { state in
                    if state.frameTimer != nil && abs(state.activeTimerRefreshRateHz - safePrimaryHz) >= 1.0 {
                        _ = self.rescheduleFrameTimerLocked(&state, targetHz: safePrimaryHz)
                    }
                }
            }
            CFRunLoopWakeUp(tapRL)
        }
    }

    func updateDisplayMetrics(refreshRateHz: Int, viewportSize: CGSize) {
        let snapshot = DisplayMetricSnapshot(
            displayID: CGMainDisplayID(),
            bounds: CGRect(origin: .zero, size: viewportSize),
            logicalSize: viewportSize,
            refreshRateHz: Double(max(30, refreshRateHz))
        )
        updateDisplaySnapshots([snapshot], primaryRefreshRateHz: refreshRateHz, primaryViewportSize: viewportSize)
    }

    func updateFrontmostBundleID(_ bundleID: String?) {
        let tapRL = lock.withLockUnchecked { state -> CFRunLoop? in
            if state.tapRunLoop == nil {
                state.frontmostBundleID = bundleID
            }
            return state.tapRunLoop
        }

        guard let tapRL else { return }
        CFRunLoopPerformBlock(tapRL, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self else { return }
            let sealPackets = self.lock.withLockUnchecked { state -> [SyntheticEventOutput] in
                state.frontmostBundleID = bundleID
                if let bundleID, !bundleID.isEmpty, state.config.excludedBundleIDs.contains(bundleID) {
                    let packets = state.stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: true)
                    Self.stopFrameTimerLocked(&state)
                    return packets
                }
                return []
            }
            if !sealPackets.isEmpty {
                _ = self.postSyntheticOutputs(sealPackets)
            }
        }
        CFRunLoopWakeUp(tapRL)
    }

    func setTelemetryEnabled(_ enabled: Bool) -> (generation: UInt64, intercepted: Int, passedThrough: Int) {
        lock.withLockUnchecked { state in
            state.telemetryEnabled = enabled
            state.telemetryGeneration &+= 1
            return (state.telemetryGeneration, state.interceptedCount, state.passedThroughCount)
        }
    }

    func resetCounters() -> UInt64 {
        lock.withLockUnchecked { state in
            state.interceptedCount = 0
            state.passedThroughCount = 0
            state.telemetryGeneration &+= 1
            return state.telemetryGeneration
        }
    }

    // MARK: - EventTap 启停控制（窄事件订阅：严禁订阅任何鼠标移动/拖拽事件！）

    func startTap() -> Bool {
        let alreadyHealthy = lock.withLockUnchecked { state -> Bool in
            guard !state.isShuttingDown else { return false }
            if state.isTapEnabled, let port = state.tapPort {
                if CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port) {
                    return true
                }
            }
            return false
        }
        if alreadyHealthy {
            return true
        }

        stopTap()

        guard let targetRunLoop = ensureDedicatedInputRunLoop() else {
            return false
        }
        let includeSideButtons = lock.withLockUnchecked { $0.config.sideButtonsBackForward }

        // 8KHz 鼠标保护铁律：仅订阅 scrollWheel，开启侧键时按需加 otherMouseDown/Up，严禁任何 mouseMoved/Dragged！
        var mask: CGEventMask = (1 << CGEventType.scrollWheel.rawValue)
        if includeSideButtons {
            mask |= (1 << CGEventType.otherMouseDown.rawValue)
            mask |= (1 << CGEventType.otherMouseUp.rawValue)
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { proxy, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let runtime = Unmanaged<ScrollEventTapRuntime>.fromOpaque(userInfo).takeUnretainedValue()
            return runtime.handleEventTapCallback(proxy: proxy, type: type, event: event)
        }

        let createdPort = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        )

        guard let port = createdPort else {
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }

        lock.withLockUnchecked { state in
            state.tapPort = port
            state.runLoopSource = source
            state.subscribedSideButtons = includeSideButtons
            state.isTapEnabled = true
        }

        CFRunLoopAddSource(targetRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        CFRunLoopWakeUp(targetRunLoop)

        Self.activeTapCounter.withLock { $0 += 1 }
        return true
    }

    func stopTap() {
        let (port, source, runLoop, sealPackets, wasActive) = lock.withLockUnchecked {
            state -> (CFMachPort?, CFRunLoopSource?, CFRunLoop?, [SyntheticEventOutput], Bool) in
            let p = state.tapPort
            let s = state.runLoopSource
            let rl = state.tapRunLoop
            let active = state.isTapEnabled
            state.tapPort = nil
            state.runLoopSource = nil
            state.isTapEnabled = false
            state.sideButtonTracker.reset()
            Self.stopFrameTimerLocked(&state)
            let packets = state.stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: true)
            return (p, s, rl, packets, active)
        }

        if !sealPackets.isEmpty {
            _ = postSyntheticOutputs(sealPackets)
        }

        if let port {
            if CFMachPortIsValid(port) {
                CGEvent.tapEnable(tap: port, enable: false)
            }
            if let source, let runLoop {
                CFRunLoopRemoveSource(runLoop, source, .commonModes)
                CFRunLoopWakeUp(runLoop)
            }
            CFMachPortInvalidate(port)
        }

        if wasActive {
            Self.activeTapCounter.withLock { $0 = max(0, $0 - 1) }
        }
    }

    func shutdown() {
        stopTap()
        let runLoop = lock.withLockUnchecked { state -> CFRunLoop? in
            state.isShuttingDown = true
            let rl = state.tapRunLoop
            state.tapRunLoop = nil
            return rl
        }
        if let runLoop {
            CFRunLoopStop(runLoop)
            CFRunLoopWakeUp(runLoop)
        }
    }

    private func ensureDedicatedInputRunLoop() -> CFRunLoop? {
        let existingOrShuttingDown = lock.withLockUnchecked { state -> (CFRunLoop?, Bool) in
            (state.tapRunLoop, state.isShuttingDown)
        }
        if existingOrShuttingDown.1 {
            return nil
        }
        if let existing = existingOrShuttingDown.0 {
            return existing
        }

        let thread = Thread { [weak self] in
            let currentRL = CFRunLoopGetCurrent()
            let keepAlivePort = Port()
            RunLoop.current.add(keepAlivePort, forMode: .common)
            if let self {
                self.lock.withLockUnchecked { state in
                    state.tapRunLoop = currentRL
                }
                self.runLoopReadySemaphore.signal()
            }
            CFRunLoopRun()
        }
        thread.name = "\(AppIdentity.currentBundleID).hid-event-tap"
        thread.qualityOfService = .userInteractive
        self.workerThread = thread
        thread.start()

        _ = runLoopReadySemaphore.wait(timeout: .now() + .seconds(2))
        return lock.withLockUnchecked { $0.tapRunLoop }
    }

    // MARK: - CGEventTap 实时回调处理（运行于专用 tapRunLoop 线程）

    private func handleEventTapCallback(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        _ = proxy

        // 1. 超时或用户输入禁用自愈重连 + 半开手势安全清理
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            handleTapDisabledEvent(type: type)
            return nil
        }

        // 2. 防重入二次校验：自身合成事件直接零开销放行
        let userData = event.getIntegerValueField(.eventSourceUserData)
        if userData == ScrollEngineStateMachine.syntheticUserDataMagic {
            return Unmanaged.passUnretained(event)
        }

        // 3. 侧键 Button 4/5 有状态配对处理
        if type == .otherMouseDown || type == .otherMouseUp {
            return handleSideButtonEvent(type: type, event: event)
        }

        guard type == .scrollWheel else {
            return Unmanaged.passUnretained(event)
        }

        // 4. 120Hz 触控板超快筛零分配旁路
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
        if isContinuous != 0 {
            let bypassed = lock.withLockUnchecked { state -> Bool in
                guard state.config.isEnabled else { return true }
                if !state.telemetryEnabled
                    && !state.stateMachine.isAnimating
                    && state.stateMachine.phaseLifecycle == .idle
                {
                    state.passedThroughCount += 1
                    return true
                }
                return false
            }
            if bypassed {
                return Unmanaged.passUnretained(event)
            }
        }

        let now = SystemEnvironmentSupport.monotonicSeconds()
        let rawHardwareNs = event.timestamp
        let hwSeconds: Double? = rawHardwareNs > 0 ? (Double(rawHardwareNs) * 1e-9) : nil
        let cursorLocation = event.location

        let rawInput = RawScrollEventInput(
            isContinuous: isContinuous,
            scrollPhase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
            momentumPhase: event.getIntegerValueField(.scrollWheelEventMomentumPhase),
            tabletDeviceID: event.getIntegerValueField(.tabletEventDeviceID),
            pointDeltaAxis1: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1),
            pointDeltaAxis2: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2),
            lineDeltaAxis1: event.getIntegerValueField(.scrollWheelEventDeltaAxis1),
            lineDeltaAxis2: event.getIntegerValueField(.scrollWheelEventDeltaAxis2),
            fixedPtDeltaAxis1: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1),
            fixedPtDeltaAxis2: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2),
            flagsRawValue: event.flags.rawValue,
            timestampSeconds: now,
            hardwareTimestampSeconds: hwSeconds,
            eventSourceUserData: userData
        )

        let (outcome, timerReady, telemetryBatch) = lock.withLockUnchecked {
            state -> (ScrollEventHandlingOutcome, Bool, TelemetryBatch?) in
            let (targetHz, viewportSize) = Self.resolveDisplayMetricsLocked(state, at: cursorLocation)
            let result = state.stateMachine.handleScrollEvent(
                rawInput,
                config: state.config,
                frontmostBundleID: state.frontmostBundleID,
                frameRateHz: targetHz,
                viewportHeight: viewportSize.height,
                viewportWidth: viewportSize.width
            )

            let timerOK: Bool
            if result.needsFrameTimer {
                timerOK = self.ensureFrameTimerRunningLocked(&state, targetHz: targetHz)
            } else {
                Self.stopFrameTimerLocked(&state)
                timerOK = true
            }

            let batch = Self.recordTelemetryIfEnabledLocked(
                &state,
                rawInput: rawInput,
                outcome: result,
                now: now
            )
            return (result, timerOK, batch)
        }

        var emissionSucceeded = true
        if !outcome.immediateOutputs.isEmpty {
            emissionSucceeded = postSyntheticOutputs(outcome.immediateOutputs)
        }

        if let telemetryBatch {
            onTelemetry(telemetryBatch)
        }

        // 防丢包铁律：若合成 CGEvent 构造投递失败或帧定时器无法创建，立即回滚状态机并原样放行原硬件事件！
        if outcome.shouldSwallowOriginal {
            if !emissionSucceeded || (outcome.needsFrameTimer && !timerReady) {
                lock.withLockUnchecked { state in
                    Self.stopFrameTimerLocked(&state)
                    _ = state.stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: false)
                }
                return Unmanaged.passUnretained(event)
            }
            return nil
        } else {
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleTapDisabledEvent(type: CGEventType) {
        let now = SystemEnvironmentSupport.monotonicSeconds()
        let (port, shouldRecover, sealPackets, frequentTimeouts) = lock.withLockUnchecked {
            state -> (CFMachPort?, Bool, [SyntheticEventOutput], Bool) in
            Self.stopFrameTimerLocked(&state)
            state.sideButtonTracker.reset()
            let packets = state.stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: true)

            var burstTimeout = false
            if type == .tapDisabledByTimeout {
                let oldest: Double = switch state.timeoutWriteIdx {
                case 0: state.recentTimeoutTimestamps.0
                case 1: state.recentTimeoutTimestamps.1
                default: state.recentTimeoutTimestamps.2
                }
                if oldest > 0 && (now - oldest) < 2.0 {
                    burstTimeout = true
                }
                switch state.timeoutWriteIdx {
                case 0: state.recentTimeoutTimestamps.0 = now
                case 1: state.recentTimeoutTimestamps.1 = now
                default: state.recentTimeoutTimestamps.2 = now
                }
                state.timeoutWriteIdx = (state.timeoutWriteIdx + 1) % 3
            }

            return (state.tapPort, state.isTapEnabled && !state.isShuttingDown, packets, burstTimeout)
        }

        // 无论后续是原地恢复还是走重建分支，只要存在半开手势封口包，必须第一时间发出（防止浏览器/编辑器悬停锁死）！
        if !sealPackets.isEmpty {
            _ = postSyntheticOutputs(sealPackets)
        }

        guard shouldRecover else { return }

        guard let port, !frequentTimeouts, CFMachPortIsValid(port) else {
            onTapNeedsRecreation()
            return
        }

        CGEvent.tapEnable(tap: port, enable: true)
        if !(CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port)) {
            onTapNeedsRecreation()
        }
    }

    private func handleSideButtonEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        let isDown = (type == .otherMouseDown)

        let disposition = lock.withLockUnchecked { state in
            state.sideButtonTracker.handleEvent(
                buttonNumber: buttonNumber,
                isMouseDown: isDown,
                config: state.config,
                frontmostBundleID: state.frontmostBundleID
            )
        }

        switch disposition {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .swallowOnly:
            return nil
        case .emitShortcut(let keyCode, let flagsRawValue):
            let posted = postKeyShortcutIfPossible(keyCode: keyCode, flagsRawValue: flagsRawValue)
            if !posted {
                lock.withLockUnchecked { state in
                    state.sideButtonTracker.rollbackSwallowedDown(buttonNumber: buttonNumber)
                }
                return Unmanaged.passUnretained(event)
            }
            return nil
        }
    }

    private static func resolveDisplayMetricsLocked(
        _ state: ProtectedState,
        at point: CGPoint
    ) -> (refreshRateHz: Double, viewportSize: CGSize) {
        for display in state.displays where display.bounds.contains(point) {
            return (display.refreshRateHz, display.logicalSize)
        }
        return (state.primaryRefreshRateHz, state.primaryViewportSize)
    }

    // MARK: - 高精度帧定时器（直接挂载于 tapRunLoop，零跨线程竞争、静止 0% CPU）

    @discardableResult
    private func ensureFrameTimerRunningLocked(_ state: inout ProtectedState, targetHz: Double) -> Bool {
        let clampedHz = max(30.0, min(targetHz, 240.0))
        if state.frameTimer != nil {
            if abs(state.activeTimerRefreshRateHz - clampedHz) >= 1.0 {
                return rescheduleFrameTimerLocked(&state, targetHz: clampedHz)
            }
            return true
        }
        return rescheduleFrameTimerLocked(&state, targetHz: clampedHz)
    }

    @discardableResult
    private func rescheduleFrameTimerLocked(_ state: inout ProtectedState, targetHz: Double) -> Bool {
        Self.stopFrameTimerLocked(&state)
        guard let tapRL = state.tapRunLoop else { return false }

        let clampedHz = max(30.0, min(targetHz, 240.0))
        let interval = 1.0 / clampedHz
        let firstFire = CFAbsoluteTimeGetCurrent() + interval

        guard let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            firstFire,
            interval,
            0,
            0,
            { [weak self] _ in
                self?.onFrameTick()
            }
        ) else {
            return false
        }

        CFRunLoopTimerSetTolerance(timer, 0.00015)
        CFRunLoopAddTimer(tapRL, timer, .commonModes)
        state.frameTimer = timer
        state.activeTimerRefreshRateHz = clampedHz
        return true
    }

    private static func stopFrameTimerLocked(_ state: inout ProtectedState) {
        if let timer = state.frameTimer {
            state.frameTimer = nil
            state.activeTimerRefreshRateHz = 0.0
            CFRunLoopTimerInvalidate(timer)
        }
    }

    private func onFrameTick() {
        let now = SystemEnvironmentSupport.monotonicSeconds()
        let outputs = lock.withLockUnchecked { state -> [SyntheticEventOutput] in
            let packets = state.stateMachine.stepFrame(at: now)
            if !state.stateMachine.isAnimating {
                Self.stopFrameTimerLocked(&state)
            }
            return packets
        }

        if !outputs.isEmpty {
            _ = postSyntheticOutputs(outputs)
        }
    }

    // MARK: - 合成 CGEvent 构造与原子验证投递（零未公开私有字段写入）

    static func makeScrollCGEvent(
        for output: SyntheticEventOutput,
        source: CGEventSource?
    ) -> CGEvent? {
        switch output {
        case let .lineScroll(pixelY, pixelX, lineY, lineX, _, flagsRawValue):
            guard let ev = CGEvent(
                scrollWheelEvent2Source: source,
                units: .line,
                wheelCount: 2,
                wheel1: lineY,
                wheel2: lineX,
                wheel3: 0
            ) else {
                return nil
            }
            ev.flags = CGEventFlags(rawValue: flagsRawValue)
            ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
            ev.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(lineY))
            ev.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(lineX))
            ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(pixelY))
            ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(pixelX))
            ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(pixelY) * 0.1)
            ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(pixelX) * 0.1)
            ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
            ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
            ev.setIntegerValueField(.eventSourceUserData, value: ScrollEngineStateMachine.syntheticUserDataMagic)
            return ev

        case let .pixelScroll(pixelY, pixelX, scrollPhaseRaw, momentumPhaseRaw, _, flagsRawValue):
            guard let ev = CGEvent(
                scrollWheelEvent2Source: source,
                units: .pixel,
                wheelCount: 2,
                wheel1: pixelY,
                wheel2: pixelX,
                wheel3: 0
            ) else {
                return nil
            }
            ev.flags = CGEventFlags(rawValue: flagsRawValue)
            ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(pixelY))
            ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(pixelX))
            // 保持 fixedPtDeltaAxis 与 pointDelta 0.1x 比例自洽，兼容旧版 AppKit NSEvent.deltaY
            ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(pixelY) * 0.1)
            ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(pixelX) * 0.1)
            ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(scrollPhaseRaw))
            ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentumPhaseRaw))
            ev.setIntegerValueField(.eventSourceUserData, value: ScrollEngineStateMachine.syntheticUserDataMagic)
            return ev

        case .keyShortcut:
            return nil
        }
    }

    static func makeKeyShortcutPair(
        keyCode: CGKeyCode,
        flagsRawValue: UInt64,
        source: CGEventSource?
    ) -> (down: CGEvent, up: CGEvent)? {
        guard
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return nil
        }
        let flags = CGEventFlags(rawValue: flagsRawValue)
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.setIntegerValueField(.eventSourceUserData, value: ScrollEngineStateMachine.syntheticUserDataMagic)
        keyUp.setIntegerValueField(.eventSourceUserData, value: ScrollEngineStateMachine.syntheticUserDataMagic)
        return (keyDown, keyUp)
    }

    static func makeCGEvent(
        for output: SyntheticEventOutput,
        source: CGEventSource?
    ) -> [CGEvent] {
        switch output {
        case .lineScroll, .pixelScroll:
            if let ev = makeScrollCGEvent(for: output, source: source) {
                return [ev]
            }
            return []
        case let .keyShortcut(keyCode, flagsRawValue):
            if let pair = makeKeyShortcutPair(keyCode: keyCode, flagsRawValue: flagsRawValue, source: source) {
                return [pair.down, pair.up]
            }
            return []
        }
    }

    /// 先全量验证所有输出均可成功构造为 `CGEvent`，再按序投递；任一包构造失败则零副作用返回 `false` 供上层回退放行原包
    static func buildAndPostOutputs(
        _ outputs: [SyntheticEventOutput],
        source: CGEventSource?,
        makeEvents: (SyntheticEventOutput, CGEventSource?) -> [CGEvent] = makeCGEvent,
        postEvent: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }
    ) -> Bool {
        guard !outputs.isEmpty else { return true }
        var constructed: [CGEvent] = []
        constructed.reserveCapacity(outputs.count * 2)

        for output in outputs {
            let events = makeEvents(output, source)
            if events.isEmpty {
                return false
            }
            constructed.append(contentsOf: events)
        }

        for ev in constructed {
            postEvent(ev)
        }
        return true
    }

    @discardableResult
    private func postKeyShortcutIfPossible(keyCode: CGKeyCode, flagsRawValue: UInt64) -> Bool {
        emissionLock.withLock {
            guard let pair = Self.makeKeyShortcutPair(keyCode: keyCode, flagsRawValue: flagsRawValue, source: eventSource) else {
                return false
            }
            pair.down.post(tap: .cgSessionEventTap)
            pair.up.post(tap: .cgSessionEventTap)
            return true
        }
    }

    @discardableResult
    private func postSyntheticOutputs(_ outputs: [SyntheticEventOutput]) -> Bool {
        emissionLock.withLock {
            Self.buildAndPostOutputs(outputs, source: eventSource)
        }
    }

    // MARK: - 遥测记录门控（全分支统一限频，消除高频自由轮对主线程的反向干扰）

    private static func recordTelemetryIfEnabledLocked(
        _ state: inout ProtectedState,
        rawInput: RawScrollEventInput,
        outcome: ScrollEventHandlingOutcome,
        now: Double
    ) -> TelemetryBatch? {
        let activeMode = state.config.mode
        let currentFrontID = state.frontmostBundleID

        switch outcome.classification {
        case .ownSynthetic, .engineDisabled, .passThroughEmpty:
            return nil

        case .passThroughContinuous:
            state.passedThroughCount += 1
            guard state.telemetryEnabled else { return nil }
            return buildRateLimitedTelemetryBatch(
                &state,
                now: now,
                minSampleInterval: 0.080,
                makeSample: {
                    ScrollTelemetrySample(
                        isContinuousPassThrough: true,
                        rawPointDeltaY: rawInput.pointDeltaAxis1,
                        rawPointDeltaX: rawInput.pointDeltaAxis2,
                        emittedPixelsY: Int32(clamping: rawInput.pointDeltaAxis1),
                        emittedPixelsX: Int32(clamping: rawInput.pointDeltaAxis2),
                        ticksPerSecond: 0.0,
                        activeMode: activeMode,
                        frontmostBundleID: currentFrontID,
                        wasExcludedApp: false
                    )
                }
            )

        case .passThroughExcludedApp(let bundleID):
            state.passedThroughCount += 1
            guard state.telemetryEnabled else { return nil }
            return buildRateLimitedTelemetryBatch(
                &state,
                now: now,
                minSampleInterval: 0.040,
                makeSample: {
                    ScrollTelemetrySample(
                        isContinuousPassThrough: false,
                        rawPointDeltaY: rawInput.pointDeltaAxis1,
                        rawPointDeltaX: rawInput.pointDeltaAxis2,
                        emittedPixelsY: Int32(clamping: rawInput.pointDeltaAxis1),
                        emittedPixelsX: Int32(clamping: rawInput.pointDeltaAxis2),
                        ticksPerSecond: 0.0,
                        activeMode: activeMode,
                        frontmostBundleID: bundleID,
                        wasExcludedApp: true
                    )
                }
            )

        case .interceptDiscrete:
            state.interceptedCount += 1
            guard state.telemetryEnabled else { return nil }
            return buildRateLimitedTelemetryBatch(
                &state,
                now: now,
                minSampleInterval: 0.040,
                makeSample: {
                    let displayRawY = rawInput.pointDeltaAxis1 != 0 ? rawInput.pointDeltaAxis1 : rawInput.lineDeltaAxis1
                    let displayRawX = rawInput.pointDeltaAxis2 != 0 ? rawInput.pointDeltaAxis2 : rawInput.lineDeltaAxis2
                    return ScrollTelemetrySample(
                        isContinuousPassThrough: false,
                        rawPointDeltaY: displayRawY,
                        rawPointDeltaX: displayRawX,
                        emittedPixelsY: outcome.scheduledTargetPixelsY,
                        emittedPixelsX: outcome.scheduledTargetPixelsX,
                        ticksPerSecond: outcome.ticksPerSecond,
                        activeMode: activeMode,
                        frontmostBundleID: currentFrontID,
                        wasExcludedApp: false
                    )
                }
            )
        }
    }

    private static func buildRateLimitedTelemetryBatch(
        _ state: inout ProtectedState,
        now: Double,
        minSampleInterval: Double,
        makeSample: () -> ScrollTelemetrySample
    ) -> TelemetryBatch? {
        if (now - state.lastSampleTime) < minSampleInterval {
            if (now - state.lastCountPushTime) < 0.066 {
                return nil
            }
            state.lastCountPushTime = now
            return TelemetryBatch(
                generation: state.telemetryGeneration,
                sample: nil,
                totalIntercepted: state.interceptedCount,
                totalPassedThrough: state.passedThroughCount
            )
        }
        state.lastSampleTime = now
        state.lastCountPushTime = now
        return TelemetryBatch(
            generation: state.telemetryGeneration,
            sample: makeSample(),
            totalIntercepted: state.interceptedCount,
            totalPassedThrough: state.passedThroughCount
        )
    }
}
