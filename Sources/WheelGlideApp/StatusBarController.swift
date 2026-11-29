import AppKit
import Combine
import Foundation
import WheelGlideCore

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let controller: ScrollEngineController
    private let appTracker: ExternalAppTracker
    private let onOpenSettings: () -> Void

    private let statusItem: NSStatusItem
    private let statusMenu = NSMenu()
    private var cancellables = Set<AnyCancellable>()

    init(
        controller: ScrollEngineController,
        appTracker: ExternalAppTracker,
        onOpenSettings: @escaping () -> Void
    ) {
        self.controller = controller
        self.appTracker = appTracker
        self.onOpenSettings = onOpenSettings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        statusMenu.delegate = self
        statusMenu.autoenablesItems = false
        statusItem.menu = statusMenu

        observeControllerState()
        updateStatusBarAppearance()
        rebuildMenu()
    }

    private func observeControllerState() {
        Publishers.CombineLatest4(
            controller.$config,
            controller.$isAccessibilityTrusted,
            controller.$isTapRunning,
            controller.$connectedMice
        )
        .combineLatest(controller.$launchAtLoginStatus, controller.$conflictingApps)
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            self?.updateStatusBarAppearance()
        }
        .store(in: &cancellables)
    }

    private func updateStatusBarAppearance() {
        guard let button = statusItem.button else { return }

        let isEnabled = controller.config.isEnabled
        let isTrusted = controller.isAccessibilityTrusted
        let isTapRunning = controller.isTapRunning

        if isEnabled && isTrusted && isTapRunning {
            let asset = AppBrandAssets.statusBarIcon(
                for: .active,
                accessibilityDescription: L10n.tr("menubar.a11y.active")
            )
            button.image = asset.image
            button.imagePosition = .imageOnly
            button.title = ""
            button.appearsDisabled = false
            button.alphaValue = 1.0
            button.toolTip = L10n.format(
                "menubar.tooltip.active",
                MouseFormatting.modeCardTitle(for: controller.config.mode)
            )
        } else if isEnabled && isTrusted && !isTapRunning {
            let asset = AppBrandAssets.statusBarIcon(
                for: .active,
                accessibilityDescription: L10n.tr("menubar.a11y.recovering")
            )
            button.image = asset.image
            button.imagePosition = .imageLeading
            button.title = "…"
            button.appearsDisabled = false
            button.alphaValue = 1.0
            button.toolTip = L10n.tr("menubar.tooltip.recovering")
        } else if isEnabled && !isTrusted {
            let asset = AppBrandAssets.statusBarIcon(
                for: .warning,
                accessibilityDescription: L10n.tr("menubar.a11y.warning")
            )
            button.image = asset.image
            if asset.isCustomAsset {
                button.imagePosition = .imageOnly
                button.title = ""
            } else {
                button.imagePosition = .imageLeading
                button.title = "!"
            }
            button.appearsDisabled = false
            button.alphaValue = 1.0
            button.toolTip = L10n.tr("menubar.tooltip.warning")
        } else {
            let asset = AppBrandAssets.statusBarIcon(
                for: .paused,
                accessibilityDescription: L10n.tr("menubar.a11y.paused")
            )
            button.image = asset.image
            button.imagePosition = .imageOnly
            button.title = ""
            button.appearsDisabled = false
            button.alphaValue = 0.65
            button.toolTip = L10n.tr("menubar.tooltip.paused")
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        controller.recheckAccessibilityNow()
        controller.refreshLaunchAtLoginStatus()
        controller.refreshConflictingApps()
        updateStatusBarAppearance()
        rebuildMenu()
    }

    private func rebuildMenu() {
        statusMenu.removeAllItems()

        // 0. Gatekeeper AppTranslocation 临时路径告警
        if AppEnvironmentInspector.isAppTranslocated {
            let translocatedItem = NSMenuItem(
                title: L10n.tr("menubar.translocated"),
                action: #selector(handleOpenSettings),
                keyEquivalent: ""
            )
            translocatedItem.target = self
            statusMenu.addItem(translocatedItem)
            statusMenu.addItem(.separator())
        }

        // 1. 一键启用/暂停主开关
        let toggleTitle = controller.config.isEnabled
            ? L10n.tr("menubar.toggle.enabled")
            : L10n.tr("menubar.toggle.paused")
        let enableItem = NSMenuItem(
            title: toggleTitle,
            action: #selector(toggleMasterEnabled),
            keyEquivalent: ""
        )
        enableItem.target = self
        enableItem.state = controller.config.isEnabled ? .on : .off
        statusMenu.addItem(enableItem)

        // 2. 辅助功能权限状态提示
        if controller.isAccessibilityTrusted {
            let statusDetail = controller.isTapRunning
                ? L10n.tr("menubar.perm.trusted_active")
                : L10n.tr("menubar.perm.trusted_standby")
            let permItem = NSMenuItem(title: statusDetail, action: nil, keyEquivalent: "")
            permItem.isEnabled = false
            permItem.image = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: nil)
            statusMenu.addItem(permItem)
        } else {
            let warnItem = NSMenuItem(
                title: L10n.tr("menubar.perm.untrusted_prompt"),
                action: #selector(promptAccessibility),
                keyEquivalent: ""
            )
            warnItem.target = self
            statusMenu.addItem(warnItem)

            let openSysItem = NSMenuItem(
                title: L10n.tr("menubar.perm.open_settings"),
                action: #selector(openSystemAccessibility),
                keyEquivalent: ""
            )
            openSysItem.target = self
            statusMenu.addItem(openSysItem)

            let recheckItem = NSMenuItem(
                title: L10n.tr("menubar.perm.recheck"),
                action: #selector(recheckAccessibility),
                keyEquivalent: ""
            )
            recheckItem.target = self
            statusMenu.addItem(recheckItem)

            let troubleshootItem = NSMenuItem(
                title: L10n.tr("menubar.perm.troubleshoot"),
                action: #selector(handleOpenSettings),
                keyEquivalent: ""
            )
            troubleshootItem.target = self
            statusMenu.addItem(troubleshootItem)
        }

        // 2.5 冲突滚轮软件提示
        if !controller.conflictingApps.isEmpty {
            let names = controller.conflictingApps.map(\.localizedName).joined(separator: ", ")
            let conflictItem = NSMenuItem(
                title: L10n.format("menubar.conflict_detected", names),
                action: #selector(handleOpenSettings),
                keyEquivalent: ""
            )
            conflictItem.target = self
            statusMenu.addItem(conflictItem)
        }

        // 3. 当前已接入外接鼠标摘要
        if controller.connectedMice.isEmpty {
            let noMouseItem = NSMenuItem(
                title: L10n.tr("menubar.mouse.none"),
                action: nil,
                keyEquivalent: ""
            )
            noMouseItem.isEnabled = false
            noMouseItem.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: nil)
            statusMenu.addItem(noMouseItem)
        } else {
            for mouse in controller.connectedMice {
                let summary = MouseFormatting.menuSummary(for: mouse)
                let mouseItem = NSMenuItem(
                    title: L10n.format("menubar.mouse.item", summary),
                    action: nil,
                    keyEquivalent: ""
                )
                mouseItem.isEnabled = false
                mouseItem.image = NSImage(systemSymbolName: "computermouse.fill", accessibilityDescription: nil)
                statusMenu.addItem(mouseItem)
            }
        }

        statusMenu.addItem(.separator())

        // 4. 三种滚动模式快速单选
        statusMenu.addItem(.sectionHeader(title: L10n.tr("menubar.section.mode")))
        for (index, mode) in ScrollMode.allCases.enumerated() {
            let item = NSMenuItem(
                title: MouseFormatting.modeCardTitle(for: mode),
                action: #selector(selectScrollMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = index
            item.state = (controller.config.mode == mode) ? .on : .off
            item.toolTip = MouseFormatting.modeCardSubtitle(for: mode)
            statusMenu.addItem(item)
        }

        statusMenu.addItem(.separator())

        // 5. 外接鼠标方向反转快捷开关
        let invertItem = NSMenuItem(
            title: L10n.tr("menubar.invert"),
            action: #selector(toggleInvertDirection),
            keyEquivalent: ""
        )
        invertItem.target = self
        invertItem.state = controller.config.invertMouseScroll ? .on : .off
        statusMenu.addItem(invertItem)

        // 6. 一键排除/恢复当前活跃应用
        if let targetApp = appTracker.resolveTargetExternalApp(
            controllerBundleID: controller.frontmostAppBundleID,
            controllerAppName: controller.frontmostAppName
        ) {
            let isExcluded = controller.config.excludedBundleIDs.contains(targetApp.bundleID)
            let title = isExcluded
                ? L10n.format("menubar.exclude.resume_in", targetApp.name)
                : L10n.format("menubar.exclude.exclude_app", targetApp.name)
            let excludeItem = NSMenuItem(
                title: title,
                action: #selector(toggleExcludeTargetApp(_:)),
                keyEquivalent: ""
            )
            excludeItem.target = self
            excludeItem.representedObject = targetApp.bundleID
            excludeItem.state = isExcluded ? .on : .off
            statusMenu.addItem(excludeItem)
        } else {
            let emptyAppItem = NSMenuItem(
                title: L10n.tr("menubar.exclude.none"),
                action: nil,
                keyEquivalent: ""
            )
            emptyAppItem.isEnabled = false
            statusMenu.addItem(emptyAppItem)
        }

        statusMenu.addItem(.separator())

        // 7. 登录时自动启动快捷开关（动态联动当前 Bundle ID 的 LaunchAgent）
        let loginStatus = controller.launchAtLoginStatus
        let loginSummary = L10n.launchAtLoginSummary(for: loginStatus)
        let loginItem = NSMenuItem(
            title: L10n.tr("menubar.launch.toggle"),
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = loginStatus.isEnabled ? .on : .off
        loginItem.toolTip = loginSummary
        statusMenu.addItem(loginItem)

        let loginHintItem = NSMenuItem(
            title: L10n.format("menubar.launch.status", loginSummary),
            action: nil,
            keyEquivalent: ""
        )
        loginHintItem.isEnabled = false
        statusMenu.addItem(loginHintItem)

        statusMenu.addItem(.separator())

        // 8. 打开设置与实时监视器
        let settingsItem = NSMenuItem(
            title: L10n.tr("menubar.open_preferences"),
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        statusMenu.addItem(settingsItem)

        statusMenu.addItem(.separator())

        // 9. 退出
        let quitItem = NSMenuItem(
            title: L10n.tr("menubar.quit"),
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        statusMenu.addItem(quitItem)
    }

    @objc private func toggleMasterEnabled() {
        let next = !controller.config.isEnabled
        controller.config.isEnabled = next
        if next {
            controller.start()
        } else {
            controller.stop()
        }
        updateStatusBarAppearance()
    }

    @objc private func toggleLaunchAtLogin() {
        let target = !controller.launchAtLoginStatus.isEnabled
        _ = controller.setLaunchAtLoginEnabled(target)
    }

    @objc private func promptAccessibility() {
        controller.requestAccessibilityPermission(prompt: true)
    }

    @objc private func openSystemAccessibility() {
        controller.openSystemAccessibilitySettings()
    }

    @objc private func recheckAccessibility() {
        controller.recheckAccessibilityNow()
        updateStatusBarAppearance()
    }

    @objc private func selectScrollMode(_ sender: NSMenuItem) {
        let allModes = ScrollMode.allCases
        guard sender.tag >= 0, sender.tag < allModes.count else { return }
        controller.config.mode = allModes[sender.tag]
        updateStatusBarAppearance()
    }

    @objc private func toggleInvertDirection() {
        controller.config.invertMouseScroll.toggle()
    }

    @objc private func toggleExcludeTargetApp(_ sender: NSMenuItem) {
        guard let bundleID = sender.representedObject as? String else { return }
        controller.toggleExcludeApp(bundleID: bundleID)
    }

    @objc private func handleOpenSettings() {
        onOpenSettings()
    }

    @objc private func handleQuit() {
        controller.isTelemetryEnabled = false
        controller.stop()
        NSApp.terminate(nil)
    }
}
