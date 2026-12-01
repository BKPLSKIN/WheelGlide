import AppKit
import Combine
import Darwin
import Foundation
import WheelGlideCore

enum TraceRecordingIPC {
    static let maxEnvelopeBytes: Int = 4 * 1024 * 1024

    static var requestNotification: Notification.Name {
        Notification.Name("\(AppIdentity.currentBundleID).recordTraceRequest")
    }

    static var completedNotification: Notification.Name {
        Notification.Name("\(AppIdentity.currentBundleID).recordTraceCompleted")
    }

    struct ResponseEnvelope: Codable, Sendable {
        var requestID: String
        var responderPID: Int32
        var status: String
        var traceJSON: String?
    }

    static func isSafeRequestID(_ raw: String) -> Bool {
        guard raw.count >= 8, raw.count <= 64 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            let isDigit = (v >= 0x30 && v <= 0x39)
            let isUpperHex = (v >= 0x41 && v <= 0x46)
            let isLowerHex = (v >= 0x61 && v <= 0x66)
            let isHyphen = (v == 0x2D)
            return isDigit || isUpperHex || isLowerHex || isHyphen
        }
    }

    @discardableResult
    static func ensureSecureSupportDirectory() -> URL {
        let supportDir = ConfigPersistence.defaultSupportDirectoryURL()
        try? FileManager.default.createDirectory(
            at: supportDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = Darwin.chmod(supportDir.path, S_IRWXU)
        return supportDir
    }

    static func responseFileURL(for requestID: String) -> URL {
        ensureSecureSupportDirectory()
            .appendingPathComponent("ipc-trace-\(requestID).json", isDirectory: false)
    }

    static func purgeStaleMailboxFiles(olderThanSeconds maxAge: TimeInterval = 60.0) {
        let supportDir = ConfigPersistence.defaultSupportDirectoryURL()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: supportDir,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        ) else {
            return
        }
        let now = Date().timeIntervalSince1970
        for itemURL in entries {
            let name = itemURL.lastPathComponent
            guard name.hasPrefix("ipc-trace-"), name.hasSuffix(".json") else { continue }
            var st = Darwin.stat()
            guard Darwin.lstat(itemURL.path, &st) == 0 else { continue }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                _ = Darwin.unlink(itemURL.path)
                continue
            }
            guard fileType == S_IFREG else { continue }
            let mtime = TimeInterval(st.st_mtimespec.tv_sec)
            if (now - mtime) > maxAge {
                _ = Darwin.unlink(itemURL.path)
            }
        }
    }

    @discardableResult
    static func writeResponse(_ envelope: ResponseEnvelope, for requestID: String) -> Bool {
        guard isSafeRequestID(requestID), envelope.requestID == requestID else {
            return false
        }
        let url = responseFileURL(for: requestID)
        var existingStat = Darwin.stat()
        if Darwin.lstat(url.path, &existingStat) == 0 {
            if (existingStat.st_mode & S_IFMT) == S_IFLNK {
                _ = Darwin.unlink(url.path)
            }
        }

        do {
            let data = try JSONEncoder().encode(envelope)
            guard data.count <= maxEnvelopeBytes else { return false }
            try data.write(to: url, options: [.atomic])
            _ = Darwin.chmod(url.path, S_IRUSR | S_IWUSR)
        } catch {
            return false
        }

        // 仅在响应文件已确认原子落盘成功后才广播完成通知
        DistributedNotificationCenter.default().postNotificationName(
            completedNotification,
            object: nil,
            userInfo: ["requestID": requestID],
            deliverImmediately: true
        )
        return true
    }

    static func readVerifiedResponse(for requestID: String) -> ResponseEnvelope? {
        guard isSafeRequestID(requestID) else { return nil }
        let url = responseFileURL(for: requestID)

        var lstatInfo = Darwin.stat()
        guard Darwin.lstat(url.path, &lstatInfo) == 0,
              (lstatInfo.st_mode & S_IFMT) == S_IFREG,
              lstatInfo.st_uid == getuid(),
              lstatInfo.st_size > 0,
              lstatInfo.st_size <= off_t(maxEnvelopeBytes)
        else {
            return nil
        }

        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        var fstatInfo = Darwin.stat()
        guard Darwin.fstat(fd, &fstatInfo) == 0,
              (fstatInfo.st_mode & S_IFMT) == S_IFREG,
              fstatInfo.st_uid == getuid(),
              fstatInfo.st_size > 0,
              fstatInfo.st_size <= off_t(maxEnvelopeBytes)
        else {
            return nil
        }

        let expectedBytes = Int(fstatInfo.st_size)
        var buffer = Data(count: expectedBytes)
        var totalRead = 0
        let readOK: Bool = buffer.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return false }
            while totalRead < expectedBytes {
                let n = Darwin.read(fd, base.advanced(by: totalRead), expectedBytes - totalRead)
                if n > 0 {
                    totalRead += n
                } else if n == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return totalRead > 0
        }
        guard readOK else { return nil }
        if totalRead < buffer.count {
            buffer.removeSubrange(totalRead..<buffer.count)
        }

        guard let envelope = try? JSONDecoder().decode(ResponseEnvelope.self, from: buffer),
              envelope.requestID == requestID,
              envelope.responderPID > 0
        else {
            return nil
        }
        return envelope
    }

    static func isValidTraceRecordingJSON(_ json: String) -> Bool {
        guard !json.isEmpty,
              let data = json.data(using: .utf8),
              data.count <= maxEnvelopeBytes,
              let recording = try? JSONDecoder().decode(ScrollTraceRecording.self, from: data)
        else {
            return false
        }
        guard recording.format == ScrollTraceRecording.formatIdentifier,
              recording.schemaVersion >= 1,
              ScrollTraceReplayer.scanPrivacyViolations(inJSON: json).isEmpty
        else {
            return false
        }
        return true
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let openSettingsOnLaunch: Bool
    private let promptAccessibilityOnLaunch: Bool
    private let instanceLockHandle: SingleInstanceLockHandle
    private lazy var controller = ScrollEngineController.shared
    private lazy var appTracker = ExternalAppTracker()

    private var statusBarController: StatusBarController?
    private var settingsWindowController: SettingsWindowController?
    private var distributedShowObserver: (any NSObjectProtocol)?
    private var distributedPromptObserver: (any NSObjectProtocol)?
    private var distributedRecordTraceObserver: (any NSObjectProtocol)?
    private var workspaceLaunchObserver: (any NSObjectProtocol)?
    private var workspaceTerminateObserver: (any NSObjectProtocol)?
    private var cancellables = Set<AnyCancellable>()

    private var activeIPCRequestID: String?
    private var activeIPCTraceCancellable: AnyCancellable?
    private var activeIPCTimeoutTask: Task<Void, Never>?

    init(
        openSettingsOnLaunch: Bool,
        promptAccessibilityOnLaunch: Bool = false,
        instanceLockHandle: SingleInstanceLockHandle
    ) {
        self.openSettingsOnLaunch = openSettingsOnLaunch
        self.promptAccessibilityOnLaunch = promptAccessibilityOnLaunch
        self.instanceLockHandle = instanceLockHandle
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppBrandAssets.configureApplicationIcon()
        TraceRecordingIPC.purgeStaleMailboxFiles()

        controller.refreshDevices()
        controller.refreshLaunchAtLoginStatus()
        controller.refreshConflictingApps()

        if controller.config.isEnabled {
            controller.start()
        } else {
            controller.recheckAccessibilityNow()
        }

        let windowController = SettingsWindowController(
            controller: controller,
            appTracker: appTracker
        )
        self.settingsWindowController = windowController

        self.statusBarController = StatusBarController(
            controller: controller,
            appTracker: appTracker,
            onOpenSettings: { [weak windowController] in
                windowController?.showWindowAndActivate()
            }
        )

        bindRuntimeStatusSnapshot()
        observeDistributedRequests()
        observeConflictingAppLifecycle()

        if openSettingsOnLaunch {
            windowController.showWindowAndActivate()
        }

        if promptAccessibilityOnLaunch {
            triggerInteractiveAccessibilityPrompt()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        sender.setActivationPolicy(.accessory)
        settingsWindowController?.showWindowAndActivate()
        if !controller.isAccessibilityTrusted {
            triggerInteractiveAccessibilityPrompt()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let pendingID = activeIPCRequestID {
            finishActiveIPCTraceRequest(
                expectedRequestID: pendingID,
                status: "failed",
                traceJSON: nil
            )
        }
        if let obs = distributedShowObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedShowObserver = nil
        }
        if let obs = distributedPromptObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedPromptObserver = nil
        }
        if let obs = distributedRecordTraceObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedRecordTraceObserver = nil
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let obs = workspaceLaunchObserver {
            wsCenter.removeObserver(obs)
            workspaceLaunchObserver = nil
        }
        if let obs = workspaceTerminateObserver {
            wsCenter.removeObserver(obs)
            workspaceTerminateObserver = nil
        }
        controller.isTelemetryEnabled = false
        controller.shutdown()
        instanceLockHandle.release()
    }

    private func triggerInteractiveAccessibilityPrompt() {
        controller.requestAccessibilityPermission(prompt: true)
        if !controller.isAccessibilityTrusted {
            controller.openSystemAccessibilitySettings()
        }
    }

    private func bindRuntimeStatusSnapshot() {
        publishCurrentRuntimeStatus()

        Publishers.CombineLatest(
            controller.$isTapRunning,
            controller.$isAccessibilityTrusted
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _ in
            self?.publishCurrentRuntimeStatus()
        }
        .store(in: &cancellables)
    }

    private func publishCurrentRuntimeStatus() {
        let paths = SingleInstanceCoordinator.currentExecutableAndBundlePaths()
        let status = RuntimeInstanceStatus(
            pid: ProcessInfo.processInfo.processIdentifier,
            executablePath: paths.executablePath,
            bundlePath: paths.bundlePath,
            eventTapActive: controller.isTapRunning,
            accessibilityTrusted: controller.isAccessibilityTrusted
        )
        instanceLockHandle.writeStatus(status)
    }

    private func observeDistributedRequests() {
        distributedShowObserver = DistributedNotificationCenter.default().addObserver(
            forName: SingleInstanceCoordinator.showSettingsDistributedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.settingsWindowController?.showWindowAndActivate()
            }
        }

        distributedPromptObserver = DistributedNotificationCenter.default().addObserver(
            forName: SingleInstanceCoordinator.promptAccessibilityDistributedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.triggerInteractiveAccessibilityPrompt()
            }
        }

        distributedRecordTraceObserver = DistributedNotificationCenter.default().addObserver(
            forName: TraceRecordingIPC.requestNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let requestID = notification.userInfo?["requestID"] as? String
            let rawDuration: Double? = {
                if let d = notification.userInfo?["durationSeconds"] as? Double {
                    return d
                }
                if let n = notification.userInfo?["durationSeconds"] as? NSNumber {
                    return n.doubleValue
                }
                return nil
            }()
            MainActor.assumeIsolated {
                guard let self, let requestID, TraceRecordingIPC.isSafeRequestID(requestID) else {
                    return
                }
                let duration = min(max((rawDuration?.isFinite == true ? rawDuration! : 3.0), 0.5), 10.0)
                self.handleDistributedTraceRecordingRequest(requestID: requestID, durationSeconds: duration)
            }
        }
    }

    private func handleDistributedTraceRecordingRequest(requestID: String, durationSeconds: Double) {
        let selfPID = ProcessInfo.processInfo.processIdentifier

        // 并发保护：若 UI 或另一条 CLI 请求正在录制，明确拒绝并发覆盖（绝不串录或劫持他人的结果）
        if controller.isRecordingTrace || activeIPCRequestID != nil {
            _ = TraceRecordingIPC.writeResponse(
                .init(requestID: requestID, responderPID: selfPID, status: "busy", traceJSON: nil),
                for: requestID
            )
            return
        }

        controller.recheckAccessibilityNow()
        guard controller.isAccessibilityTrusted else {
            _ = TraceRecordingIPC.writeResponse(
                .init(requestID: requestID, responderPID: selfPID, status: "untrusted", traceJSON: nil),
                for: requestID
            )
            return
        }

        guard controller.config.isEnabled, controller.isTapRunning else {
            _ = TraceRecordingIPC.writeResponse(
                .init(requestID: requestID, responderPID: selfPID, status: "paused", traceJSON: nil),
                for: requestID
            )
            return
        }

        activeIPCRequestID = requestID

        // 绑定本次请求代次：仅消费 startTraceRecording 之后新发布的非空且合法的轨迹 JSON
        activeIPCTraceCancellable = controller.$lastRecordedTraceJSON
            .dropFirst()
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .receive(on: RunLoop.main)
            .sink { [weak self] newJSON in
                guard let self else { return }
                if TraceRecordingIPC.isValidTraceRecordingJSON(newJSON) {
                    self.finishActiveIPCTraceRequest(
                        expectedRequestID: requestID,
                        status: "ok",
                        traceJSON: newJSON
                    )
                } else {
                    self.finishActiveIPCTraceRequest(
                        expectedRequestID: requestID,
                        status: "failed",
                        traceJSON: nil
                    )
                }
            }

        controller.startTraceRecording(durationSeconds: durationSeconds)

        guard controller.isRecordingTrace else {
            // 若底层因极端瞬态未进入录制态且尚未回调结果，立即报告失败并释放互斥锁
            if activeIPCRequestID == requestID {
                finishActiveIPCTraceRequest(
                    expectedRequestID: requestID,
                    status: "failed",
                    traceJSON: nil
                )
            }
            return
        }

        let deadline = Date().addingTimeInterval(durationSeconds + 4.0)
        activeIPCTimeoutTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.activeIPCRequestID == requestID, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(80))
                if !self.controller.isRecordingTrace {
                    // 给后台编码回跳主线程留出短暂窗口
                    try? await Task.sleep(for: .milliseconds(250))
                    break
                }
            }
            guard !Task.isCancelled, let self, self.activeIPCRequestID == requestID else { return }
            if let finalJSON = self.controller.lastRecordedTraceJSON,
               TraceRecordingIPC.isValidTraceRecordingJSON(finalJSON)
            {
                self.finishActiveIPCTraceRequest(
                    expectedRequestID: requestID,
                    status: "ok",
                    traceJSON: finalJSON
                )
            } else {
                self.finishActiveIPCTraceRequest(
                    expectedRequestID: requestID,
                    status: "failed",
                    traceJSON: nil
                )
            }
        }
    }

    private func finishActiveIPCTraceRequest(
        expectedRequestID: String,
        status: String,
        traceJSON: String?
    ) {
        guard activeIPCRequestID == expectedRequestID else { return }
        activeIPCRequestID = nil
        activeIPCTraceCancellable?.cancel()
        activeIPCTraceCancellable = nil
        activeIPCTimeoutTask?.cancel()
        activeIPCTimeoutTask = nil

        _ = TraceRecordingIPC.writeResponse(
            .init(
                requestID: expectedRequestID,
                responderPID: ProcessInfo.processInfo.processIdentifier,
                status: status,
                traceJSON: traceJSON
            ),
            for: expectedRequestID
        )
    }

    private func observeConflictingAppLifecycle() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceLaunchObserver = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.controller.refreshConflictingApps()
            }
        }
        workspaceTerminateObserver = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.controller.refreshConflictingApps()
            }
        }
    }
}
