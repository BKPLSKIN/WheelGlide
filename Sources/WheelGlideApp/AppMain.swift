import AppKit
import Darwin
import Foundation
import WheelGlideCore

@main
@MainActor
struct WheelGlideMain {
    static func main() {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let userArgs = filterSystemLaunchArguments(rawArgs)

        if userArgs.contains("--help") || userArgs.contains("-h") {
            printHelp()
            return
        }

        if userArgs.contains("--record-trace") {
            let options = parseTraceCLIOptions(userArgs)
            let exitCode = performTraceRecordingCLI(
                durationSeconds: options.durationSeconds,
                outputPath: options.outputPath
            )
            Foundation.exit(exitCode)
        }

        let includeFullUnredacted = userArgs.contains("--full")

        if userArgs.contains("--json") {
            let allowedJSONFlags: Set<String> = ["--json", "--full", "--diagnose", "--status"]
            let unexpected = userArgs.filter { !allowedJSONFlags.contains($0) }
            if !unexpected.isEmpty {
                failWithUnknownFlags(unexpected)
            }
            let report = ScrollEngineController.collectDiagnostics(redacted: !includeFullUnredacted)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(report),
               let jsonString = String(data: data, encoding: .utf8)
            {
                print(jsonString)
            } else {
                FileHandle.standardError.write(Data(L10n.tr("cli.json_error").utf8))
                Foundation.exit(1)
            }
            return
        }

        if userArgs.contains("--diagnose") || userArgs.contains("--status") {
            let allowedDiagFlags: Set<String> = ["--diagnose", "--status", "--full"]
            let unexpected = userArgs.filter { !allowedDiagFlags.contains($0) }
            if !unexpected.isEmpty {
                failWithUnknownFlags(unexpected)
            }
            let report = ScrollEngineController.collectDiagnostics(redacted: !includeFullUnredacted)
            print(report.formattedSummary(redacted: !includeFullUnredacted))
            return
        }

        let allowedGUIFlags: Set<String> = ["--open-settings", "--prompt-accessibility"]
        let unknownFlags = userArgs.filter { !allowedGUIFlags.contains($0) }
        if !unknownFlags.isEmpty {
            failWithUnknownFlags(unknownFlags)
        }

        let openSettingsOnLaunch = userArgs.contains("--open-settings")
        let promptAccessibilityOnLaunch = userArgs.contains("--prompt-accessibility")

        // 统一使用唯一权威排他锁（禁止回退第二锁位置造成双实例脑裂）
        switch SingleInstanceCoordinator.tryAcquirePrimaryInstance(allowTemporaryFallback: false) {
        case .alreadyRunning:
            let launchedByLaunchd = (ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == LaunchAgentManager.serviceLabel)
            if openSettingsOnLaunch || !launchedByLaunchd {
                SingleInstanceCoordinator.postShowSettingsNotification()
            }
            if promptAccessibilityOnLaunch {
                SingleInstanceCoordinator.postPromptAccessibilityNotification()
            }
            if openSettingsOnLaunch || promptAccessibilityOnLaunch || !launchedByLaunchd {
                let runningApps = NSRunningApplication.runningApplications(
                    withBundleIdentifier: AppIdentity.currentBundleID
                )
                for running in runningApps where running.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    running.activate()
                }
            }
            Foundation.exit(0)

        case .lockUnavailable(let errnoCode):
            FileHandle.standardError.write(Data(L10n.format("cli.lock_error", errnoCode).utf8))
            Foundation.exit(1)

        case .acquired(let lockHandle):
            let app = NSApplication.shared
            // Info.plist 不设 LSUIElement 以便 macOS 应用库（Apps.app）与 Spotlight 正式收录图标；
            // 在 app.run() 之前第一时间切换为 .accessory 确保 100% 后台菜单栏常驻、绝不在 Dock 栏占位。
            app.setActivationPolicy(.accessory)
            AppBrandAssets.configureApplicationIcon(for: app)

            let delegate = AppDelegate(
                openSettingsOnLaunch: openSettingsOnLaunch,
                promptAccessibilityOnLaunch: promptAccessibilityOnLaunch,
                instanceLockHandle: lockHandle
            )
            app.delegate = delegate

            withExtendedLifetime(delegate) {
                app.run()
            }
        }
    }

    // MARK: - CLI 3 秒零隐私排障轨迹录制（权威锁互斥 + IPC 代次校验 + 信号封口退出）

    private struct TraceCLIOptions {
        var durationSeconds: Double = 3.0
        var outputPath: String? = nil
    }

    @MainActor
    private final class TraceSignalAndCompletionState {
        var isCompleted: Bool = false
        var interruptedSignal: Int32? = nil
    }

    private static func parseTraceCLIOptions(_ args: [String]) -> TraceCLIOptions {
        var options = TraceCLIOptions()
        var unknown: [String] = []
        var index = 0

        while index < args.count {
            let arg = args[index]
            if arg == "--record-trace" {
                index += 1
                continue
            }
            if arg == "--duration" {
                guard index + 1 < args.count,
                      let parsed = Double(args[index + 1]),
                      parsed.isFinite,
                      parsed > 0
                else {
                    FileHandle.standardError.write(Data(L10n.format("cli.trace.error_invalid_arg", "--duration").utf8))
                    Foundation.exit(64)
                }
                options.durationSeconds = min(max(parsed, 0.5), 10.0)
                index += 2
                continue
            }
            if arg.hasPrefix("--duration=") {
                let rawVal = String(arg.dropFirst("--duration=".count))
                guard let parsed = Double(rawVal), parsed.isFinite, parsed > 0 else {
                    FileHandle.standardError.write(Data(L10n.format("cli.trace.error_invalid_arg", "--duration").utf8))
                    Foundation.exit(64)
                }
                options.durationSeconds = min(max(parsed, 0.5), 10.0)
                index += 1
                continue
            }
            if arg == "--output" || arg == "-o" {
                guard index + 1 < args.count else {
                    FileHandle.standardError.write(Data(L10n.format("cli.trace.error_invalid_arg", arg).utf8))
                    Foundation.exit(64)
                }
                let path = args[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else {
                    FileHandle.standardError.write(Data(L10n.format("cli.trace.error_invalid_arg", arg).utf8))
                    Foundation.exit(64)
                }
                options.outputPath = path
                index += 2
                continue
            }
            if arg.hasPrefix("--output=") {
                let path = String(arg.dropFirst("--output=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else {
                    FileHandle.standardError.write(Data(L10n.format("cli.trace.error_invalid_arg", "--output").utf8))
                    Foundation.exit(64)
                }
                options.outputPath = path
                index += 1
                continue
            }

            unknown.append(arg)
            index += 1
        }

        if !unknown.isEmpty {
            failWithUnknownFlags(unknown)
        }
        return options
    }

    private static func installMainThreadSignalWatchers(
        into state: TraceSignalAndCompletionState
    ) -> [any DispatchSourceSignal] {
        var sources: [any DispatchSourceSignal] = []
        for sig in [SIGINT, SIGTERM] {
            Darwin.signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    if state.interruptedSignal == nil {
                        state.interruptedSignal = sig
                    }
                }
            }
            source.resume()
            sources.append(source)
        }
        return sources
    }

    private static func cancelSignalWatchers(_ sources: [any DispatchSourceSignal]) {
        for source in sources {
            source.cancel()
        }
    }

    private static func performTraceRecordingCLI(
        durationSeconds: Double,
        outputPath: String?
    ) -> Int32 {
        TraceRecordingIPC.purgeStaleMailboxFiles()
        FileHandle.standardError.write(Data(L10n.format("cli.trace.starting", durationSeconds).utf8))

        let waitState = TraceSignalAndCompletionState()
        let signalSources = installMainThreadSignalWatchers(into: waitState)
        defer {
            cancelSignalWatchers(signalSources)
        }

        switch SingleInstanceCoordinator.tryAcquirePrimaryInstance(allowTemporaryFallback: false) {
        case .lockUnavailable(let errnoCode):
            FileHandle.standardError.write(Data(L10n.format("cli.lock_error", errnoCode).utf8))
            return 1

        case .alreadyRunning:
            // 常驻实例或另一独立录制实例在线：通过 IPC 请求录制（忙时立即得 busy，绝不双开 EventTap）
            let requestID = UUID().uuidString
            let responseURL = TraceRecordingIPC.responseFileURL(for: requestID)
            _ = Darwin.unlink(responseURL.path)
            defer {
                _ = Darwin.unlink(responseURL.path)
            }

            let observer = DistributedNotificationCenter.default().addObserver(
                forName: TraceRecordingIPC.completedNotification,
                object: nil,
                queue: .main
            ) { notification in
                let completedID = notification.userInfo?["requestID"] as? String
                MainActor.assumeIsolated {
                    if completedID == requestID {
                        waitState.isCompleted = true
                    }
                }
            }
            defer {
                DistributedNotificationCenter.default().removeObserver(observer)
            }

            DistributedNotificationCenter.default().postNotificationName(
                TraceRecordingIPC.requestNotification,
                object: nil,
                userInfo: [
                    "requestID": requestID,
                    "durationSeconds": durationSeconds
                ],
                deliverImmediately: true
            )

            let deadline = Date().addingTimeInterval(durationSeconds + 6.0)
            var verifiedEnvelope: TraceRecordingIPC.ResponseEnvelope? = nil

            while Date() < deadline {
                if let sig = waitState.interruptedSignal {
                    return 128 + sig
                }
                if let env = TraceRecordingIPC.readVerifiedResponse(for: requestID) {
                    verifiedEnvelope = env
                    break
                }
                if waitState.isCompleted {
                    verifiedEnvelope = TraceRecordingIPC.readVerifiedResponse(for: requestID)
                    if verifiedEnvelope != nil {
                        break
                    }
                }
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }

            guard let envelope = verifiedEnvelope ?? TraceRecordingIPC.readVerifiedResponse(for: requestID) else {
                FileHandle.standardError.write(Data(L10n.tr("cli.trace.error_timeout").utf8))
                return 1
            }

            switch envelope.status {
            case "ok":
                guard let json = envelope.traceJSON,
                      TraceRecordingIPC.isValidTraceRecordingJSON(json)
                else {
                    FileHandle.standardError.write(Data(L10n.tr("cli.trace.error_timeout").utf8))
                    return 1
                }
                return emitRecordedTrace(json: json, outputPath: outputPath)
            case "busy":
                FileHandle.standardError.write(Data(L10n.tr("cli.trace.error_busy").utf8))
                return 1
            case "untrusted":
                FileHandle.standardError.write(Data(L10n.tr("cli.trace.error_untrusted").utf8))
                return 1
            case "paused":
                FileHandle.standardError.write(Data(L10n.tr("cli.trace.error_paused").utf8))
                return 1
            default:
                FileHandle.standardError.write(Data(L10n.tr("cli.trace.error_timeout").utf8))
                return 1
            }

        case .acquired(let lockHandle):
            // 无常驻实例：在唯一权威锁保护下直接注入内存配置（/dev/null 哨兵零磁盘临时文件落盘）
            var inMemoryConfig = ConfigPersistence.load(
                from: ConfigPersistence.defaultConfigURL(),
                backupCorrupted: false
            )
            inMemoryConfig.isEnabled = true

            let nonPersistingSentinelURL = URL(fileURLWithPath: "/dev/null/in-memory-config.json", isDirectory: false)
            let controller = ScrollEngineController(configURL: nonPersistingSentinelURL, autoStart: false)
            controller.config = inMemoryConfig
            controller.start()

            // 在独立 CLI 占锁录制期间，若有并发 CLI 发来 IPC 录制请求，立即明确回复 busy
            let selfPID = ProcessInfo.processInfo.processIdentifier
            let busyObserver = DistributedNotificationCenter.default().addObserver(
                forName: TraceRecordingIPC.requestNotification,
                object: nil,
                queue: .main
            ) { notification in
                let incomingID = notification.userInfo?["requestID"] as? String
                MainActor.assumeIsolated {
                    guard let incomingID, TraceRecordingIPC.isSafeRequestID(incomingID) else { return }
                    _ = TraceRecordingIPC.writeResponse(
                        .init(requestID: incomingID, responderPID: selfPID, status: "busy", traceJSON: nil),
                        for: incomingID
                    )
                }
            }

            var didCleanup = false
            let cleanupStandalone: () -> Void = {
                guard !didCleanup else { return }
                didCleanup = true
                DistributedNotificationCenter.default().removeObserver(busyObserver)
                controller.shutdown()
                lockHandle.release()
            }
            defer {
                cleanupStandalone()
            }

            guard controller.isAccessibilityTrusted, controller.isTapRunning else {
                FileHandle.standardError.write(Data(L10n.tr("cli.trace.error_untrusted").utf8))
                return 1
            }

            let paths = SingleInstanceCoordinator.currentExecutableAndBundlePaths()
            lockHandle.writeStatus(
                RuntimeInstanceStatus(
                    pid: selfPID,
                    executablePath: paths.executablePath,
                    bundlePath: paths.bundlePath,
                    eventTapActive: true,
                    accessibilityTrusted: true
                )
            )

            controller.startTraceRecording(durationSeconds: durationSeconds)
            let deadline = Date().addingTimeInterval(durationSeconds + 5.0)
            var sawRecordingActive = controller.isRecordingTrace

            while Date() < deadline {
                if let sig = waitState.interruptedSignal {
                    // 收到 SIGINT / SIGTERM：通过 defer 调用 cleanupStandalone() 完成封口与解锁后退出
                    return 128 + sig
                }
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
                if controller.isRecordingTrace {
                    sawRecordingActive = true
                }
                if let json = controller.lastRecordedTraceJSON,
                   !json.isEmpty,
                   !controller.isRecordingTrace
                {
                    guard TraceRecordingIPC.isValidTraceRecordingJSON(json) else {
                        FileHandle.standardError.write(Data(L10n.tr("cli.trace.error_timeout").utf8))
                        return 1
                    }
                    return emitRecordedTrace(json: json, outputPath: outputPath)
                }
                if sawRecordingActive && !controller.isRecordingTrace {
                    // 给后台队列回传编码完成的 JSON 留出短暂主运行循环排空窗口
                    let drainEnd = Date().addingTimeInterval(0.3)
                    while controller.lastRecordedTraceJSON == nil, Date() < drainEnd {
                        if let sig = waitState.interruptedSignal {
                            return 128 + sig
                        }
                        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
                    }
                    break
                }
            }

            if let finalJSON = controller.lastRecordedTraceJSON,
               TraceRecordingIPC.isValidTraceRecordingJSON(finalJSON)
            {
                return emitRecordedTrace(json: finalJSON, outputPath: outputPath)
            } else {
                FileHandle.standardError.write(Data(L10n.tr("cli.trace.error_timeout").utf8))
                return 1
            }
        }
    }

    private static func emitRecordedTrace(json: String, outputPath: String?) -> Int32 {
        if let outputPath {
            let expanded = (outputPath as NSString).expandingTildeInPath
            let fileURL = URL(fileURLWithPath: expanded)
            do {
                let parentDir = fileURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                let normalized = json.hasSuffix("\n") ? json : (json + "\n")
                try Data(normalized.utf8).write(to: fileURL, options: [.atomic])
                FileHandle.standardError.write(Data(L10n.format("cli.trace.saved", outputPath).utf8))
                return 0
            } catch {
                FileHandle.standardError.write(
                    Data(L10n.format("cli.trace.error_write", error.localizedDescription).utf8)
                )
                return 1
            }
        } else {
            print(json)
            return 0
        }
    }

    private static func failWithUnknownFlags(_ flags: [String]) -> Never {
        let joined = flags.joined(separator: ", ")
        let msg = L10n.format("cli.unknown_flags", joined)
        FileHandle.standardError.write(Data(msg.utf8))
        Foundation.exit(64)
    }

    /// 过滤 macOS LaunchServices / AppKit 自动注入的系统级启动参数（如 -psn_* / -NS* / -Apple*）
    private static func filterSystemLaunchArguments(_ args: [String]) -> [String] {
        var filtered: [String] = []
        var skipNextValue = false
        for arg in args {
            if skipNextValue {
                skipNextValue = false
                continue
            }
            if arg.hasPrefix("-psn_") {
                continue
            }
            if arg.hasPrefix("-NS") || arg.hasPrefix("-Apple") {
                skipNextValue = true
                continue
            }
            filtered.append(arg)
        }
        return filtered
    }

    private static func printHelp() {
        let executableName = (CommandLine.arguments.first as NSString?)?.lastPathComponent ?? "WheelGlide"
        print(L10n.format("cli.help_text", executableName))
    }
}
