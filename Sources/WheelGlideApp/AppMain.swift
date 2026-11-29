import AppKit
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

        // 在创建 AppDelegate 与初始化滚轮引擎之前执行单实例排他锁判定
        switch SingleInstanceCoordinator.acquirePrimaryInstance() {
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
