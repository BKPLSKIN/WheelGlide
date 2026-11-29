import AppKit
import Combine
import Foundation
import WheelGlideCore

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
    private var workspaceLaunchObserver: (any NSObjectProtocol)?
    private var workspaceTerminateObserver: (any NSObjectProtocol)?
    private var cancellables = Set<AnyCancellable>()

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
        if let obs = distributedShowObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedShowObserver = nil
        }
        if let obs = distributedPromptObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedPromptObserver = nil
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
