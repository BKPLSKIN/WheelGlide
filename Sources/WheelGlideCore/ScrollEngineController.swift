import AppKit
import Combine
import Foundation

@MainActor
public final class ScrollEngineController: ObservableObject {
    public static let shared = ScrollEngineController(configURL: nil, autoStart: true)

    private static let maxTelemetrySamples: Int = 100

    @Published public var config: WheelGlideConfig {
        didSet {
            let sanitized = config.normalized()
            if sanitized != config {
                config = sanitized
                return
            }
            guard config != oldValue else { return }
            ConfigPersistence.save(config, to: configURL)
            reconcileActiveDeviceProfileAndPushToRuntime()
            if config.isEnabled && !oldValue.isEnabled {
                wantsActiveService = true
            }
            reconcileTapLifecycle()
        }
    }

    @Published public private(set) var isAccessibilityTrusted: Bool
    @Published public private(set) var isTapRunning: Bool = false
    @Published public private(set) var connectedMice: [ConnectedMouseInfo] = []
    @Published public private(set) var conflictingApps: [ConflictingAppInfo] = []
    @Published public private(set) var recentSamples: [ScrollTelemetrySample] = []
    @Published public private(set) var launchAtLoginStatus: LaunchAgentStatus
    @Published public private(set) var launchAtLoginError: String?

    @Published public private(set) var activeDeviceKey: String?
    @Published public private(set) var isMultiMouseAmbiguous: Bool = false
    @Published public private(set) var isRecordingTrace: Bool = false
    @Published public private(set) var lastRecordedTraceJSON: String?

    @Published public var isTelemetryEnabled: Bool = false {
        didSet {
            guard isTelemetryEnabled != oldValue else { return }
            if let snapshot = runtime?.setTelemetryEnabled(isTelemetryEnabled) {
                activeTelemetryGeneration = snapshot.generation
                interceptedEventCount = snapshot.intercepted
                passedThroughEventCount = snapshot.passedThrough
            }
        }
    }

    @Published public private(set) var interceptedEventCount: Int = 0
    @Published public private(set) var passedThroughEventCount: Int = 0
    @Published public private(set) var frontmostAppBundleID: String?
    @Published public private(set) var frontmostAppName: String?

    private struct RegisteredObserver {
        let center: NotificationCenter
        let token: any NSObjectProtocol
    }

    private let configURL: URL
    private let launchAgentManager: LaunchAgentManager
    private var runtime: ScrollEventTapRuntime?
    private var hotplugMonitor: HIDHotplugMonitor?
    private var registeredObservers: [RegisteredObserver] = []
    private var permissionPollTimer: Timer?
    private var tapRetryWorkItem: DispatchWorkItem?
    private var wakeRecoveryWorkItem: DispatchWorkItem?
    private var consecutiveTapFailures: Int = 0
    private var activeTelemetryGeneration: UInt64 = 1
    private var activeTraceGeneration: UInt64 = 0
    private var wantsActiveService: Bool = false
    private var isSleepingOrInactiveSession: Bool = false

    public init(
        configURL: URL? = nil,
        launchAgentManager: LaunchAgentManager? = nil,
        autoStart: Bool = false
    ) {
        let resolvedURL = configURL ?? ConfigPersistence.defaultConfigURL()
        let resolvedLaunchManager = launchAgentManager ?? LaunchAgentManager()
        self.configURL = resolvedURL
        self.launchAgentManager = resolvedLaunchManager

        let loadedConfig = ConfigPersistence.load(from: resolvedURL, backupCorrupted: autoStart)
        let detectedMice = HIDDeviceDetector.connectedExternalMice()
        let initialResolution = ActiveDeviceResolver.resolve(
            config: loadedConfig,
            connectedMice: detectedMice
        )

        self.config = loadedConfig
        self.isAccessibilityTrusted = SystemEnvironmentSupport.isAccessibilityTrusted(prompt: false)
        self.connectedMice = detectedMice
        self.activeDeviceKey = initialResolution.activeDeviceKey
        self.isMultiMouseAmbiguous = initialResolution.isMultiMouseAmbiguous
        self.conflictingApps = ConflictDetector.detectRunningConflicts()
        self.launchAtLoginStatus = resolvedLaunchManager.queryStatus()

        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier != ProcessInfo.processInfo.processIdentifier
        {
            self.frontmostAppBundleID = frontApp.bundleIdentifier
            self.frontmostAppName = frontApp.localizedName
        }

        let initialBundleID = self.frontmostAppBundleID
        let tapRuntime = ScrollEventTapRuntime(
            initialConfig: initialResolution.effectiveConfig,
            initialActiveDeviceKey: initialResolution.activeDeviceKey,
            initialFrontmostBundleID: initialBundleID,
            onTelemetry: { [weak self] batch in
                Task { @MainActor [weak self] in
                    self?.applyTelemetryBatch(batch)
                }
            },
            onTapNeedsRecreation: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleTapInvalidationFromRuntime()
                }
            },
            onTraceCompleted: { [weak self] generation, jsonString in
                Task { @MainActor [weak self] in
                    self?.applyCompletedTrace(generation: generation, jsonString: jsonString)
                }
            }
        )
        self.runtime = tapRuntime

        setupWorkspaceSleepAndDisplayObservers()
        setupHIDHotplugMonitor()

        if autoStart {
            start()
        }
    }

    // MARK: - 公开控制接口

    public func start() {
        wantsActiveService = true
        consecutiveTapFailures = 0
        cancelScheduledTapRetry()
        updateAccessibilityTrustedIfChanged(SystemEnvironmentSupport.isAccessibilityTrusted(prompt: false))
        refreshConflictingApps()
        refreshDisplayMetrics()
        reconcileActiveDeviceProfileAndPushToRuntime()
        reconcileTapLifecycle()
    }

    public func stop() {
        wantsActiveService = false
        consecutiveTapFailures = 0
        stopPermissionPolling()
        cancelScheduledTapRetry()
        wakeRecoveryWorkItem?.cancel()
        wakeRecoveryWorkItem = nil
        runtime?.stopTap()
        setTapRunningIfChanged(false)
    }

    public func shutdown() {
        if isRecordingTrace {
            stopTraceRecordingEarly()
        }
        stop()
        hotplugMonitor?.stop()
        hotplugMonitor = nil
        for item in registeredObservers {
            item.center.removeObserver(item.token)
        }
        registeredObservers.removeAll()
        runtime?.shutdown()
        runtime = nil
    }

    // MARK: - Per-Device 独立配置与预设一键套用接口

    /// 将指定厂牌预设应用至全局默认（`deviceKey == nil`）或指定外接鼠标（`deviceKey == "vvvv:pppp"`）
    public func applyPreset(_ preset: MousePresetDescriptor, forDeviceKey deviceKey: String?) {
        if let rawKey = deviceKey {
            // 非空但格式非法的 deviceKey 直接忽略，绝不误落入全局分支篡改全局配置
            guard let normKey = DeviceKey.normalize(rawKey) else { return }
            var existing = config.deviceProfiles[normKey] ?? DeviceProfileOverride()
            existing.presetID = preset.id
            existing.mode = preset.mode
            existing.speedPreset = preset.speedPreset
            existing.stepSizeMultiplier = preset.stepSizeMultiplier
            existing.invertHorizontalScroll = preset.invertHorizontalScroll
            existing.freeSpinAdaptiveDamping = preset.freeSpinAdaptiveDamping
            existing.preciseLowSpeed = preset.preciseLowSpeed
            existing.fastScrollFlywheel = false
            updateDeviceOverride(existing, forDeviceKey: normKey)
        } else {
            var updated = config
            updated.mode = preset.mode
            updated.speedPreset = preset.speedPreset
            updated.stepSizeMultiplier = preset.stepSizeMultiplier
            updated.invertHorizontalScroll = preset.invertHorizontalScroll
            updated.freeSpinAdaptiveDamping = preset.freeSpinAdaptiveDamping
            updated.preciseLowSpeed = preset.preciseLowSpeed
            updated.fastScrollFlywheel = false
            config = updated
        }
    }

    /// 更新或清除（传 `nil` 或空覆盖）某台外接鼠标的独立参数覆盖
    public func updateDeviceOverride(_ override: DeviceProfileOverride?, forDeviceKey deviceKey: String) {
        guard let normKey = DeviceKey.normalize(deviceKey) else { return }
        var updated = config
        if let clean = override?.normalized(), clean.hasAnyOverride {
            updated.deviceProfiles[normKey] = clean
        } else {
            updated.deviceProfiles.removeValue(forKey: normKey)
        }
        config = updated
    }

    // MARK: - 3 秒零隐私排障轨迹录制接口

    public func startTraceRecording(durationSeconds: Double = 3.0) {
        guard let runtime else { return }
        let clampedDuration = min(max(durationSeconds.isFinite ? durationSeconds : 3.0, 0.1), 10.0)
        let activeHint: TraceDeviceHint?
        if let key = activeDeviceKey,
           let matchedMouse = connectedMice.first(where: { $0.deviceKey == key })
        {
            activeHint = .from(mouse: matchedMouse)
        } else if connectedMice.count == 1, let singleMouse = connectedMice.first {
            activeHint = .from(mouse: singleMouse)
        } else {
            activeHint = nil
        }

        lastRecordedTraceJSON = nil
        isRecordingTrace = true
        activeTraceGeneration = runtime.startTraceRecording(
            durationSeconds: clampedDuration,
            deviceHint: activeHint
        )
    }

    public func stopTraceRecordingEarly() {
        guard isRecordingTrace else { return }
        runtime?.stopTraceRecordingEarly()
    }

    // MARK: - 权限、设备刷新与系统设置联动

    public func requestAccessibilityPermission(prompt: Bool) {
        if prompt {
            let trusted = SystemEnvironmentSupport.isAccessibilityTrusted(prompt: true)
            if trusted {
                updateAccessibilityTrustedIfChanged(true)
                stopPermissionPolling()
                reconcileTapLifecycle()
            } else {
                recheckAccessibilityNow()
                if !isAccessibilityTrusted && wantsActiveService && config.isEnabled {
                    startPermissionPollingIfNeeded()
                }
            }
        } else {
            recheckAccessibilityNow()
        }
    }

    /// 立即双通道重新检测辅助功能权限
    public func recheckAccessibilityNow() {
        let axTrusted = SystemEnvironmentSupport.isAccessibilityTrusted(prompt: false)
        if axTrusted {
            updateAccessibilityTrustedIfChanged(true)
            stopPermissionPolling()
            reconcileTapLifecycle()
            return
        }

        let shouldKeepTapRunning = wantsActiveService && config.isEnabled && !isSleepingOrInactiveSession
        let started = runtime?.startTap() ?? false
        if started {
            updateAccessibilityTrustedIfChanged(true)
            stopPermissionPolling()
            if shouldKeepTapRunning {
                setTapRunningIfChanged(true)
                consecutiveTapFailures = 0
                cancelScheduledTapRetry()
            } else {
                runtime?.stopTap()
                setTapRunningIfChanged(false)
            }
            return
        }

        updateAccessibilityTrustedIfChanged(false)
        cancelScheduledTapRetry()
        runtime?.stopTap()
        setTapRunningIfChanged(false)
        if shouldKeepTapRunning {
            startPermissionPollingIfNeeded()
        }
    }

    /// 仅清除当前应用自身的旧 cdhash TCC 授权记录并重新触发系统授权提示
    public func resetAndRepromptAccessibilityPermission() {
        if config.isEnabled {
            wantsActiveService = true
        }
        cancelScheduledTapRetry()
        runtime?.stopTap()
        setTapRunningIfChanged(false)
        updateAccessibilityTrustedIfChanged(false)

        _ = SystemEnvironmentSupport.resetAccessibilityTCC(
            bundleIdentifier: AppIdentity.currentBundleID
        )

        requestAccessibilityPermission(prompt: true)
        openSystemAccessibilitySettings()
        startPermissionPollingIfNeeded()
    }

    public func openSystemAccessibilitySettings() {
        SystemEnvironmentSupport.openAccessibilitySettings()
        if wantsActiveService {
            startPermissionPollingIfNeeded()
        }
    }

    public func refreshDevices() {
        let updated = HIDDeviceDetector.connectedExternalMice()
        applyConnectedMiceUpdate(updated)
    }

    /// 仅供单元测试注入模拟连接鼠标组合验证归属状态机（不写磁盘）
    func simulateConnectedMiceForTesting(_ simulatedMice: [ConnectedMouseInfo]) {
        applyConnectedMiceUpdate(simulatedMice)
    }

    func inspectRuntimeStateForTesting() -> (config: WheelGlideConfig, activeDeviceKey: String?, isAnimating: Bool, wirePhase: WirePhaseState)? {
        runtime?.inspectCurrentStateForTesting()
    }

    private func applyConnectedMiceUpdate(_ updated: [ConnectedMouseInfo]) {
        let hadMiceBefore = !connectedMice.isEmpty
        connectedMice = updated
        reconcileActiveDeviceProfileAndPushToRuntime()
        if hadMiceBefore && updated.isEmpty {
            runtime?.sealActiveGestureIfNeeded()
        }
    }

    public func refreshConflictingApps() {
        conflictingApps = ConflictDetector.detectRunningConflicts()
    }

    public func refreshLaunchAtLoginStatus() {
        launchAtLoginStatus = launchAgentManager.queryStatus()
    }

    @discardableResult
    public func setLaunchAtLoginEnabled(_ enabled: Bool) -> Bool {
        do {
            let updatedStatus = try launchAgentManager.setEnabled(enabled)
            launchAtLoginStatus = updatedStatus
            launchAtLoginError = nil
            return true
        } catch {
            launchAtLoginStatus = launchAgentManager.queryStatus()
            launchAtLoginError = error.localizedDescription
            return false
        }
    }

    /// 完全恢复出厂默认配置（含清空排除应用与设备覆盖）
    public func resetToDefaults() {
        config = .defaultConfig
    }

    /// 仅恢复滚动手感与速度曲线参数（保留用户已配置的排除应用、侧键偏好与设备独立档案）
    public func resetFeelParametersToDefaults() {
        let defaults = WheelGlideConfig.defaultConfig
        var updated = config
        updated.mode = defaults.mode
        updated.speedPreset = defaults.speedPreset
        updated.stepSizeMultiplier = defaults.stepSizeMultiplier
        updated.preciseLowSpeed = defaults.preciseLowSpeed
        updated.fastScrollFlywheel = defaults.fastScrollFlywheel
        updated.instantReverseStop = defaults.instantReverseStop
        updated.freeSpinAdaptiveDamping = defaults.freeSpinAdaptiveDamping
        config = updated
    }

    public func toggleExcludeApp(bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != AppIdentity.currentBundleID,
              trimmed != AppIdentity.defaultBundleID
        else { return }
        var updated = config
        if updated.excludedBundleIDs.contains(trimmed) {
            updated.excludedBundleIDs.removeAll { $0 == trimmed }
        } else {
            updated.excludedBundleIDs.append(trimmed)
        }
        config = updated
    }

    public func clearTelemetry() {
        recentSamples.removeAll()
        interceptedEventCount = 0
        passedThroughEventCount = 0
        if let newGen = runtime?.resetCounters() {
            activeTelemetryGeneration = newGen
        }
    }

    public nonisolated static func collectDiagnostics(
        configURL: URL? = nil,
        launchAgentManager: LaunchAgentManager? = nil,
        lockURL: URL? = nil,
        statusURL: URL? = nil,
        redacted: Bool = true
    ) -> DiagnosticsReport {
        let resolvedURL = configURL ?? ConfigPersistence.defaultConfigURL()
        let currentConfig = ConfigPersistence.load(from: resolvedURL, backupCorrupted: false)
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let hz = SystemEnvironmentSupport.currentMainDisplayRefreshRateHz()
        let trusted = SystemEnvironmentSupport.isAccessibilityTrusted(prompt: false)
        let naturalScrolling = SystemEnvironmentSupport.isSystemNaturalScrollingEnabled()
        let mice = HIDDeviceDetector.connectedExternalMice()
        let conflicts = ConflictDetector.detectRunningConflicts()

        let resolvedLaunchManager = launchAgentManager ?? LaunchAgentManager()
        let loginStatus = resolvedLaunchManager.queryStatus()
        let paths = SingleInstanceCoordinator.currentExecutableAndBundlePaths()

        let inProcessTap = ScrollEventTapRuntime.hasAnyActiveTap
        let liveInstance = SingleInstanceCoordinator.probeRunningInstance(
            lockURL: lockURL ?? SingleInstanceCoordinator.defaultLockURL(),
            statusURL: statusURL ?? SingleInstanceCoordinator.defaultStatusURL()
        )

        let effectiveTapActive = inProcessTap || (liveInstance?.eventTapActive ?? false)
        let effectiveTrusted = trusted || inProcessTap || (liveInstance?.accessibilityTrusted ?? false)
        let effectiveResidentPID: Int32? = inProcessTap ? getpid() : (liveInstance?.pid ?? loginStatus.servicePID)
        let effectiveBundlePath = liveInstance?.bundlePath ?? paths.bundlePath
        let effectiveExecPath = liveInstance?.executablePath ?? paths.executablePath

        let rawReport = DiagnosticsReport(
            bundleIdentifier: AppIdentity.currentBundleID,
            macOSVersion: osVersion,
            refreshRateHz: hz,
            accessibilityTrusted: effectiveTrusted,
            systemNaturalScrolling: naturalScrolling,
            eventTapActive: effectiveTapActive,
            residentInstancePID: effectiveResidentPID,
            appBundlePath: effectiveBundlePath,
            currentExecutablePath: effectiveExecPath,
            installedInApplications: loginStatus.installedInApplications,
            launchAtLoginStatus: loginStatus,
            connectedExternalMice: mice,
            conflictingApps: conflicts,
            configPath: resolvedURL.path,
            currentConfig: currentConfig
        )
        return redacted ? rawReport.redacted() : rawReport
    }

    // MARK: - 内部生命周期、设备归属对账、权限退避与休眠唤醒协调

    /// 在未写盘内存模式下直接注入初始配置（供独立 CLI 轨迹录制等零磁盘副作用场景使用）
    public func applyInMemoryConfigWithoutSaving(_ memoryConfig: WheelGlideConfig) {
        let sanitized = memoryConfig.normalized()
        let resolution = ActiveDeviceResolver.resolve(config: sanitized, connectedMice: connectedMice)
        activeDeviceKey = resolution.activeDeviceKey
        isMultiMouseAmbiguous = resolution.isMultiMouseAmbiguous
        runtime?.updateConfig(resolution.effectiveConfig, activeDeviceKey: resolution.activeDeviceKey)
    }

    private func reconcileActiveDeviceProfileAndPushToRuntime() {
        let resolution = ActiveDeviceResolver.resolve(
            config: config,
            connectedMice: connectedMice
        )
        if activeDeviceKey != resolution.activeDeviceKey {
            activeDeviceKey = resolution.activeDeviceKey
        }
        if isMultiMouseAmbiguous != resolution.isMultiMouseAmbiguous {
            isMultiMouseAmbiguous = resolution.isMultiMouseAmbiguous
        }
        runtime?.updateConfig(resolution.effectiveConfig, activeDeviceKey: resolution.activeDeviceKey)
    }

    private func applyCompletedTrace(generation: UInt64, jsonString: String?) {
        guard generation >= activeTraceGeneration else { return }
        if let jsonString, !jsonString.isEmpty {
            lastRecordedTraceJSON = jsonString
        }
        if generation == activeTraceGeneration {
            isRecordingTrace = false
        }
    }

    private func updateAccessibilityTrustedIfChanged(_ trusted: Bool) {
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }
    }

    private func setTapRunningIfChanged(_ running: Bool) {
        if isTapRunning != running {
            isTapRunning = running
        }
    }

    private func reconcileTapLifecycle() {
        guard wantsActiveService, config.isEnabled, !isSleepingOrInactiveSession else {
            stopPermissionPolling()
            cancelScheduledTapRetry()
            runtime?.stopTap()
            setTapRunningIfChanged(false)
            return
        }

        let trusted = SystemEnvironmentSupport.isAccessibilityTrusted(prompt: false)
        if !trusted {
            let liveStarted = runtime?.startTap() ?? false
            if liveStarted {
                updateAccessibilityTrustedIfChanged(true)
                setTapRunningIfChanged(true)
                consecutiveTapFailures = 0
                cancelScheduledTapRetry()
                stopPermissionPolling()
                return
            }

            updateAccessibilityTrustedIfChanged(false)
            cancelScheduledTapRetry()
            runtime?.stopTap()
            setTapRunningIfChanged(false)
            startPermissionPollingIfNeeded()
            return
        }

        updateAccessibilityTrustedIfChanged(true)
        stopPermissionPolling()
        let started = runtime?.startTap() ?? false
        setTapRunningIfChanged(started)

        if started {
            consecutiveTapFailures = 0
            cancelScheduledTapRetry()
        } else {
            scheduleBoundedTapRetry()
        }
    }

    private func handleTapInvalidationFromRuntime() {
        runtime?.stopTap()
        setTapRunningIfChanged(false)
        guard wantsActiveService, config.isEnabled, !isSleepingOrInactiveSession else { return }
        scheduleBoundedTapRetry()
    }

    private func scheduleBoundedTapRetry() {
        guard tapRetryWorkItem == nil else { return }
        consecutiveTapFailures = min(consecutiveTapFailures + 1, 6)
        let delaySeconds = min(0.5 * pow(2.0, Double(consecutiveTapFailures - 1)), 5.0)
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tapRetryWorkItem = nil
                self.reconcileTapLifecycle()
            }
        }
        tapRetryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: item)
    }

    private func cancelScheduledTapRetry() {
        tapRetryWorkItem?.cancel()
        tapRetryWorkItem = nil
    }

    private func startPermissionPollingIfNeeded() {
        guard permissionPollTimer == nil else { return }
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let nowTrusted = SystemEnvironmentSupport.isAccessibilityTrusted(prompt: false)
                if nowTrusted {
                    self.updateAccessibilityTrustedIfChanged(true)
                    self.stopPermissionPolling()
                    self.reconcileTapLifecycle()
                    return
                }
                let shouldKeepTapRunning = self.wantsActiveService && self.config.isEnabled && !self.isSleepingOrInactiveSession
                let started = self.runtime?.startTap() ?? false
                if started {
                    self.updateAccessibilityTrustedIfChanged(true)
                    self.stopPermissionPolling()
                    if shouldKeepTapRunning {
                        self.setTapRunningIfChanged(true)
                        self.consecutiveTapFailures = 0
                        self.cancelScheduledTapRetry()
                    } else {
                        self.runtime?.stopTap()
                        self.setTapRunningIfChanged(false)
                    }
                } else {
                    self.updateAccessibilityTrustedIfChanged(false)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionPollTimer = timer
    }

    private func stopPermissionPolling() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
    }

    private func handleSystemWillSleepOrDeactivate() {
        isSleepingOrInactiveSession = true
        wakeRecoveryWorkItem?.cancel()
        wakeRecoveryWorkItem = nil
        cancelScheduledTapRetry()
        runtime?.stopTap()
        setTapRunningIfChanged(false)
    }

    private func handleSystemDidWakeOrActivate() {
        wakeRecoveryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wakeRecoveryWorkItem = nil
                self.isSleepingOrInactiveSession = false
                self.consecutiveTapFailures = 0
                self.refreshDisplayMetrics()
                self.refreshDevices()
                self.refreshConflictingApps()
                self.refreshFrontmostExternalApplication()
                self.runtime?.stopTap()
                self.reconcileTapLifecycle()
            }
        }
        wakeRecoveryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: item)
    }

    private func refreshFrontmostExternalApplication() {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier != selfPID
        {
            frontmostAppBundleID = frontApp.bundleIdentifier
            frontmostAppName = frontApp.localizedName
            runtime?.updateFrontmostBundleID(frontApp.bundleIdentifier)
        }
    }

    private func setupWorkspaceSleepAndDisplayObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        let defaultCenter = NotificationCenter.default
        let selfPID = ProcessInfo.processInfo.processIdentifier

        let appObserver = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            let bundleID = app?.bundleIdentifier
            let localName = app?.localizedName
            MainActor.assumeIsolated {
                guard let self else { return }
                if let pid, pid != selfPID {
                    self.frontmostAppBundleID = bundleID
                    self.frontmostAppName = localName
                    self.runtime?.updateFrontmostBundleID(bundleID)
                } else if pid == selfPID {
                    self.runtime?.updateFrontmostBundleID(nil)
                }
            }
        }
        registeredObservers.append(RegisteredObserver(center: wsCenter, token: appObserver))

        let launchAppObs = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshConflictingApps()
            }
        }
        registeredObservers.append(RegisteredObserver(center: wsCenter, token: launchAppObs))

        let termAppObs = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshConflictingApps()
            }
        }
        registeredObservers.append(RegisteredObserver(center: wsCenter, token: termAppObs))

        let willSleepObs = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemWillSleepOrDeactivate()
            }
        }
        registeredObservers.append(RegisteredObserver(center: wsCenter, token: willSleepObs))

        let didWakeObs = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemDidWakeOrActivate()
            }
        }
        registeredObservers.append(RegisteredObserver(center: wsCenter, token: didWakeObs))

        let sessionResignObs = wsCenter.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemWillSleepOrDeactivate()
            }
        }
        registeredObservers.append(RegisteredObserver(center: wsCenter, token: sessionResignObs))

        let sessionActiveObs = wsCenter.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemDidWakeOrActivate()
            }
        }
        registeredObservers.append(RegisteredObserver(center: wsCenter, token: sessionActiveObs))

        let screenObserver = defaultCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDisplayMetrics()
            }
        }
        registeredObservers.append(RegisteredObserver(center: defaultCenter, token: screenObserver))
    }

    private func setupHIDHotplugMonitor() {
        let monitor = HIDHotplugMonitor { [weak self] in
            self?.refreshDevices()
        }
        monitor.startOnMainRunLoop()
        self.hotplugMonitor = monitor
    }

    private func refreshDisplayMetrics() {
        let snapshots = SystemEnvironmentSupport.collectDisplaySnapshots()
        let primaryScreen = NSScreen.screens.first
        let hz = primaryScreen?.maximumFramesPerSecond ?? SystemEnvironmentSupport.currentMainDisplayRefreshRateHz()
        let size = primaryScreen?.frame.size ?? SystemEnvironmentSupport.currentMainDisplaySize()
        runtime?.updateDisplaySnapshots(snapshots, primaryRefreshRateHz: hz, primaryViewportSize: size)
    }

    private func applyTelemetryBatch(_ batch: ScrollEventTapRuntime.TelemetryBatch) {
        guard isTelemetryEnabled, batch.generation == activeTelemetryGeneration else { return }
        interceptedEventCount = batch.totalIntercepted
        passedThroughEventCount = batch.totalPassedThrough
        if let sample = batch.sample {
            recentSamples.insert(sample, at: 0)
            if recentSamples.count > Self.maxTelemetrySamples {
                recentSamples.removeLast(recentSamples.count - Self.maxTelemetrySamples)
            }
        }
    }
}
