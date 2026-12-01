import AppKit
import Foundation
import WheelGlideCore

/// 追踪最近活跃的外部前台应用（过滤掉当前应用自身），
/// 确保打开偏好设置窗口后仍能准确「排除上一个前台应用」。
@MainActor
final class ExternalAppTracker: ObservableObject {
    @Published private(set) var lastExternalBundleID: String?
    @Published private(set) var lastExternalAppName: String?

    private nonisolated(unsafe) var workspaceObserver: NSObjectProtocol?

    init() {
        if let frontmost = NSWorkspace.shared.frontmostApplication {
            recordActivatedApp(
                bundleID: frontmost.bundleIdentifier,
                name: frontmost.localizedName
            )
        }

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let runningApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = runningApp?.bundleIdentifier
            let localizedName = runningApp?.localizedName
            MainActor.assumeIsolated {
                self?.recordActivatedApp(bundleID: bundleID, name: localizedName)
            }
        }
    }

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    func isSelfBundleID(_ bundleID: String) -> Bool {
        let currentSelf = AppIdentity.currentBundleID
        if bundleID == currentSelf || bundleID == AppIdentity.defaultBundleID {
            return true
        }
        if let mainBundleID = Bundle.main.bundleIdentifier, bundleID == mainBundleID {
            return true
        }
        return false
    }

    private func recordActivatedApp(bundleID: String?, name: String?) {
        guard let bundleID, !bundleID.isEmpty, !isSelfBundleID(bundleID) else {
            return
        }
        lastExternalBundleID = bundleID
        if let name, !name.isEmpty {
            lastExternalAppName = name
        } else {
            lastExternalAppName = Self.resolveAppName(for: bundleID)
        }
    }

    /// 优先取当前外部活跃应用；若当前前台是本应用自身，则回退至最近一个外部前台应用
    func resolveTargetExternalApp(
        controllerBundleID: String?,
        controllerAppName: String?
    ) -> (bundleID: String, name: String)? {
        if let cid = controllerBundleID, !cid.isEmpty, !isSelfBundleID(cid) {
            let resolvedName = (controllerAppName?.isEmpty == false)
                ? controllerAppName!
                : Self.resolveAppName(for: cid)
            return (cid, resolvedName)
        }
        if let lastID = lastExternalBundleID, !lastID.isEmpty {
            let resolvedName = lastExternalAppName ?? Self.resolveAppName(for: lastID)
            return (lastID, resolvedName)
        }
        return nil
    }

    static func resolveAppName(for bundleID: String) -> String {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            if let bundle = Bundle(url: appURL) {
                if let localizedInfo = bundle.localizedInfoDictionary,
                   let localizedDisplayName = (localizedInfo["CFBundleDisplayName"] as? String)
                    ?? (localizedInfo["CFBundleName"] as? String),
                   !localizedDisplayName.isEmpty
                {
                    return localizedDisplayName
                }
                if let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String),
                   !displayName.isEmpty
                {
                    return displayName
                }
            }
            return appURL.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }

    static func resolveAppIcon(for bundleID: String) -> NSImage? {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 20, height: 20)
        return icon
    }
}

/// 硬件与遥测数据格式化辅助
enum MouseFormatting {
    static func pollingRateHz(for mouse: ConnectedMouseInfo) -> Int? {
        guard let intervalUs = mouse.reportIntervalMicroseconds, intervalUs > 0 else {
            return nil
        }
        return Int((1_000_000.0 / Double(intervalUs)).rounded())
    }

    static func menuSummary(for mouse: ConnectedMouseInfo) -> String {
        if let hz = pollingRateHz(for: mouse) {
            return "\(mouse.productName) (\(hz)Hz)"
        }
        return mouse.productName
    }

    static func vidPidHex(for mouse: ConnectedMouseInfo) -> String {
        mouse.deviceKey
    }

    static func deviceTitle(for mouse: ConnectedMouseInfo) -> String {
        "\(mouse.productName) (\(mouse.deviceKey))"
    }

    static func byteSizeSummary(utf8ByteCount: Int) -> String {
        if utf8ByteCount < 1024 {
            return "\(utf8ByteCount) B"
        }
        let kb = Double(utf8ByteCount) / 1024.0
        return String(format: "%.1f KB", kb)
    }

    static func signedInt(_ value: Int64) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }

    static func signedPixels(_ value: Int32) -> String {
        value > 0 ? "+\(value)px" : "\(value)px"
    }

    static func modeCardTitle(for mode: ScrollMode) -> String {
        L10n.modeTitle(for: mode)
    }

    static func modeCardSubtitle(for mode: ScrollMode) -> String {
        L10n.modeSubtitle(for: mode)
    }
}
