import CryptoKit
import Darwin
import Foundation

// MARK: - 常驻实例运行时状态快照（供 CLI --diagnose 跨进程零副作用读取）

public struct RuntimeInstanceStatus: Codable, Equatable, Sendable {
    public var pid: Int32
    public var executablePath: String
    public var bundlePath: String
    public var eventTapActive: Bool
    public var accessibilityTrusted: Bool
    public var updatedAtEpochSeconds: Double

    public init(
        pid: Int32,
        executablePath: String,
        bundlePath: String,
        eventTapActive: Bool,
        accessibilityTrusted: Bool,
        updatedAtEpochSeconds: Double = Date().timeIntervalSince1970
    ) {
        self.pid = pid
        self.executablePath = executablePath
        self.bundlePath = bundlePath
        self.eventTapActive = eventTapActive
        self.accessibilityTrusted = accessibilityTrusted
        self.updatedAtEpochSeconds = updatedAtEpochSeconds
    }
}

// MARK: - 单实例文件锁句柄（基于内核 flock + O_CLOEXEC，进程崩溃自动释放）

public final class SingleInstanceLockHandle: @unchecked Sendable {
    public let lockFileDescriptor: Int32
    public let lockURL: URL
    public let statusURL: URL
    private var isReleased = false

    public var isValidLock: Bool {
        lockFileDescriptor >= 0 && !isReleased
    }

    fileprivate init(lockFileDescriptor: Int32, lockURL: URL, statusURL: URL) {
        self.lockFileDescriptor = lockFileDescriptor
        self.lockURL = lockURL
        self.statusURL = statusURL
    }

    public func writeStatus(_ status: RuntimeInstanceStatus) {
        guard isValidLock else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(status) else { return }
        try? data.write(to: statusURL, options: [.atomic])
    }

    public func release() {
        guard !isReleased else { return }
        isReleased = true
        try? FileManager.default.removeItem(at: statusURL)
        if lockFileDescriptor >= 0 {
            _ = flock(lockFileDescriptor, LOCK_UN)
            _ = Darwin.close(lockFileDescriptor)
        }
    }

    deinit {
        release()
    }
}

public enum SingleInstanceAcquireResult {
    case acquired(SingleInstanceLockHandle)
    case alreadyRunning(existingStatus: RuntimeInstanceStatus?)
}

/// 区分「主锁获取成功 / 已有存活实例 / 锁文件 I/O 失败」的三态诊断结果
public enum DetailedSingleInstanceAcquireResult {
    case acquired(SingleInstanceLockHandle)
    case alreadyRunning(existingStatus: RuntimeInstanceStatus?)
    case lockUnavailable(errnoCode: Int32)
}

public enum SingleInstanceCoordinator {
    public static var showSettingsDistributedNotification: Notification.Name {
        Notification.Name("\(AppIdentity.currentBundleID).showSettings")
    }

    public static var promptAccessibilityDistributedNotification: Notification.Name {
        Notification.Name("\(AppIdentity.currentBundleID).promptAccessibility")
    }

    public static func defaultLockURL() -> URL {
        ConfigPersistence.defaultSupportDirectoryURL()
            .appendingPathComponent("instance.lock", isDirectory: false)
    }

    public static func defaultStatusURL() -> URL {
        ConfigPersistence.defaultSupportDirectoryURL()
            .appendingPathComponent("runtime-status.json", isDirectory: false)
    }

    public static func currentExecutableAndBundlePaths() -> (executablePath: String, bundlePath: String) {
        let rawExec = Bundle.main.executableURL?.resolvingSymlinksInPath().path
            ?? CommandLine.arguments.first
            ?? LaunchAgentManager.canonicalInstalledExecutablePath
        let bundleURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let bundlePath: String
        if bundleURL.pathExtension == "app" {
            bundlePath = bundleURL.path
        } else {
            bundlePath = rawExec
        }
        return (rawExec, bundlePath)
    }

    /// 严格三态单实例锁竞争：
    /// 1. 绝不在 `fd < 0` 时伪造 `.acquired` 主实例句柄；
    /// 2. 包含 `5 × 3ms` 有界短重试，消除并发只读探测 `LOCK_SH` 的微秒级瞬态竞争窗口。
    public static func tryAcquirePrimaryInstance(
        lockURL: URL = defaultLockURL(),
        statusURL: URL = defaultStatusURL(),
        pid: Int32 = getpid(),
        allowTemporaryFallback: Bool = false
    ) -> DetailedSingleInstanceAcquireResult {
        switch attemptLockFile(lockURL: lockURL, statusURL: statusURL, pid: pid) {
        case .acquired(let handle):
            return .acquired(handle)
        case .alreadyRunning(let existing):
            return .alreadyRunning(existingStatus: existing)
        case .lockUnavailable(let primaryErrno):
            guard allowTemporaryFallback else {
                return .lockUnavailable(errnoCode: primaryErrno)
            }
            let fallbackLockURL = temporaryFallbackLockURL(for: lockURL)
            let fallbackStatusURL = temporaryFallbackStatusURL(for: lockURL)
            return attemptLockFile(lockURL: fallbackLockURL, statusURL: fallbackStatusURL, pid: pid)
        }
    }

    /// GUI 启动入口调用：原子竞争单实例排他锁（兼容双分支调用方，且保证任意 `.acquired` 均持有真实有效 `fd >= 0` 排他锁）
    public static func acquirePrimaryInstance(
        lockURL: URL = defaultLockURL(),
        statusURL: URL = defaultStatusURL(),
        pid: Int32 = getpid()
    ) -> SingleInstanceAcquireResult {
        switch tryAcquirePrimaryInstance(
            lockURL: lockURL,
            statusURL: statusURL,
            pid: pid,
            allowTemporaryFallback: true
        ) {
        case .acquired(let handle):
            return .acquired(handle)
        case .alreadyRunning(let existing):
            return .alreadyRunning(existingStatus: existing)
        case .lockUnavailable:
            // 若主锁与临时回退锁均彻底不可打开，绝不返回 fd=-1 伪主锁，安全阻断双开 EventTap
            let existing = readStatusFile(at: statusURL) ?? readPIDOnlyFallback(lockURL: lockURL)
            return .alreadyRunning(existingStatus: existing)
        }
    }

    /// CLI `--diagnose` / `--json` 非破坏性探测当前是否有存活的常驻 GUI 实例：
    /// 使用共享读锁 `LOCK_SH | LOCK_NB`（多探针互不阻塞）配合 GUI 端短重试，杜绝抢占排他锁导致 GUI 误退出。
    public static func probeRunningInstance(
        lockURL: URL = defaultLockURL(),
        statusURL: URL = defaultStatusURL()
    ) -> RuntimeInstanceStatus? {
        if let found = probeSingleLockLocation(lockURL: lockURL, statusURL: statusURL) {
            return found
        }
        let fallbackLock = temporaryFallbackLockURL(for: lockURL)
        if FileManager.default.fileExists(atPath: fallbackLock.path) {
            let fallbackStatus = temporaryFallbackStatusURL(for: lockURL)
            return probeSingleLockLocation(lockURL: fallbackLock, statusURL: fallbackStatus)
        }
        return nil
    }

    public static func postShowSettingsNotification() {
        DistributedNotificationCenter.default().postNotificationName(
            showSettingsDistributedNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    public static func postPromptAccessibilityNotification() {
        DistributedNotificationCenter.default().postNotificationName(
            promptAccessibilityDistributedNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    // MARK: - 内部加锁与非破坏性探针实现

    private static func attemptLockFile(
        lockURL: URL,
        statusURL: URL,
        pid: Int32
    ) -> DetailedSingleInstanceAcquireResult {
        let dir = lockURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var writable = true
        var fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        if fd < 0 {
            let savedErrno = errno
            // 若锁文件已存在但为只读权限，退回 O_RDONLY 打开竞争内核 flock（BSD flock 允许在只读 fd 上加 LOCK_EX）
            let roFD = Darwin.open(lockURL.path, O_RDONLY | O_CLOEXEC)
            if roFD >= 0 {
                fd = roFD
                writable = false
            } else {
                return .lockUnavailable(errnoCode: savedErrno)
            }
        }

        // 有界短重试（最多 6 次，间隔 2.5ms）：彻底免疫并发 probeRunningInstance 的微秒级共享读锁窗口
        var locked = false
        for attempt in 0..<6 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                locked = true
                break
            }
            if errno != EWOULDBLOCK && errno != EAGAIN {
                let lockErrno = errno
                _ = Darwin.close(fd)
                return .lockUnavailable(errnoCode: lockErrno)
            }
            if attempt < 5 {
                usleep(2_500)
            }
        }

        guard locked else {
            _ = Darwin.close(fd)
            let existing = readStatusFile(at: statusURL) ?? readPIDOnlyFallback(lockURL: lockURL)
            return .alreadyRunning(existingStatus: existing)
        }

        if writable {
            _ = Darwin.ftruncate(fd, 0)
            _ = Darwin.lseek(fd, 0, SEEK_SET)
            let pidLine = "\(pid)\n"
            pidLine.withCString { ptr in
                _ = Darwin.write(fd, ptr, strlen(ptr))
            }
        }

        let handle = SingleInstanceLockHandle(
            lockFileDescriptor: fd,
            lockURL: lockURL,
            statusURL: statusURL
        )
        return .acquired(handle)
    }

    private static func probeSingleLockLocation(
        lockURL: URL,
        statusURL: URL
    ) -> RuntimeInstanceStatus? {
        guard FileManager.default.fileExists(atPath: lockURL.path) else {
            return nil
        }

        let fd = Darwin.open(lockURL.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            return nil
        }
        defer { _ = Darwin.close(fd) }

        // 使用共享读锁 LOCK_SH 试探：若主实例持有 LOCK_EX，此处必定立即返回 EWOULDBLOCK；
        // 若成功取得 LOCK_SH，说明没有任何主实例持有排他锁（即使磁盘残留旧 status 文件也属陈旧数据），立即解锁返回 nil。
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            return nil
        }

        if let status = readStatusFile(at: statusURL) {
            return status
        }
        return readPIDOnlyFallback(lockURL: lockURL)
    }

    private static func temporaryFallbackLockURL(for primaryLockURL: URL) -> URL {
        let key = fallbackDigestKey(for: primaryLockURL)
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("wheelglide-\(getuid())-\(key).lock", isDirectory: false)
    }

    private static func temporaryFallbackStatusURL(for primaryLockURL: URL) -> URL {
        let key = fallbackDigestKey(for: primaryLockURL)
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("wheelglide-\(getuid())-\(key).status.json", isDirectory: false)
    }

    private static func fallbackDigestKey(for url: URL) -> String {
        let canonical = url.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func readStatusFile(at statusURL: URL) -> RuntimeInstanceStatus? {
        guard let data = try? Data(contentsOf: statusURL) else {
            return nil
        }
        return try? JSONDecoder().decode(RuntimeInstanceStatus.self, from: data)
    }

    private static func readPIDOnlyFallback(lockURL: URL) -> RuntimeInstanceStatus? {
        guard let text = try? String(contentsOf: lockURL, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0
        else {
            return nil
        }
        return RuntimeInstanceStatus(
            pid: pid,
            executablePath: LaunchAgentManager.canonicalInstalledExecutablePath,
            bundlePath: LaunchAgentManager.canonicalInstalledAppPath,
            eventTapActive: false,
            accessibilityTrusted: false
        )
    }
}
