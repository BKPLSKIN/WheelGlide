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

    /// 单调高精度纳秒时钟（基于 `CLOCK_UPTIME_RAW`）
    @inline(__always)
    public static func monotonicNanoseconds() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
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

    /// 生产回调与单元测试共用的原子事务提交结果
    struct TransactionalScrollStepResult: Equatable, Sendable {
        let shouldSwallowOriginal: Bool
        let postedOutputs: [SyntheticEventOutput]
        let rolledBack: Bool
        let scheduledPixelsY: Int32
        let scheduledPixelsX: Int32
        let droppedPixelsY: Int32
        let droppedPixelsX: Int32
    }

    private static let activeTapCounter = OSAllocatedUnfairLock<Int>(initialState: 0)

    static var hasAnyActiveTap: Bool {
        activeTapCounter.withLock { $0 > 0 }
    }

    private struct ProtectedState {
        var config: WheelGlideConfig
        var activeDeviceKey: String?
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
        var tapLifecycleGeneration: UInt64 = 0
        var installedTapGeneration: UInt64 = 0
        var countedAsActiveTap: Bool = false

        var frameTimer: CFRunLoopTimer?
        var activeTimerRefreshRateHz: Double = 0.0

        var hardwareEpochNs: UInt64 = 0
        var hasHardwareEpoch: Bool = false
        var lastRelativeHardwareSeconds: Double = 0.0

        let traceBuffer = PreallocatedTraceBuffer()
        var traceDeadlineTimer: CFRunLoopTimer?
        var traceFallbackWorkItem: DispatchWorkItem?

        var interceptedCount: Int = 0
        var passedThroughCount: Int = 0
        var lastSampleTime: Double = 0.0
        var lastCountPushTime: Double = 0.0
        var recentTimeoutTimestamps: (Double, Double, Double) = (0, 0, 0)
        var timeoutWriteIdx: Int = 0
    }

    private let runtimeEpochNs: UInt64
    private let lock: OSAllocatedUnfairLock<ProtectedState>
    private let emissionLock = OSAllocatedUnfairLock<Void>(initialState: ())
    private let eventSource: CGEventSource?
    private let onTelemetry: @Sendable (TelemetryBatch) -> Void
    private let onTapNeedsRecreation: @Sendable () -> Void
    private let onTraceCompleted: @Sendable (UInt64, String?) -> Void

    private var workerThread: Thread?
    private let runLoopReadySemaphore = DispatchSemaphore(value: 0)

    init(
        initialConfig: WheelGlideConfig,
        initialActiveDeviceKey: String? = nil,
        initialFrontmostBundleID: String?,
        onTelemetry: @escaping @Sendable (TelemetryBatch) -> Void,
        onTapNeedsRecreation: @escaping @Sendable () -> Void = {},
        onTraceCompleted: @escaping @Sendable (UInt64, String?) -> Void = { _, _ in }
    ) {
        self.runtimeEpochNs = SystemEnvironmentSupport.monotonicNanoseconds()
        let hz = Double(SystemEnvironmentSupport.currentMainDisplayRefreshRateHz())
        let size = SystemEnvironmentSupport.currentMainDisplaySize()
        let state = ProtectedState(
            config: initialConfig.normalized(),
            activeDeviceKey: initialActiveDeviceKey,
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
        self.onTraceCompleted = onTraceCompleted

        let src = CGEventSource(stateID: .privateState)
        src?.userData = ScrollEngineStateMachine.syntheticUserDataMagic
        self.eventSource = src
    }

    deinit {
        shutdown()
    }

    @inline(__always)
    private func engineSeconds(forMonotonicNs nowNs: UInt64) -> Double {
        let deltaNs = nowNs >= runtimeEpochNs ? (nowNs - runtimeEpochNs) : 0
        return Double(deltaNs) * 1e-9
    }

    /// 仅供单元测试观测当前已安装到运行时的配置与状态机
    func inspectCurrentStateForTesting() -> (config: WheelGlideConfig, activeDeviceKey: String?, isAnimating: Bool, wirePhase: WirePhaseState) {
        lock.withLockUnchecked { state in
            (state.config, state.activeDeviceKey, state.stateMachine.isAnimating, state.stateMachine.wirePhase)
        }
    }

    // MARK: - 健康自检

    func isTapHealthy() -> Bool {
        lock.withLockUnchecked { state in
            guard state.isTapEnabled,
                  state.installedTapGeneration == state.tapLifecycleGeneration,
                  let port = state.tapPort
            else {
                return false
            }
            return CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port)
        }
    }

    // MARK: - 预分配双缓冲 512 槽零隐私轨迹录制控制

    var isTraceRecordingActive: Bool {
        lock.withLockUnchecked { $0.traceBuffer.isActive }
    }

    func startTraceRecording(
        durationSeconds: Double,
        deviceHint: TraceDeviceHint?
    ) -> UInt64 {
        let clampedSeconds = min(max(durationSeconds.isFinite ? durationSeconds : 3.0, 0.1), 10.0)
        let durationNs = UInt64((clampedSeconds * 1_000_000_000.0).rounded())
        let nowNs = SystemEnvironmentSupport.monotonicNanoseconds()
        let epochOffset = nowNs >= runtimeEpochNs ? (nowNs - runtimeEpochNs) : 0
        let nowMonoSec = Double(epochOffset) * 1e-9

        let (generation, previousSnapshot) = lock.withLockUnchecked { state -> (UInt64, FrozenTraceSnapshot?) in
            Self.stopTraceTimersLocked(&state)
            let prev = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .manual)

            let sanitizedCfg = TraceSanitizedConfig(from: state.config)
            let displayCtx = TraceDisplayContext(
                viewportWidth: state.primaryViewportSize.width,
                viewportHeight: state.primaryViewportSize.height,
                refreshRateHz: state.primaryRefreshRateHz
            )
            let idleStart = !state.stateMachine.isAnimating && state.stateMachine.phaseLifecycle == .idle
            let currentWire = state.stateMachine.wirePhase

            // 硬件时钟锚点对齐：若已有硬件基准则以当前硬件近似时刻起算，记录 `<=500ms` 内的残留测速种子
            let hwAnchorNs: UInt64 = state.hasHardwareEpoch
                ? (state.hardwareEpochNs &+ UInt64(max(0.0, state.lastRelativeHardwareSeconds * 1_000_000_000.0)))
                : 0
            let warmSeed: ScrollEngineStateMachine.IdleWarmStateSeed? = idleStart
                ? state.stateMachine.exportIdleWarmSeed(
                    atMonotonicSeconds: nowMonoSec,
                    atHardwareSeconds: state.hasHardwareEpoch ? state.lastRelativeHardwareSeconds : nowMonoSec
                )
                : nil

            let gen = state.traceBuffer.begin(
                atMonotonicNs: nowNs,
                epochOffsetNs: epochOffset,
                hardwareAnchorNs: hwAnchorNs,
                hasHardwareAnchor: state.hasHardwareEpoch,
                durationLimitNs: durationNs,
                startedFromIdle: idleStart,
                initialWirePhase: currentWire,
                initialWarmSeed: warmSeed,
                initialConfig: sanitizedCfg,
                initialDisplay: displayCtx,
                deviceHint: deviceHint
            )

            if let tapRL = state.tapRunLoop {
                let fireDate = CFAbsoluteTimeGetCurrent() + clampedSeconds
                if let timer = CFRunLoopTimerCreateWithHandler(
                    kCFAllocatorDefault,
                    fireDate,
                    0,
                    0,
                    0,
                    { [weak self] _ in
                        self?.finalizeTraceIfActive(reason: .duration)
                    }
                ) {
                    CFRunLoopAddTimer(tapRL, timer, .commonModes)
                    state.traceDeadlineTimer = timer
                    CFRunLoopWakeUp(tapRL)
                }
            } else {
                let work = DispatchWorkItem { [weak self] in
                    self?.finalizeTraceIfActive(reason: .duration)
                }
                state.traceFallbackWorkItem = work
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + clampedSeconds,
                    execute: work
                )
            }
            return (gen, prev)
        }

        if let previousSnapshot {
            encodeAndDeliverSnapshotInBackground(previousSnapshot)
        }
        return generation
    }

    func stopTraceRecordingEarly() {
        finalizeTraceIfActive(reason: .manual)
    }

    private func finalizeTraceIfActive(reason: TraceStopReason) {
        let nowNs = SystemEnvironmentSupport.monotonicNanoseconds()
        let snapshot = lock.withLockUnchecked { state -> FrozenTraceSnapshot? in
            Self.stopTraceTimersLocked(&state)
            return state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: reason)
        }
        if let snapshot {
            encodeAndDeliverSnapshotInBackground(snapshot)
        }
    }

    private func encodeAndDeliverSnapshotInBackground(_ snapshot: FrozenTraceSnapshot) {
        let callback = onTraceCompleted
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let recording = snapshot.buildRecording()
            let encoded = try? recording.encodePrettyJSON()
            if let self {
                self.lock.withLockUnchecked { state in
                    state.traceBuffer.recyclePage(snapshot.page)
                }
            }
            callback(snapshot.generation, encoded)
        }
    }

    private static func stopTraceTimersLocked(_ state: inout ProtectedState) {
        if let timer = state.traceDeadlineTimer {
            state.traceDeadlineTimer = nil
            CFRunLoopTimerInvalidate(timer)
        }
        if let work = state.traceFallbackWorkItem {
            state.traceFallbackWorkItem = nil
            work.cancel()
        }
    }

    // MARK: - 配置与上下文热更新（统一调度至专用 tapRunLoop 严格串行保序）

    func updateConfig(_ newConfig: WheelGlideConfig, activeDeviceKey: String? = nil) {
        let sanitized = newConfig.normalized()
        let tapRL = lock.withLockUnchecked { state -> CFRunLoop? in
            if state.tapRunLoop == nil {
                let prevSanitized = TraceSanitizedConfig(from: state.config)
                let nextSanitized = TraceSanitizedConfig(from: sanitized)
                let devChanged = (state.activeDeviceKey != activeDeviceKey)
                let nowExcluded = state.frontmostBundleID.map { !$0.isEmpty && sanitized.excludedBundleIDs.contains($0) } ?? false
                if TraceSanitizedConfig.shouldSealActiveMotion(
                    previous: prevSanitized,
                    updated: nextSanitized,
                    deviceKeyChanged: devChanged,
                    isExcludedFrontmostApp: nowExcluded
                ) {
                    _ = state.stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: false)
                }
                state.config = sanitized
                state.activeDeviceKey = activeDeviceKey
                return nil
            }
            return state.tapRunLoop
        }

        guard let tapRL else { return }
        CFRunLoopPerformBlock(tapRL, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.applyConfigOnTapRunLoop(sanitized, newDeviceKey: activeDeviceKey)
        }
        CFRunLoopWakeUp(tapRL)
    }

    private func applyConfigOnTapRunLoop(_ newConfig: WheelGlideConfig, newDeviceKey: String?) {
        let nowNs = SystemEnvironmentSupport.monotonicNanoseconds()
        let (constructedSealEvents, reinstallGen, frozenTrace) = lock.withLockUnchecked {
            state -> ([CGEvent], UInt64?, FrozenTraceSnapshot?) in
            let prevSideButtons = state.subscribedSideButtons
            let prevSanitized = TraceSanitizedConfig(from: state.config)
            let nextSanitized = TraceSanitizedConfig(from: newConfig)
            let devChanged = (state.activeDeviceKey != newDeviceKey)

            state.config = newConfig
            state.activeDeviceKey = newDeviceKey

            let nowExcluded: Bool
            if let frontID = state.frontmostBundleID, !frontID.isEmpty {
                nowExcluded = newConfig.excludedBundleIDs.contains(frontID)
            } else {
                nowExcluded = false
            }

            let shouldSeal = TraceSanitizedConfig.shouldSealActiveMotion(
                previous: prevSanitized,
                updated: nextSanitized,
                deviceKeyChanged: devChanged,
                isExcludedFrontmostApp: nowExcluded
            )

            if !newConfig.isEnabled || !newConfig.sideButtonsBackForward || nowExcluded {
                state.sideButtonTracker.reset()
            }

            let droppedBeforeY = state.stateMachine.totalDroppedSignedPixelsY
            let droppedBeforeX = state.stateMachine.totalDroppedSignedPixelsX
            var committedPackets: [SyntheticEventOutput] = []
            var sealCGEvents: [CGEvent] = []

            if shouldSeal {
                var candidate = state.stateMachine
                let packets = candidate.cancelAndSealActiveAnimation(emitTwoFingerTap: true)
                if packets.isEmpty {
                    state.stateMachine = candidate
                    Self.stopFrameTimerLocked(&state)
                } else if let built = Self.constructValidatedCGEvents(for: packets, source: self.eventSource) {
                    state.stateMachine = candidate
                    Self.stopFrameTimerLocked(&state)
                    committedPackets = packets
                    sealCGEvents = built
                }
            }

            var snapshot: FrozenTraceSnapshot?
            if state.traceBuffer.isActive {
                if state.traceBuffer.isExpired(at: nowNs) {
                    Self.stopTraceTimersLocked(&state)
                    snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .duration)
                } else {
                    var slot = RawTraceSlotPOD()
                    slot.elapsedNs = state.traceBuffer.elapsedNs(at: nowNs)
                    slot.kindRaw = 4 // configChanged
                    slot.deviceKeyChanged = devChanged ? 1 : 0
                    slot.isExcludedApp = nowExcluded ? 1 : 0
                    slot.configPayload = .from(newConfig)
                    slot.droppedPixelsY = Int32(clamping: state.stateMachine.totalDroppedSignedPixelsY - droppedBeforeY)
                    slot.droppedPixelsX = Int32(clamping: state.stateMachine.totalDroppedSignedPixelsX - droppedBeforeX)
                    slot.setOutputs(committedPackets)
                    if state.traceBuffer.appendSlot(slot) {
                        Self.stopTraceTimersLocked(&state)
                        snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .capacity)
                    }
                }
            }

            let needsReinstall = state.isTapEnabled
                && (state.installedTapGeneration == state.tapLifecycleGeneration)
                && (prevSideButtons != newConfig.sideButtonsBackForward)
            let expectedGen: UInt64? = needsReinstall ? state.tapLifecycleGeneration : nil
            return (sealCGEvents, expectedGen, snapshot)
        }

        if !constructedSealEvents.isEmpty {
            postPreconstructedEvents(constructedSealEvents)
        }
        if let frozenTrace {
            encodeAndDeliverSnapshotInBackground(frozenTrace)
        }

        if let expectedGen = reinstallGen {
            reinstallSideButtonMaskOnTapRunLoop(expectedGeneration: expectedGen)
        }
    }

    func sealActiveGestureIfNeeded() {
        let tapRL = lock.withLockUnchecked { $0.tapRunLoop }
        guard let tapRL else { return }
        CFRunLoopPerformBlock(tapRL, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.performSealOnTapRunLoop(isExcludedApp: false)
        }
        CFRunLoopWakeUp(tapRL)
    }

    private func performSealOnTapRunLoop(isExcludedApp: Bool) {
        let nowNs = SystemEnvironmentSupport.monotonicNanoseconds()
        let (constructedEvents, frozenTrace) = lock.withLockUnchecked {
            state -> ([CGEvent], FrozenTraceSnapshot?) in
            guard state.stateMachine.isAnimating || state.stateMachine.phaseLifecycle != .idle else {
                return ([], nil)
            }
            let droppedBeforeY = state.stateMachine.totalDroppedSignedPixelsY
            let droppedBeforeX = state.stateMachine.totalDroppedSignedPixelsX
            var candidate = state.stateMachine
            let seal = candidate.cancelAndSealActiveAnimation(emitTwoFingerTap: true)

            let builtEvents: [CGEvent]
            let committedOutputs: [SyntheticEventOutput]
            if seal.isEmpty {
                state.stateMachine = candidate
                Self.stopFrameTimerLocked(&state)
                builtEvents = []
                committedOutputs = []
            } else if let built = Self.constructValidatedCGEvents(for: seal, source: self.eventSource) {
                state.stateMachine = candidate
                Self.stopFrameTimerLocked(&state)
                builtEvents = built
                committedOutputs = seal
            } else {
                return ([], nil)
            }

            var snapshot: FrozenTraceSnapshot?
            if state.traceBuffer.isActive {
                if state.traceBuffer.isExpired(at: nowNs) {
                    Self.stopTraceTimersLocked(&state)
                    snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .duration)
                } else {
                    var slot = RawTraceSlotPOD()
                    slot.elapsedNs = state.traceBuffer.elapsedNs(at: nowNs)
                    slot.kindRaw = 3 // sealControl
                    slot.isExcludedApp = isExcludedApp ? 1 : 0
                    slot.droppedPixelsY = Int32(clamping: state.stateMachine.totalDroppedSignedPixelsY - droppedBeforeY)
                    slot.droppedPixelsX = Int32(clamping: state.stateMachine.totalDroppedSignedPixelsX - droppedBeforeX)
                    slot.setOutputs(committedOutputs)
                    if state.traceBuffer.appendSlot(slot) {
                        Self.stopTraceTimersLocked(&state)
                        snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .capacity)
                    }
                }
            }
            return (builtEvents, snapshot)
        }

        if !constructedEvents.isEmpty {
            postPreconstructedEvents(constructedEvents)
        }
        if let frozenTrace {
            encodeAndDeliverSnapshotInBackground(frozenTrace)
        }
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

    /// 前台外部应用切换（修复 P1-4：从任意应用 A 切到应用 B 或自身窗口时均串行封口旧段，防待发首包或残余惯性跨窗口串台）
    func updateFrontmostBundleID(_ bundleID: String?) {
        let tapRL = lock.withLockUnchecked { state -> CFRunLoop? in
            if state.tapRunLoop == nil {
                if state.frontmostBundleID != bundleID {
                    state.frontmostBundleID = bundleID
                    _ = state.stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: false)
                }
                return nil
            }
            return state.tapRunLoop
        }

        guard let tapRL else { return }
        CFRunLoopPerformBlock(tapRL, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            guard let self else { return }
            let changedAndExcluded = self.lock.withLockUnchecked { state -> (changed: Bool, excluded: Bool) in
                let changed = (state.frontmostBundleID != bundleID)
                state.frontmostBundleID = bundleID
                let excluded: Bool
                if let bundleID, !bundleID.isEmpty {
                    excluded = state.config.excludedBundleIDs.contains(bundleID)
                } else {
                    excluded = false
                }
                if changed && excluded {
                    state.sideButtonTracker.reset()
                }
                return (changed, excluded)
            }
            if changedAndExcluded.changed {
                self.performSealOnTapRunLoop(isExcludedApp: changedAndExcluded.excluded)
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

    // MARK: - EventTap 启停控制（代际串行化，绝不跨线程抢发封口包，零鼠标移动订阅）

    func startTap() -> Bool {
        let alreadyHealthy = lock.withLockUnchecked { state -> Bool in
            guard !state.isShuttingDown else { return false }
            if state.isTapEnabled,
               state.installedTapGeneration == state.tapLifecycleGeneration,
               let port = state.tapPort,
               CFMachPortIsValid(port),
               CGEvent.tapIsEnabled(tap: port)
            {
                return true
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

        let (targetGen, includeSideButtons) = lock.withLockUnchecked { state -> (UInt64, Bool) in
            guard !state.isShuttingDown else { return (0, false) }
            state.tapLifecycleGeneration &+= 1
            return (state.tapLifecycleGeneration, state.config.sideButtonsBackForward)
        }
        guard targetGen > 0 else { return false }

        return installNewTapPort(
            on: targetRunLoop,
            includeSideButtons: includeSideButtons,
            expectedGeneration: targetGen
        )
    }

    private func installNewTapPort(
        on targetRunLoop: CFRunLoop,
        includeSideButtons: Bool,
        expectedGeneration: UInt64
    ) -> Bool {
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

        let committed = lock.withLockUnchecked { state -> (accepted: Bool, incrementCounter: Bool) in
            guard !state.isShuttingDown, state.tapLifecycleGeneration == expectedGeneration else {
                return (false, false)
            }
            let inc = !state.countedAsActiveTap
            state.tapPort = port
            state.runLoopSource = source
            state.subscribedSideButtons = includeSideButtons
            state.installedTapGeneration = expectedGeneration
            state.isTapEnabled = true
            state.countedAsActiveTap = true
            return (true, inc)
        }

        guard committed.accepted else {
            CFMachPortInvalidate(port)
            return false
        }

        CFRunLoopAddSource(targetRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        CFRunLoopWakeUp(targetRunLoop)

        if committed.incrementCounter {
            Self.activeTapCounter.withLock { $0 += 1 }
        }
        return true
    }

    private func reinstallSideButtonMaskOnTapRunLoop(expectedGeneration: UInt64) {
        let prep = lock.withLockUnchecked {
            state -> (runLoop: CFRunLoop, oldPort: CFMachPort?, oldSource: CFRunLoopSource?, includeSide: Bool, newGen: UInt64)? in
            guard !state.isShuttingDown,
                  state.isTapEnabled,
                  state.tapLifecycleGeneration == expectedGeneration,
                  let rl = state.tapRunLoop
            else {
                return nil
            }
            state.tapLifecycleGeneration &+= 1
            let nextGen = state.tapLifecycleGeneration
            let oldP = state.tapPort
            let oldS = state.runLoopSource
            state.tapPort = nil
            state.runLoopSource = nil
            state.isTapEnabled = false
            return (rl, oldP, oldS, state.config.sideButtonsBackForward, nextGen)
        }

        guard let prep else { return }

        if let oldPort = prep.oldPort {
            if CFMachPortIsValid(oldPort) {
                CGEvent.tapEnable(tap: oldPort, enable: false)
            }
            if let oldSource = prep.oldSource {
                CFRunLoopRemoveSource(prep.runLoop, oldSource, .commonModes)
            }
            CFMachPortInvalidate(oldPort)
        }

        if !installNewTapPort(
            on: prep.runLoop,
            includeSideButtons: prep.includeSide,
            expectedGeneration: prep.newGen
        ) {
            let dec = lock.withLockUnchecked { state -> Bool in
                if state.countedAsActiveTap {
                    state.countedAsActiveTap = false
                    return true
                }
                return false
            }
            if dec {
                Self.activeTapCounter.withLock { $0 = max(0, $0 - 1) }
            }
            onTapNeedsRecreation()
        }
    }

    func stopTap() {
        // 修复 P0-2：递增代际并标记停用；若 tapRunLoop 存活，100% 由 tapRunLoop 线程自身串行执行封口、投递与拆端口！
        // 即便外部线程等待超时返回，也绝不在外部线程抢发封口包，根除 `Ended` 超车在途 `Began` 的因果倒序！
        let stopPlan = lock.withLockUnchecked {
            state -> (runLoop: CFRunLoop?, portToDisable: CFMachPort?, directPort: CFMachPort?, directSource: CFRunLoopSource?, decCounterNow: Bool) in
            state.tapLifecycleGeneration &+= 1
            state.isTapEnabled = false
            state.sideButtonTracker.reset()

            if let rl = state.tapRunLoop, !state.isShuttingDown {
                return (rl, state.tapPort, nil, nil, false)
            } else {
                let p = state.tapPort
                let s = state.runLoopSource
                let dec = state.countedAsActiveTap
                state.tapPort = nil
                state.runLoopSource = nil
                state.countedAsActiveTap = false
                Self.stopFrameTimerLocked(&state)
                _ = state.stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: false)
                return (nil, p, p, s, dec)
            }
        }

        if let port = stopPlan.portToDisable, CFMachPortIsValid(port) {
            CGEvent.tapEnable(tap: port, enable: false)
        }

        if let targetRL = stopPlan.runLoop {
            if CFRunLoopGetCurrent() === targetRL {
                performTeardownOnTapRunLoop()
            } else {
                let done = DispatchSemaphore(value: 0)
                CFRunLoopPerformBlock(targetRL, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    self?.performTeardownOnTapRunLoop()
                    done.signal()
                }
                CFRunLoopWakeUp(targetRL)
                _ = done.wait(timeout: .now() + .milliseconds(250))
            }
            return
        }

        if let port = stopPlan.directPort {
            if let source = stopPlan.directSource, let rl = stopPlan.runLoop {
                CFRunLoopRemoveSource(rl, source, .commonModes)
            }
            CFMachPortInvalidate(port)
        }
        if stopPlan.decCounterNow {
            Self.activeTapCounter.withLock { $0 = max(0, $0 - 1) }
        }
    }

    private func performTeardownOnTapRunLoop() {
        performSealOnTapRunLoop(isExcludedApp: false)

        let (port, source, runLoop, decCounter) = lock.withLockUnchecked {
            state -> (CFMachPort?, CFRunLoopSource?, CFRunLoop?, Bool) in
            // 若在排队期间已经重新安装了更新代际的活跃端口，则不误拆新端口
            guard !state.isTapEnabled else {
                return (nil, nil, nil, false)
            }
            let p = state.tapPort
            let s = state.runLoopSource
            let rl = state.tapRunLoop
            let dec = state.countedAsActiveTap
            state.tapPort = nil
            state.runLoopSource = nil
            state.countedAsActiveTap = false
            Self.stopFrameTimerLocked(&state)
            return (p, s, rl, dec)
        }

        if let port {
            if CFMachPortIsValid(port) {
                CGEvent.tapEnable(tap: port, enable: false)
            }
            if let source, let runLoop {
                CFRunLoopRemoveSource(runLoop, source, .commonModes)
            }
            CFMachPortInvalidate(port)
        }
        if decCounter {
            Self.activeTapCounter.withLock { $0 = max(0, $0 - 1) }
        }
    }

    func shutdown() {
        finalizeTraceIfActive(reason: .runtimeStopped)
        stopTap()
        let (runLoop, leftoverPort, leftoverSource, decCounter) = lock.withLockUnchecked {
            state -> (CFRunLoop?, CFMachPort?, CFRunLoopSource?, Bool) in
            state.isShuttingDown = true
            state.tapLifecycleGeneration &+= 1
            state.isTapEnabled = false
            Self.stopTraceTimersLocked(&state)
            Self.stopFrameTimerLocked(&state)
            let rl = state.tapRunLoop
            let p = state.tapPort
            let s = state.runLoopSource
            let dec = state.countedAsActiveTap
            state.tapRunLoop = nil
            state.tapPort = nil
            state.runLoopSource = nil
            state.countedAsActiveTap = false
            return (rl, p, s, dec)
        }
        if let leftoverPort {
            if let leftoverSource, let runLoop {
                CFRunLoopRemoveSource(runLoop, leftoverSource, .commonModes)
            }
            CFMachPortInvalidate(leftoverPort)
        }
        if decCounter {
            Self.activeTapCounter.withLock { $0 = max(0, $0 - 1) }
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

    // MARK: - 生产回调与单测共用的唯一原子事务引擎（修复 P0-1：先试算+建表+预构造，全成功才提交状态机与 Trace！）

    static func executeTransactionalScrollStep(
        stateMachine: inout ScrollEngineStateMachine,
        input: RawScrollEventInput,
        config: WheelGlideConfig,
        frontmostBundleID: String?,
        frameRateHz: Double,
        viewportHeight: Double,
        viewportWidth: Double,
        ensureTimer: (_ targetHz: Double) -> Bool,
        stopTimer: () -> Void,
        postOutputs: ([SyntheticEventOutput]) -> Bool
    ) -> (outcome: ScrollEventHandlingOutcome, tx: TransactionalScrollStepResult) {
        let savedMachine = stateMachine
        let dropBeforeY = savedMachine.totalDroppedSignedPixelsY
        let dropBeforeX = savedMachine.totalDroppedSignedPixelsX

        var candidateMachine = savedMachine
        let outcome = candidateMachine.handleScrollEvent(
            input,
            config: config,
            frontmostBundleID: frontmostBundleID,
            frameRateHz: frameRateHz,
            viewportHeight: viewportHeight,
            viewportWidth: viewportWidth
        )

        let timerReady: Bool
        if outcome.needsFrameTimer {
            timerReady = ensureTimer(frameRateHz)
        } else {
            stopTimer()
            timerReady = true
        }

        // 辅助闭包：在从未提交新包的 `savedMachine` 上安全闭合旧打开相位（冷态时必返回 []，绝不捏造孤儿 Ended！）
        func rollbackAndSealPriorOpenPhase() -> TransactionalScrollStepResult {
            stopTimer()
            var rollbackMachine = savedMachine
            let recoverySeal = rollbackMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: true)
            if recoverySeal.isEmpty {
                stateMachine = rollbackMachine
                return TransactionalScrollStepResult(
                    shouldSwallowOriginal: false,
                    postedOutputs: [],
                    rolledBack: true,
                    scheduledPixelsY: 0,
                    scheduledPixelsX: 0,
                    droppedPixelsY: Int32(clamping: rollbackMachine.totalDroppedSignedPixelsY - dropBeforeY),
                    droppedPixelsX: Int32(clamping: rollbackMachine.totalDroppedSignedPixelsX - dropBeforeX)
                )
            }
            if postOutputs(recoverySeal) {
                stateMachine = rollbackMachine
                return TransactionalScrollStepResult(
                    shouldSwallowOriginal: false,
                    postedOutputs: recoverySeal,
                    rolledBack: true,
                    scheduledPixelsY: 0,
                    scheduledPixelsX: 0,
                    droppedPixelsY: Int32(clamping: rollbackMachine.totalDroppedSignedPixelsY - dropBeforeY),
                    droppedPixelsX: Int32(clamping: rollbackMachine.totalDroppedSignedPixelsX - dropBeforeX)
                )
            } else {
                // 连恢复封口都投递失败时保留旧已提交状态机，待下一恢复点补封口
                stateMachine = savedMachine
                return TransactionalScrollStepResult(
                    shouldSwallowOriginal: false,
                    postedOutputs: [],
                    rolledBack: true,
                    scheduledPixelsY: 0,
                    scheduledPixelsX: 0,
                    droppedPixelsY: 0,
                    droppedPixelsX: 0
                )
            }
        }

        if outcome.shouldSwallowOriginal && outcome.needsFrameTimer && !timerReady {
            return (outcome, rollbackAndSealPriorOpenPhase())
        }

        if !outcome.immediateOutputs.isEmpty {
            let posted = postOutputs(outcome.immediateOutputs)
            if !posted {
                if outcome.shouldSwallowOriginal {
                    return (outcome, rollbackAndSealPriorOpenPhase())
                } else {
                    // 抢占透传分支的封口投递失败：保留旧未闭合状态供下次重试，放行原透传事件
                    stateMachine = savedMachine
                    return (
                        outcome,
                        TransactionalScrollStepResult(
                            shouldSwallowOriginal: false,
                            postedOutputs: [],
                            rolledBack: true,
                            scheduledPixelsY: 0,
                            scheduledPixelsX: 0,
                            droppedPixelsY: 0,
                            droppedPixelsX: 0
                        )
                    )
                }
            }
        }

        // 定时器与合成事件全部就绪并投出，正式提交状态机推进结果
        stateMachine = candidateMachine
        return (
            outcome,
            TransactionalScrollStepResult(
                shouldSwallowOriginal: outcome.shouldSwallowOriginal,
                postedOutputs: outcome.immediateOutputs,
                rolledBack: false,
                scheduledPixelsY: outcome.scheduledTargetPixelsY,
                scheduledPixelsX: outcome.scheduledTargetPixelsX,
                droppedPixelsY: Int32(clamping: candidateMachine.totalDroppedSignedPixelsY - dropBeforeY),
                droppedPixelsX: Int32(clamping: candidateMachine.totalDroppedSignedPixelsX - dropBeforeX)
            )
        )
    }

    // MARK: - CGEventTap 实时回调处理（运行于专用 tapRunLoop 线程，直接复用预构造原子事务）

    private func handleEventTapCallback(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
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

        // 3. 代际停用检查：若当前 tap 已被外部请求停止，立即零副作用放行原事件
        let isActiveGen = lock.withLockUnchecked { state in
            state.isTapEnabled && !state.isShuttingDown && (state.installedTapGeneration == state.tapLifecycleGeneration)
        }
        if !isActiveGen {
            return Unmanaged.passUnretained(event)
        }

        // 4. 侧键 Button 4/5 有状态配对处理
        if type == .otherMouseDown || type == .otherMouseUp {
            return handleSideButtonEvent(type: type, event: event)
        }

        guard type == .scrollWheel else {
            return Unmanaged.passUnretained(event)
        }

        // 5. 120Hz 触控板超快筛零分配旁路（录制轨迹开启期间不跳过，完整记录抢占或旁路时序）
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
        if isContinuous != 0 {
            let bypassed = lock.withLockUnchecked { state -> Bool in
                guard state.config.isEnabled else { return true }
                if !state.telemetryEnabled
                    && !state.traceBuffer.isActive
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

        let nowNs = SystemEnvironmentSupport.monotonicNanoseconds()
        let nowSeconds = engineSeconds(forMonotonicNs: nowNs)
        let rawHardwareNs = event.timestamp
        let cursorLocation = event.location
        let src = self.eventSource

        let (swallowOriginal, eventsToPost, postBeforePassThrough, telemetryBatch, frozenTrace) = lock.withLockUnchecked {
            state -> (Bool, [CGEvent], Bool, TelemetryBatch?, FrozenTraceSnapshot?) in
            guard state.isTapEnabled,
                  !state.isShuttingDown,
                  state.installedTapGeneration == state.tapLifecycleGeneration
            else {
                return (false, [], false, nil, nil)
            }

            let hwSeconds: Double?
            if rawHardwareNs > 0 {
                if !state.hasHardwareEpoch {
                    state.hardwareEpochNs = rawHardwareNs
                    state.hasHardwareEpoch = true
                }
                let relNs = rawHardwareNs >= state.hardwareEpochNs
                    ? Double(rawHardwareNs - state.hardwareEpochNs)
                    : 0.0
                let relSec = relNs * 1e-9
                state.lastRelativeHardwareSeconds = relSec
                hwSeconds = relSec
            } else {
                hwSeconds = nil
            }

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
                timestampSeconds: nowSeconds,
                hardwareTimestampSeconds: hwSeconds,
                eventSourceUserData: userData
            )

            let (targetHz, viewportSize) = Self.resolveDisplayMetricsLocked(state, at: cursorLocation)
            var preparedCGEvents: [CGEvent] = []
            var workingMachine = state.stateMachine

            let (outcome, tx) = Self.executeTransactionalScrollStep(
                stateMachine: &workingMachine,
                input: rawInput,
                config: state.config,
                frontmostBundleID: state.frontmostBundleID,
                frameRateHz: targetHz,
                viewportHeight: viewportSize.height,
                viewportWidth: viewportSize.width,
                ensureTimer: { hz in
                    self.ensureFrameTimerRunningLocked(&state, targetHz: hz)
                },
                stopTimer: {
                    Self.stopFrameTimerLocked(&state)
                },
                postOutputs: { outputs in
                    guard let built = Self.constructValidatedCGEvents(for: outputs, source: src) else {
                        return false
                    }
                    preparedCGEvents = built
                    return true
                }
            )
            state.stateMachine = workingMachine

            // 若本次直发了运动包且帧定时器仍在运行，对齐下一帧唤醒时刻至 `now + 1/Hz`，消除旧表在 1ms 后抢醒
            if !tx.rolledBack,
               !tx.postedOutputs.isEmpty,
               let timer = state.frameTimer,
               state.activeTimerRefreshRateHz > 0
            {
                let nextFire = CFAbsoluteTimeGetCurrent() + (1.0 / state.activeTimerRefreshRateHz)
                CFRunLoopTimerSetNextFireDate(timer, nextFire)
            }

            let batch: TelemetryBatch?
            if !tx.rolledBack {
                batch = Self.recordTelemetryIfEnabledLocked(
                    &state,
                    rawInput: rawInput,
                    outcome: outcome,
                    now: nowSeconds
                )
            } else {
                batch = nil
            }

            // 按事务最终真实提交结果落槽（绝不把回滚取消的计划包误记为已投递！）
            var snapshot: FrozenTraceSnapshot?
            if state.traceBuffer.isActive {
                if state.traceBuffer.isExpired(at: nowNs) {
                    Self.stopTraceTimersLocked(&state)
                    snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .duration)
                } else {
                    let (hasHW, hwRelNs) = state.traceBuffer.relativeHardwareNs(for: rawHardwareNs)
                    let isExcludedTarget: Bool
                    if case .passThroughExcludedApp = outcome.classification {
                        isExcludedTarget = true
                    } else if let front = state.frontmostBundleID, !front.isEmpty {
                        isExcludedTarget = state.config.excludedBundleIDs.contains(front)
                    } else {
                        isExcludedTarget = false
                    }

                    var slot = RawTraceSlotPOD()
                    slot.elapsedNs = state.traceBuffer.elapsedNs(at: nowNs)
                    slot.hardwareRelativeNs = hwRelNs
                    slot.hasHardwareTimestamp = hasHW
                    slot.kindRaw = (outcome.classification == .passThroughContinuous) ? 1 : 0
                    slot.isExcludedApp = isExcludedTarget ? 1 : 0
                    slot.swallowedOriginal = tx.shouldSwallowOriginal ? 1 : 0
                    slot.isContinuous = (isContinuous != 0) ? 1 : 0
                    slot.isTablet = (rawInput.tabletDeviceID != 0) ? 1 : 0
                    slot.modifiersMask = TraceModifierBits.pack(rawInput.flagsRawValue)
                    slot.inputScrollPhase = rawInput.scrollPhase
                    slot.inputMomentumPhase = rawInput.momentumPhase
                    slot.pointDeltaY = rawInput.pointDeltaAxis1
                    slot.pointDeltaX = rawInput.pointDeltaAxis2
                    slot.lineDeltaY = rawInput.lineDeltaAxis1
                    slot.lineDeltaX = rawInput.lineDeltaAxis2
                    slot.fixedDeltaY = rawInput.fixedPtDeltaAxis1
                    slot.fixedDeltaX = rawInput.fixedPtDeltaAxis2
                    slot.viewportWidth = viewportSize.width
                    slot.viewportHeight = viewportSize.height
                    slot.refreshRateHz = targetHz
                    if abs(viewportSize.width - state.traceBuffer.initialDisplay.viewportWidth) > 0.5
                        || abs(viewportSize.height - state.traceBuffer.initialDisplay.viewportHeight) > 0.5
                        || abs(targetHz - state.traceBuffer.initialDisplay.refreshRateHz) > 0.5
                    {
                        slot.hasDisplayOverride = 1
                    }
                    slot.scheduledPixelsY = tx.scheduledPixelsY
                    slot.scheduledPixelsX = tx.scheduledPixelsX
                    slot.droppedPixelsY = tx.droppedPixelsY
                    slot.droppedPixelsX = tx.droppedPixelsX
                    slot.setOutputs(tx.postedOutputs)

                    if state.traceBuffer.appendSlot(slot) {
                        Self.stopTraceTimersLocked(&state)
                        snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .capacity)
                    }
                }
            }

            let needsProxyOrder = !tx.shouldSwallowOriginal && !preparedCGEvents.isEmpty
            return (tx.shouldSwallowOriginal, preparedCGEvents, needsProxyOrder, batch, snapshot)
        }

        if !eventsToPost.isEmpty {
            if postBeforePassThrough {
                // 抢占透传或回滚补封口：通过回调 proxy 在放行的原事件之前注入封口包，严格保序！
                emissionLock.withLockUnchecked {
                    for ev in eventsToPost {
                        ev.tapPostEvent(proxy)
                    }
                }
            } else {
                postPreconstructedEvents(eventsToPost)
            }
        }

        if let telemetryBatch {
            onTelemetry(telemetryBatch)
        }
        if let frozenTrace {
            encodeAndDeliverSnapshotInBackground(frozenTrace)
        }

        return swallowOriginal ? nil : Unmanaged.passUnretained(event)
    }

    private func handleTapDisabledEvent(type: CGEventType) {
        let nowNs = SystemEnvironmentSupport.monotonicNanoseconds()
        let now = engineSeconds(forMonotonicNs: nowNs)
        let (port, expectedGen, shouldRecover, constructedSeal, frequentTimeouts, frozenTrace) = lock.withLockUnchecked {
            state -> (CFMachPort?, UInt64, Bool, [CGEvent], Bool, FrozenTraceSnapshot?) in
            let droppedBeforeY = state.stateMachine.totalDroppedSignedPixelsY
            let droppedBeforeX = state.stateMachine.totalDroppedSignedPixelsX
            Self.stopFrameTimerLocked(&state)
            state.sideButtonTracker.reset()

            var candidate = state.stateMachine
            let packets = candidate.cancelAndSealActiveAnimation(emitTwoFingerTap: true)
            var sealEvents: [CGEvent] = []
            var committedPackets: [SyntheticEventOutput] = []

            if packets.isEmpty {
                state.stateMachine = candidate
            } else if let built = Self.constructValidatedCGEvents(for: packets, source: self.eventSource) {
                state.stateMachine = candidate
                sealEvents = built
                committedPackets = packets
            }

            var snapshot: FrozenTraceSnapshot?
            if state.traceBuffer.isActive {
                if state.traceBuffer.isExpired(at: nowNs) {
                    Self.stopTraceTimersLocked(&state)
                    snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .duration)
                } else {
                    var slot = RawTraceSlotPOD()
                    slot.elapsedNs = state.traceBuffer.elapsedNs(at: nowNs)
                    slot.kindRaw = 3 // sealControl
                    slot.droppedPixelsY = Int32(clamping: state.stateMachine.totalDroppedSignedPixelsY - droppedBeforeY)
                    slot.droppedPixelsX = Int32(clamping: state.stateMachine.totalDroppedSignedPixelsX - droppedBeforeX)
                    slot.setOutputs(committedPackets)
                    if state.traceBuffer.appendSlot(slot) {
                        Self.stopTraceTimersLocked(&state)
                        snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .capacity)
                    }
                }
            }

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

            let activeValid = state.isTapEnabled
                && !state.isShuttingDown
                && (state.installedTapGeneration == state.tapLifecycleGeneration)
            return (state.tapPort, state.tapLifecycleGeneration, activeValid, sealEvents, burstTimeout, snapshot)
        }

        if !constructedSeal.isEmpty {
            postPreconstructedEvents(constructedSeal)
        }
        if let frozenTrace {
            encodeAndDeliverSnapshotInBackground(frozenTrace)
        }

        guard shouldRecover else { return }

        let stillSameGen = lock.withLockUnchecked { state in
            state.isTapEnabled && !state.isShuttingDown && state.tapLifecycleGeneration == expectedGen
        }
        guard stillSameGen, let port, !frequentTimeouts, CFMachPortIsValid(port) else {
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

    // MARK: - 高精度帧定时器（先建新定时器成功再替换旧定时器 + 预构造原子帧提交）

    @discardableResult
    private func ensureFrameTimerRunningLocked(_ state: inout ProtectedState, targetHz: Double) -> Bool {
        let clampedHz = ScrollEngineStateMachine.clampRefreshRate(targetHz)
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
        guard let tapRL = state.tapRunLoop else { return false }

        let clampedHz = ScrollEngineStateMachine.clampRefreshRate(targetHz)
        let interval = 1.0 / clampedHz
        let firstFire = CFAbsoluteTimeGetCurrent() + interval

        guard let newTimer = CFRunLoopTimerCreateWithHandler(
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

        Self.stopFrameTimerLocked(&state)
        CFRunLoopTimerSetTolerance(newTimer, 0.00015)
        CFRunLoopAddTimer(tapRL, newTimer, .commonModes)
        state.frameTimer = newTimer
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
        let nowNs = SystemEnvironmentSupport.monotonicNanoseconds()
        let nowSeconds = engineSeconds(forMonotonicNs: nowNs)
        let src = self.eventSource

        let (eventsToPost, frozenTrace) = lock.withLockUnchecked {
            state -> ([CGEvent], FrozenTraceSnapshot?) in
            guard state.isTapEnabled,
                  !state.isShuttingDown,
                  state.installedTapGeneration == state.tapLifecycleGeneration
            else {
                Self.stopFrameTimerLocked(&state)
                return ([], nil)
            }

            let droppedBeforeY = state.stateMachine.totalDroppedSignedPixelsY
            let droppedBeforeX = state.stateMachine.totalDroppedSignedPixelsX
            let hz = state.activeTimerRefreshRateHz > 0 ? state.activeTimerRefreshRateHz : state.primaryRefreshRateHz

            var candidateMachine = state.stateMachine
            let packets = candidateMachine.stepFrame(at: nowSeconds, frameRateHz: hz)

            // 事务预构造校验：若本帧有待发包但 CGEvent 构造失败，保持原状态机与定时器不提交，留待下一帧重试完成封口！
            let constructed: [CGEvent]
            if packets.isEmpty {
                constructed = []
            } else if let built = Self.constructValidatedCGEvents(for: packets, source: src) {
                constructed = built
            } else {
                return ([], nil)
            }

            state.stateMachine = candidateMachine
            if !state.stateMachine.isAnimating {
                Self.stopFrameTimerLocked(&state)
            }

            var snapshot: FrozenTraceSnapshot?
            if state.traceBuffer.isActive {
                if state.traceBuffer.isExpired(at: nowNs) {
                    Self.stopTraceTimersLocked(&state)
                    snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .duration)
                } else {
                    var slot = RawTraceSlotPOD()
                    slot.elapsedNs = state.traceBuffer.elapsedNs(at: nowNs)
                    slot.kindRaw = 2 // timerFrame
                    slot.refreshRateHz = hz
                    if abs(hz - state.traceBuffer.initialDisplay.refreshRateHz) > 0.5 {
                        slot.viewportWidth = state.primaryViewportSize.width
                        slot.viewportHeight = state.primaryViewportSize.height
                        slot.hasDisplayOverride = 1
                    }
                    slot.droppedPixelsY = Int32(clamping: state.stateMachine.totalDroppedSignedPixelsY - droppedBeforeY)
                    slot.droppedPixelsX = Int32(clamping: state.stateMachine.totalDroppedSignedPixelsX - droppedBeforeX)
                    slot.setOutputs(packets)
                    if state.traceBuffer.appendSlot(slot) {
                        Self.stopTraceTimersLocked(&state)
                        snapshot = state.traceBuffer.finishAndSnapshot(atMonotonicNs: nowNs, reason: .capacity)
                    }
                }
            }
            return (constructed, snapshot)
        }

        if !eventsToPost.isEmpty {
            postPreconstructedEvents(eventsToPost)
        }
        if let frozenTrace {
            encodeAndDeliverSnapshotInBackground(frozenTrace)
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

    static func constructValidatedCGEvents(
        for outputs: [SyntheticEventOutput],
        source: CGEventSource?,
        makeEvents: (SyntheticEventOutput, CGEventSource?) -> [CGEvent] = makeCGEvent
    ) -> [CGEvent]? {
        guard !outputs.isEmpty else { return [] }
        var constructed: [CGEvent] = []
        constructed.reserveCapacity(outputs.count * 2)
        for output in outputs {
            let events = makeEvents(output, source)
            if events.isEmpty {
                return nil
            }
            constructed.append(contentsOf: events)
        }
        return constructed
    }

    /// 先全量验证所有输出均可成功构造为 `CGEvent`，再按序投递；任一包构造失败则零副作用返回 `false` 供上层回退放行原包
    static func buildAndPostOutputs(
        _ outputs: [SyntheticEventOutput],
        source: CGEventSource?,
        makeEvents: (SyntheticEventOutput, CGEventSource?) -> [CGEvent] = makeCGEvent,
        postEvent: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }
    ) -> Bool {
        guard let constructed = constructValidatedCGEvents(for: outputs, source: source, makeEvents: makeEvents) else {
            return false
        }
        for ev in constructed {
            postEvent(ev)
        }
        return true
    }

    private func postPreconstructedEvents(_ events: [CGEvent]) {
        guard !events.isEmpty else { return }
        emissionLock.withLockUnchecked {
            for ev in events {
                ev.post(tap: .cgSessionEventTap)
            }
        }
    }

    @discardableResult
    private func postKeyShortcutIfPossible(keyCode: CGKeyCode, flagsRawValue: UInt64) -> Bool {
        emissionLock.withLockUnchecked {
            guard let pair = Self.makeKeyShortcutPair(keyCode: keyCode, flagsRawValue: flagsRawValue, source: eventSource) else {
                return false
            }
            pair.down.post(tap: .cgSessionEventTap)
            pair.up.post(tap: .cgSessionEventTap)
            return true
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
