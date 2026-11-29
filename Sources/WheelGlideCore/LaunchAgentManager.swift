import Darwin
import Foundation

// MARK: - 登录自启状态快照

public struct LaunchAgentStatus: Codable, Equatable, Sendable {
    public var label: String
    public var plistPath: String
    public var targetExecutablePath: String
    public var installedInApplications: Bool
    public var plistExists: Bool
    public var plistMatchesExpected: Bool
    public var isDisabledInLaunchd: Bool
    public var isLoadedInLaunchd: Bool
    public var servicePID: Int32?
    public var isManagedCurrentProcess: Bool

    public init(
        label: String = LaunchAgentManager.serviceLabel,
        plistPath: String = LaunchAgentManager.defaultPlistURL().path,
        targetExecutablePath: String = LaunchAgentManager.canonicalInstalledExecutablePath,
        installedInApplications: Bool = false,
        plistExists: Bool = false,
        plistMatchesExpected: Bool = false,
        isDisabledInLaunchd: Bool = false,
        isLoadedInLaunchd: Bool = false,
        servicePID: Int32? = nil,
        isManagedCurrentProcess: Bool = false
    ) {
        self.label = label
        self.plistPath = plistPath
        self.targetExecutablePath = targetExecutablePath
        self.installedInApplications = installedInApplications
        self.plistExists = plistExists
        self.plistMatchesExpected = plistMatchesExpected
        self.isDisabledInLaunchd = isDisabledInLaunchd
        self.isLoadedInLaunchd = isLoadedInLaunchd
        self.servicePID = servicePID
        self.isManagedCurrentProcess = isManagedCurrentProcess
    }

    /// 用户视角下「登录时自动启动」是否处于开启状态
    public var isEnabled: Bool {
        plistExists && !isDisabledInLaunchd
    }

    public func localizedSummary(chinese: Bool = AppIdentity.prefersChineseLocale) -> String {
        if chinese {
            if isEnabled {
                if isLoadedInLaunchd, let pid = servicePID, pid > 0 {
                    return "已开启（LaunchAgent 托管运行中，PID \(pid)）"
                }
                if isLoadedInLaunchd {
                    return "已开启（LaunchAgent 已注册就绪）"
                }
                return "已开启（下次登录时由 launchd 自动启动）"
            } else {
                if isLoadedInLaunchd && isManagedCurrentProcess {
                    return "已关闭（当前会话保持运行，下次登录不再自启）"
                }
                if plistExists && isDisabledInLaunchd {
                    return "已关闭（launchd 登录项已禁用）"
                }
                return "未开启"
            }
        } else {
            if isEnabled {
                if isLoadedInLaunchd, let pid = servicePID, pid > 0 {
                    return "Enabled (Managed by LaunchAgent, PID \(pid))"
                }
                if isLoadedInLaunchd {
                    return "Enabled (LaunchAgent registered)"
                }
                return "Enabled (Will start at next login)"
            } else {
                if isLoadedInLaunchd && isManagedCurrentProcess {
                    return "Disabled (Active in current session only)"
                }
                if plistExists && isDisabledInLaunchd {
                    return "Disabled in launchd"
                }
                return "Off"
            }
        }
    }

    public var statusSummary: String {
        localizedSummary()
    }

    public func redacted(
        homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> LaunchAgentStatus {
        var copy = self
        copy.plistPath = DiagnosticsRedactor.redactPath(copy.plistPath, homeDirectoryPath: homeDirectoryPath)
        copy.targetExecutablePath = DiagnosticsRedactor.redactPath(copy.targetExecutablePath, homeDirectoryPath: homeDirectoryPath)
        copy.servicePID = nil
        return copy
    }
}

// MARK: - launchctl 执行抽象（便于无副作用单元测试）

public struct LaunchCtlCommandResult: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol LaunchCtlExecuting: Sendable {
    func runLaunchCtl(arguments: [String]) throws -> LaunchCtlCommandResult
}

public struct SystemLaunchCtlExecutor: LaunchCtlExecuting {
    public init() {}

    public func runLaunchCtl(arguments: [String]) throws -> LaunchCtlCommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""
        return LaunchCtlCommandResult(
            exitCode: process.terminationStatus,
            stdout: stdout,
            stderr: stderr
        )
    }
}

// MARK: - LaunchAgent 登录自启管理器

public enum LaunchAgentError: LocalizedError, Equatable, Sendable {
    case conflictingPlistOwner(existingLabel: String)
    case plistWriteFailed(String)
    case plistRemoveFailed(String)
    case launchCtlFailed(subcommand: String, exitCode: Int32, message: String)

    public var errorDescription: String? {
        let zh = AppIdentity.prefersChineseLocale
        switch self {
        case .conflictingPlistOwner(let existingLabel):
            return zh
                ? "LaunchAgent 配置文件已被其他标签占用（\(existingLabel)），已拒绝覆盖。"
                : "LaunchAgent plist is owned by another service (\(existingLabel)); refusing to overwrite."
        case .plistWriteFailed(let detail):
            return zh
                ? "写入登录自启配置失败：\(detail)"
                : "Failed to write LaunchAgent plist: \(detail)"
        case .plistRemoveFailed(let detail):
            return zh
                ? "移除登录自启配置失败：\(detail)"
                : "Failed to remove LaunchAgent plist: \(detail)"
        case let .launchCtlFailed(subcommand, exitCode, message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return zh
                    ? "launchctl \(subcommand) 执行失败（退出码 \(exitCode)）。"
                    : "launchctl \(subcommand) failed (exit code \(exitCode))."
            }
            return zh
                ? "launchctl \(subcommand) 执行失败（退出码 \(exitCode)）：\(trimmed)"
                : "launchctl \(subcommand) failed (exit code \(exitCode)): \(trimmed)"
        }
    }
}

public struct LaunchAgentManager: Sendable {
    public static var serviceLabel: String {
        AppIdentity.currentBundleID
    }
    public static let canonicalInstalledAppPath = "/Applications/\(AppIdentity.appBundleName)"
    public static let canonicalInstalledExecutablePath = "/Applications/\(AppIdentity.appBundleName)/Contents/MacOS/\(AppIdentity.executableName)"

    public let uid: uid_t
    public let label: String
    public let plistURL: URL
    public let applicationsAppURL: URL
    public let fallbackExecutablePath: String?
    public let currentPIDProvider: @Sendable () -> Int32
    public let executor: any LaunchCtlExecuting

    public init(
        uid: uid_t = getuid(),
        label: String = LaunchAgentManager.serviceLabel,
        plistURL: URL? = nil,
        applicationsAppURL: URL = URL(fileURLWithPath: LaunchAgentManager.canonicalInstalledAppPath, isDirectory: true),
        fallbackExecutablePath: String? = Bundle.main.executableURL?.path,
        currentPIDProvider: @escaping @Sendable () -> Int32 = { getpid() },
        executor: any LaunchCtlExecuting = SystemLaunchCtlExecutor()
    ) {
        self.uid = uid
        self.label = label
        self.plistURL = plistURL ?? Self.defaultPlistURL(label: label)
        self.applicationsAppURL = applicationsAppURL
        self.fallbackExecutablePath = fallbackExecutablePath
        self.currentPIDProvider = currentPIDProvider
        self.executor = executor
    }

    public static func defaultPlistURL(label: String = serviceLabel) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist", isDirectory: false)
    }

    public var guiDomain: String {
        "gui/\(uid)"
    }

    public var serviceTarget: String {
        "gui/\(uid)/\(label)"
    }

    public func resolvedTargetExecutablePath() -> String {
        let canonicalExec = applicationsAppURL
            .appendingPathComponent("Contents/MacOS/\(AppIdentity.executableName)", isDirectory: false)
            .path
        if FileManager.default.isExecutableFile(atPath: canonicalExec) {
            return canonicalExec
        }
        if let fallback = fallbackExecutablePath,
           !fallback.isEmpty,
           !fallback.contains("/AppTranslocation/"),
           FileManager.default.isExecutableFile(atPath: fallback)
        {
            return fallback
        }
        return canonicalExec
    }

    public static func expectedPlistDictionary(
        executablePath: String,
        label: String = serviceLabel
    ) -> [String: Any] {
        [
            "Label": label,
            "AssociatedBundleIdentifiers": [label],
            "ProgramArguments": [executablePath],
            "ProcessType": "Interactive",
            "RunAtLoad": true,
            "KeepAlive": [
                "SuccessfulExit": false
            ]
        ]
    }

    // MARK: - 只读查询状态

    public func queryStatus() -> LaunchAgentStatus {
        let canonicalExec = applicationsAppURL
            .appendingPathComponent("Contents/MacOS/\(AppIdentity.executableName)", isDirectory: false)
            .path
        let installedInApps = FileManager.default.isExecutableFile(atPath: canonicalExec)
        let targetExec = resolvedTargetExecutablePath()

        let plistInspection = inspectPlistOnDisk(expectedExecutablePath: targetExec)
        let disabledState = queryDisabledFlag()
        let jobInfo = queryLoadedJobInfo()
        let myPID = currentPIDProvider()
        let isSelfManaged = (jobInfo.isLoaded && jobInfo.pid != nil && jobInfo.pid == myPID)

        return LaunchAgentStatus(
            label: label,
            plistPath: plistURL.path,
            targetExecutablePath: plistInspection.configuredExecutablePath ?? targetExec,
            installedInApplications: installedInApps,
            plistExists: plistInspection.exists && plistInspection.isOwnedByUs && plistInspection.runAtLoad,
            plistMatchesExpected: plistInspection.matchesExpected,
            isDisabledInLaunchd: disabledState,
            isLoadedInLaunchd: jobInfo.isLoaded,
            servicePID: jobInfo.pid,
            isManagedCurrentProcess: isSelfManaged
        )
    }

    // MARK: - 切换登录时自动启动（规避 bootout 自杀陷阱）

    @discardableResult
    public func setEnabled(_ enabled: Bool) throws -> LaunchAgentStatus {
        if enabled {
            return try enableLaunchAtLogin()
        } else {
            return try disableLaunchAtLogin()
        }
    }

    private func enableLaunchAtLogin() throws -> LaunchAgentStatus {
        let targetExec = resolvedTargetExecutablePath()
        let inspectionBefore = inspectPlistOnDisk(expectedExecutablePath: targetExec)

        if inspectionBefore.exists, let existingLabel = inspectionBefore.label, existingLabel != label {
            throw LaunchAgentError.conflictingPlistOwner(existingLabel: existingLabel)
        }

        if !inspectionBefore.matchesExpected {
            try writeCanonicalPlist(executablePath: targetExec)
        }

        let enableRes = try executor.runLaunchCtl(arguments: ["enable", serviceTarget])
        if enableRes.exitCode != 0 {
            throw LaunchAgentError.launchCtlFailed(
                subcommand: "enable",
                exitCode: enableRes.exitCode,
                message: enableRes.stderr.isEmpty ? enableRes.stdout : enableRes.stderr
            )
        }

        let jobInfo = queryLoadedJobInfo()
        let myPID = currentPIDProvider()

        if !jobInfo.isLoaded {
            let bootRes = try executor.runLaunchCtl(arguments: ["bootstrap", guiDomain, plistURL.path])
            if bootRes.exitCode != 0 {
                let recheck = queryLoadedJobInfo()
                if !recheck.isLoaded {
                    throw LaunchAgentError.launchCtlFailed(
                        subcommand: "bootstrap",
                        exitCode: bootRes.exitCode,
                        message: bootRes.stderr.isEmpty ? bootRes.stdout : bootRes.stderr
                    )
                }
            }
        } else if let loadedPID = jobInfo.pid, loadedPID != myPID, !inspectionBefore.matchesExpected {
            _ = try? executor.runLaunchCtl(arguments: ["bootout", serviceTarget])
            let bootRes = try executor.runLaunchCtl(arguments: ["bootstrap", guiDomain, plistURL.path])
            if bootRes.exitCode != 0 {
                let recheck = queryLoadedJobInfo()
                if !recheck.isLoaded {
                    throw LaunchAgentError.launchCtlFailed(
                        subcommand: "bootstrap",
                        exitCode: bootRes.exitCode,
                        message: bootRes.stderr.isEmpty ? bootRes.stdout : bootRes.stderr
                    )
                }
            }
        }

        return queryStatus()
    }

    private func disableLaunchAtLogin() throws -> LaunchAgentStatus {
        let targetExec = resolvedTargetExecutablePath()
        let inspection = inspectPlistOnDisk(expectedExecutablePath: targetExec)
        if inspection.exists, let existingLabel = inspection.label, existingLabel != label {
            throw LaunchAgentError.conflictingPlistOwner(existingLabel: existingLabel)
        }

        let jobBefore = queryLoadedJobInfo()
        let myPID = currentPIDProvider()

        // 1. 持久化禁用覆写（跨重启生效）
        let disableRes = try executor.runLaunchCtl(arguments: ["disable", serviceTarget])
        if disableRes.exitCode != 0 {
            throw LaunchAgentError.launchCtlFailed(
                subcommand: "disable",
                exitCode: disableRes.exitCode,
                message: disableRes.stderr.isEmpty ? disableRes.stdout : disableRes.stderr
            )
        }

        // 2. 移除自有 LaunchAgent plist
        if FileManager.default.fileExists(atPath: plistURL.path) {
            do {
                try FileManager.default.removeItem(at: plistURL)
            } catch {
                throw LaunchAgentError.plistRemoveFailed(error.localizedDescription)
            }
        }

        // 3. 防自杀保护：仅当明确确认托管 PID 存在且不等于当前 GUI 进程 PID 时才执行 bootout
        if jobBefore.isLoaded, let loadedPID = jobBefore.pid, loadedPID != myPID {
            _ = try? executor.runLaunchCtl(arguments: ["bootout", serviceTarget])
        }

        return queryStatus()
    }

    // MARK: - 内部解析辅助

    private struct PlistInspection {
        var exists: Bool = false
        var label: String?
        var isOwnedByUs: Bool = false
        var runAtLoad: Bool = false
        var configuredExecutablePath: String?
        var matchesExpected: Bool = false
    }

    private func inspectPlistOnDisk(expectedExecutablePath: String) -> PlistInspection {
        guard FileManager.default.fileExists(atPath: plistURL.path) else {
            return PlistInspection()
        }
        guard let data = try? Data(contentsOf: plistURL),
              let rawPlist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = rawPlist as? [String: Any]
        else {
            return PlistInspection(exists: true, label: nil, isOwnedByUs: true, runAtLoad: false, matchesExpected: false)
        }

        let foundLabel = dict["Label"] as? String
        let owned = (foundLabel == label)
        let associatedBundles = dict["AssociatedBundleIdentifiers"] as? [String]
        let args = dict["ProgramArguments"] as? [String]
        let execPath = args?.first
        let processType = dict["ProcessType"] as? String
        let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false
        let keepAlive = dict["KeepAlive"] as? [String: Any]
        let successfulExit = keepAlive?["SuccessfulExit"] as? Bool

        let matches = owned
            && associatedBundles == [label]
            && args == [expectedExecutablePath]
            && processType == "Interactive"
            && runAtLoad == true
            && successfulExit == false
            && keepAlive?.count == 1

        return PlistInspection(
            exists: true,
            label: foundLabel,
            isOwnedByUs: owned,
            runAtLoad: runAtLoad,
            configuredExecutablePath: execPath,
            matchesExpected: matches
        )
    }

    private func writeCanonicalPlist(executablePath: String) throws {
        do {
            let parentDir = plistURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            let dict = Self.expectedPlistDictionary(executablePath: executablePath, label: label)
            let data = try PropertyListSerialization.data(
                fromPropertyList: dict,
                format: .xml,
                options: 0
            )
            try data.write(to: plistURL, options: [.atomic])
        } catch {
            throw LaunchAgentError.plistWriteFailed(error.localizedDescription)
        }
    }

    private func queryLoadedJobInfo() -> (isLoaded: Bool, pid: Int32?) {
        guard let res = try? executor.runLaunchCtl(arguments: ["print", serviceTarget]),
              res.exitCode == 0
        else {
            return (false, nil)
        }
        let pid = Self.parsePID(fromLaunchCtlPrint: res.stdout)
        return (true, pid)
    }

    private func queryDisabledFlag() -> Bool {
        guard let res = try? executor.runLaunchCtl(arguments: ["print-disabled", guiDomain]),
              res.exitCode == 0
        else {
            return false
        }
        return Self.parseIsServiceDisabled(serviceLabel: label, fromOutput: res.stdout)
    }

    public static func parsePID(fromLaunchCtlPrint output: String) -> Int32? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("pid = ") {
                let valuePart = line.dropFirst("pid = ".count).trimmingCharacters(in: .whitespaces)
                if let parsed = Int32(valuePart), parsed > 0 {
                    return parsed
                }
            }
        }
        return nil
    }

    public static func parseIsServiceDisabled(serviceLabel: String, fromOutput output: String) -> Bool {
        let quotedKey = "\"\(serviceLabel)\""
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix(quotedKey) else { continue }
            if let arrowRange = line.range(of: "=>") {
                let rhs = line[arrowRange.upperBound...].trimmingCharacters(in: .whitespaces)
                if rhs == "disabled" || rhs == "true" {
                    return true
                }
                if rhs == "enabled" || rhs == "false" {
                    return false
                }
            }
        }
        return false
    }
}
