import AppKit
import Combine
import Foundation
import WheelGlideCore

private final class PresetMenuActionPayload: NSObject {
    let deviceKey: String
    let presetID: String

    init(deviceKey: String, presetID: String) {
        self.deviceKey = deviceKey
        self.presetID = presetID
    }
}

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

    private var effectiveRuntimeConfig: WheelGlideConfig {
        controller.config.effectiveConfig(forDeviceKey: controller.activeDeviceKey)
    }

    /// 若当前生效的外接鼠标已开启独立覆盖，快捷菜单直接作用于该鼠标的覆盖项以确保所见即所得
    private var activeCustomizedDeviceKey: String? {
        guard !controller.isMultiMouseAmbiguous,
              let key = controller.activeDeviceKey,
              controller.config.deviceProfiles[key]?.hasAnyOverride == true
        else {
            return nil
        }
        return key
    }

    private func observeControllerState() {
        let primary = Publishers.CombineLatest4(
            controller.$config,
            controller.$isAccessibilityTrusted,
            controller.$isTapRunning,
            controller.$connectedMice
        )
        let secondary = Publishers.CombineLatest4(
            controller.$launchAtLoginStatus,
            controller.$conflictingApps,
            controller.$activeDeviceKey,
            controller.$isMultiMouseAmbiguous
        )

        primary
            .combineLatest(secondary)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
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
                MouseFormatting.modeCardTitle(for: effectiveRuntimeConfig.mode)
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

        // 3. 当前已接入外接鼠标摘要（支持二级子菜单一键套用预设 / 清除设备覆盖）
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
                let baseSummary = MouseFormatting.menuSummary(for: mouse)
                let isActive = (!controller.isMultiMouseAmbiguous && controller.activeDeviceKey == mouse.deviceKey)
                let hasCustom = (controller.config.deviceProfiles[mouse.deviceKey]?.hasAnyOverride == true)

                var displaySummary = isActive
                    ? L10n.format("menubar.mouse.active_suffix", baseSummary)
                    : baseSummary
                if hasCustom {
                    displaySummary += " · \(L10n.tr("menubar.mouse.custom_badge"))"
                }

                let mouseItem = NSMenuItem(
                    title: L10n.format("menubar.mouse.item", displaySummary),
                    action: nil,
                    keyEquivalent: ""
                )
                mouseItem.isEnabled = true
                mouseItem.image = NSImage(systemSymbolName: "computermouse.fill", accessibilityDescription: nil)
                mouseItem.submenu = buildMousePresetSubmenu(for: mouse)
                statusMenu.addItem(mouseItem)
            }

            let distinctDeviceCount = Set(controller.connectedMice.map(\.deviceKey)).count
            if controller.isMultiMouseAmbiguous
                || (controller.config.pinnedDeviceKey?.isEmpty == false)
                || distinctDeviceCount >= 2
            {
                let multiItem = buildMultiMousePinMenuItem()
                statusMenu.addItem(multiItem)
            }
        }

        statusMenu.addItem(.separator())

        // 4. 三种滚动模式快速单选（联动当前生效设备或全局默认）
        let effective = effectiveRuntimeConfig
        if let customKey = activeCustomizedDeviceKey {
            let mouseLabel = controller.connectedMice.first(where: { $0.deviceKey == customKey })?.productName ?? customKey
            statusMenu.addItem(.sectionHeader(title: L10n.format("menubar.section.mode_device", mouseLabel)))
        } else {
            statusMenu.addItem(.sectionHeader(title: L10n.tr("menubar.section.mode")))
        }

        for (index, mode) in ScrollMode.allCases.enumerated() {
            let item = NSMenuItem(
                title: MouseFormatting.modeCardTitle(for: mode),
                action: #selector(selectScrollMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = index
            item.state = (effective.mode == mode) ? .on : .off
            item.toolTip = MouseFormatting.modeCardSubtitle(for: mode)
            statusMenu.addItem(item)
        }

        statusMenu.addItem(.separator())

        // 5. X / Y 双轴独立方向反转快捷开关
        let invertVerticalItem = NSMenuItem(
            title: L10n.tr("menubar.invert_vertical"),
            action: #selector(toggleInvertVerticalDirection),
            keyEquivalent: ""
        )
        invertVerticalItem.target = self
        invertVerticalItem.state = effective.invertMouseScroll ? .on : .off
        statusMenu.addItem(invertVerticalItem)

        let invertHorizontalItem = NSMenuItem(
            title: L10n.tr("menubar.invert_horizontal"),
            action: #selector(toggleInvertHorizontalDirection),
            keyEquivalent: ""
        )
        invertHorizontalItem.target = self
        invertHorizontalItem.state = effective.invertHorizontalScroll ? .on : .off
        statusMenu.addItem(invertHorizontalItem)

        statusMenu.addItem(.separator())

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

    private func buildMousePresetSubmenu(for mouse: ConnectedMouseInfo) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let key = mouse.deviceKey
        let override = controller.config.deviceProfiles[key]
        let hasCustom = (override?.hasAnyOverride == true)
        let isReceiver = mouse.isWirelessReceiver || MousePresetCatalog.isUSBWirelessReceiver(mouse)

        let idItem = NSMenuItem(
            title: L10n.format("menubar.mouse.submenu.device_id", key),
            action: nil,
            keyEquivalent: ""
        )
        idItem.isEnabled = false
        submenu.addItem(idItem)

        if isReceiver {
            let receiverHint = NSMenuItem(
                title: L10n.tr("menubar.mouse.submenu.receiver_hint"),
                action: nil,
                keyEquivalent: ""
            )
            receiverHint.isEnabled = false
            submenu.addItem(receiverHint)
        } else if let recommended = MousePresetCatalog.recommendedPreset(for: mouse) {
            let recItem = NSMenuItem(
                title: L10n.format("menubar.mouse.submenu.recommended", L10n.presetDisplayName(for: recommended)),
                action: #selector(applyPresetFromSubmenu(_:)),
                keyEquivalent: ""
            )
            recItem.target = self
            recItem.representedObject = PresetMenuActionPayload(deviceKey: key, presetID: recommended.id)
            recItem.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
            submenu.addItem(recItem)
        }

        submenu.addItem(.separator())
        submenu.addItem(.sectionHeader(title: L10n.tr("menubar.mouse.submenu.presets_header")))

        for preset in MousePresetCatalog.allPresets {
            let item = NSMenuItem(
                title: L10n.presetDisplayName(for: preset),
                action: #selector(applyPresetFromSubmenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = PresetMenuActionPayload(deviceKey: key, presetID: preset.id)
            item.state = (override?.presetID == preset.id) ? .on : .off
            item.toolTip = L10n.presetSummary(for: preset)
            submenu.addItem(item)
        }

        if hasCustom {
            submenu.addItem(.separator())
            let clearItem = NSMenuItem(
                title: L10n.tr("menubar.mouse.submenu.clear_override"),
                action: #selector(clearDeviceOverrideFromSubmenu(_:)),
                keyEquivalent: ""
            )
            clearItem.target = self
            clearItem.representedObject = key
            submenu.addItem(clearItem)
        }

        return submenu
    }

    private func buildMultiMousePinMenuItem() -> NSMenuItem {
        let pinnedKey = controller.config.pinnedDeviceKey
        let title: String
        if controller.isMultiMouseAmbiguous {
            title = L10n.tr("menubar.multimouse.ambiguous_alert")
        } else if let pinnedKey, !pinnedKey.isEmpty {
            if let connectedPinned = controller.connectedMice.first(where: { $0.deviceKey == pinnedKey }) {
                title = L10n.format("menubar.multimouse.menu_title", connectedPinned.productName)
            } else {
                let offlineText = L10n.format("settings.profile.offline_fmt", pinnedKey)
                title = L10n.format("menubar.multimouse.menu_title", offlineText)
            }
        } else {
            title = L10n.format("menubar.multimouse.menu_title", L10n.tr("settings.profile.global_short"))
        }

        let parentItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parentItem.isEnabled = true

        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let autoItem = NSMenuItem(
            title: L10n.tr("menubar.multimouse.auto"),
            action: #selector(selectPinnedDeviceFromMenu(_:)),
            keyEquivalent: ""
        )
        autoItem.target = self
        autoItem.representedObject = nil
        autoItem.state = (pinnedKey == nil || pinnedKey?.isEmpty == true) ? .on : .off
        submenu.addItem(autoItem)

        submenu.addItem(.separator())

        var seenKeys = Set<String>()
        for mouse in controller.connectedMice {
            let key = mouse.deviceKey
            guard seenKeys.insert(key).inserted else { continue }
            let item = NSMenuItem(
                title: MouseFormatting.deviceTitle(for: mouse),
                action: #selector(selectPinnedDeviceFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = key
            item.state = (pinnedKey == key) ? .on : .off
            submenu.addItem(item)
        }

        parentItem.submenu = submenu
        return parentItem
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
        let selectedMode = allModes[sender.tag]
        if let customKey = activeCustomizedDeviceKey {
            var override = controller.config.deviceProfiles[customKey] ?? DeviceProfileOverride()
            override.mode = selectedMode
            controller.updateDeviceOverride(override, forDeviceKey: customKey)
        } else {
            controller.config.mode = selectedMode
        }
        updateStatusBarAppearance()
    }

    @objc private func toggleInvertVerticalDirection() {
        let next = !effectiveRuntimeConfig.invertMouseScroll
        if let customKey = activeCustomizedDeviceKey {
            var override = controller.config.deviceProfiles[customKey] ?? DeviceProfileOverride()
            override.invertMouseScroll = next
            controller.updateDeviceOverride(override, forDeviceKey: customKey)
        } else {
            controller.config.invertMouseScroll = next
        }
    }

    @objc private func toggleInvertHorizontalDirection() {
        let next = !effectiveRuntimeConfig.invertHorizontalScroll
        if let customKey = activeCustomizedDeviceKey {
            var override = controller.config.deviceProfiles[customKey] ?? DeviceProfileOverride()
            override.invertHorizontalScroll = next
            controller.updateDeviceOverride(override, forDeviceKey: customKey)
        } else {
            controller.config.invertHorizontalScroll = next
        }
    }

    @objc private func applyPresetFromSubmenu(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? PresetMenuActionPayload,
              let preset = MousePresetCatalog.allPresets.first(where: { $0.id == payload.presetID })
        else {
            return
        }
        controller.applyPreset(preset, forDeviceKey: payload.deviceKey)
        updateStatusBarAppearance()
    }

    @objc private func clearDeviceOverrideFromSubmenu(_ sender: NSMenuItem) {
        guard let deviceKey = sender.representedObject as? String else { return }
        controller.updateDeviceOverride(nil, forDeviceKey: deviceKey)
        updateStatusBarAppearance()
    }

    @objc private func selectPinnedDeviceFromMenu(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String, !key.isEmpty {
            controller.config.pinnedDeviceKey = key
        } else {
            controller.config.pinnedDeviceKey = nil
        }
        updateStatusBarAppearance()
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
