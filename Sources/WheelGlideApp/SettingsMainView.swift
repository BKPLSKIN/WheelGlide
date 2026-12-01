import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WheelGlideCore

private enum ProfileScopeTarget: Hashable {
    case global
    case device(String)
}

private enum PinnedMouseSelection: Hashable {
    case automatic
    case pinned(String)
}

struct SettingsMainView: View {
    @ObservedObject var controller: ScrollEngineController
    @ObservedObject var appTracker: ExternalAppTracker
    @State private var selectedDeviceKey: String? = nil
    @State private var isBannerTroubleshootingExpanded: Bool = false
    @State private var isFooterTroubleshootingExpanded: Bool = false

    // MARK: - 设备去重与配置作用域解析

    private var distinctConnectedMice: [ConnectedMouseInfo] {
        var seen = Set<String>()
        var result: [ConnectedMouseInfo] = []
        for mouse in controller.connectedMice {
            let key = mouse.deviceKey
            if seen.insert(key).inserted {
                result.append(mouse)
            }
        }
        return result
    }

    private var offlineCustomizedDeviceKeys: [String] {
        let connectedKeys = Set(distinctConnectedMice.map(\.deviceKey))
        return controller.config.deviceProfiles
            .compactMap { key, override in
                (override.hasAnyOverride && !connectedKeys.contains(key)) ? key : nil
            }
            .sorted()
    }

    private var validSelectableDeviceKeys: Set<String> {
        var keys = Set(distinctConnectedMice.map(\.deviceKey))
        keys.formUnion(offlineCustomizedDeviceKeys)
        return keys
    }

    private var effectiveSelectedDeviceKey: String? {
        guard let key = selectedDeviceKey, validSelectableDeviceKeys.contains(key) else {
            return nil
        }
        return key
    }

    private var profileScopeBinding: Binding<ProfileScopeTarget> {
        Binding(
            get: {
                if let key = effectiveSelectedDeviceKey {
                    return .device(key)
                }
                return .global
            },
            set: { newTarget in
                switch newTarget {
                case .global:
                    selectedDeviceKey = nil
                case .device(let key):
                    selectedDeviceKey = key
                }
            }
        )
    }

    private var pinnedMouseBinding: Binding<PinnedMouseSelection> {
        Binding(
            get: {
                if let pinned = controller.config.pinnedDeviceKey, !pinned.isEmpty {
                    return .pinned(pinned)
                }
                return .automatic
            },
            set: { selection in
                switch selection {
                case .automatic:
                    controller.config.pinnedDeviceKey = nil
                case .pinned(let key):
                    controller.config.pinnedDeviceKey = key
                }
            }
        )
    }

    private var scopedEffectiveConfig: WheelGlideConfig {
        controller.config.effectiveConfig(forDeviceKey: effectiveSelectedDeviceKey)
    }

    private var selectedDeviceOverride: DeviceProfileOverride? {
        guard let key = effectiveSelectedDeviceKey else { return nil }
        return controller.config.deviceProfiles[key]
    }

    private var selectedDeviceHasOverride: Bool {
        selectedDeviceOverride?.hasAnyOverride == true
    }

    private var selectedConnectedMouse: ConnectedMouseInfo? {
        guard let key = effectiveSelectedDeviceKey else { return nil }
        return distinctConnectedMice.first { $0.deviceKey == key }
    }

    // MARK: - 双向绑定工厂（全局默认 vs 指定外接鼠标覆盖）

    private var masterEnabledBinding: Binding<Bool> {
        Binding(
            get: { controller.config.isEnabled },
            set: { newValue in
                controller.config.isEnabled = newValue
                if newValue {
                    controller.start()
                } else {
                    controller.stop()
                }
            }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { controller.launchAtLoginStatus.isEnabled },
            set: { newValue in
                _ = controller.setLaunchAtLoginEnabled(newValue)
            }
        )
    }

    private func makeScopedBinding<Value: Equatable>(
        globalKeyPath: WritableKeyPath<WheelGlideConfig, Value>,
        overrideKeyPath: WritableKeyPath<DeviceProfileOverride, Value?>
    ) -> Binding<Value> {
        Binding(
            get: {
                scopedEffectiveConfig[keyPath: globalKeyPath]
            },
            set: { newValue in
                if let key = effectiveSelectedDeviceKey {
                    var override = controller.config.deviceProfiles[key] ?? DeviceProfileOverride()
                    override[keyPath: overrideKeyPath] = newValue
                    controller.updateDeviceOverride(override, forDeviceKey: key)
                } else {
                    controller.config[keyPath: globalKeyPath] = newValue
                }
            }
        )
    }

    private var invertVerticalBinding: Binding<Bool> {
        makeScopedBinding(
            globalKeyPath: \.invertMouseScroll,
            overrideKeyPath: \.invertMouseScroll
        )
    }

    private var invertHorizontalBinding: Binding<Bool> {
        makeScopedBinding(
            globalKeyPath: \.invertHorizontalScroll,
            overrideKeyPath: \.invertHorizontalScroll
        )
    }

    private var speedPresetBinding: Binding<ScrollSpeedPreset> {
        makeScopedBinding(
            globalKeyPath: \.speedPreset,
            overrideKeyPath: \.speedPreset
        )
    }

    private var sliderMultiplierBinding: Binding<Double> {
        Binding(
            get: { min(max(scopedEffectiveConfig.stepSizeMultiplier, 0.5), 2.5) },
            set: { newValue in
                if let key = effectiveSelectedDeviceKey {
                    var override = controller.config.deviceProfiles[key] ?? DeviceProfileOverride()
                    override.stepSizeMultiplier = newValue
                    controller.updateDeviceOverride(override, forDeviceKey: key)
                } else {
                    controller.config.stepSizeMultiplier = newValue
                }
            }
        )
    }

    private var preciseLowSpeedBinding: Binding<Bool> {
        makeScopedBinding(
            globalKeyPath: \.preciseLowSpeed,
            overrideKeyPath: \.preciseLowSpeed
        )
    }

    private var freeSpinAdaptiveBinding: Binding<Bool> {
        makeScopedBinding(
            globalKeyPath: \.freeSpinAdaptiveDamping,
            overrideKeyPath: \.freeSpinAdaptiveDamping
        )
    }

    private var flywheelBinding: Binding<Bool> {
        makeScopedBinding(
            globalKeyPath: \.fastScrollFlywheel,
            overrideKeyPath: \.fastScrollFlywheel
        )
    }

    private var reverseStopBinding: Binding<Bool> {
        makeScopedBinding(
            globalKeyPath: \.instantReverseStop,
            overrideKeyPath: \.instantReverseStop
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            // 左侧：完整偏好设置滚动面板
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    statusAndDevicesSection
                    directionAndFeelSection
                    modifiersAndSideButtonsSection
                    appExclusionSection
                    troubleshootingSection
                }
                .padding(20)
            }
            .frame(minWidth: 520, maxWidth: .infinity)

            Divider()

            // 右侧：实时滚轮事件监视器与 3 秒脱敏轨迹录制面板
            LiveTelemetryView(controller: controller)
                .frame(width: 370)
        }
        .frame(minWidth: 880, idealWidth: 960, minHeight: 600, idealHeight: 680)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - 1. 权限、环境提示、登录自启与设备状态横幅

    private var statusAndDevicesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 顶部品牌图标与主状态卡（联动 NSApp.applicationIconImage）
            HStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: AppBrandAssets.applicationIcon())
                        .resizable()
                        .interpolation(.high)
                        .antialiased(true)
                        .frame(width: 46, height: 46)
                        .shadow(color: .black.opacity(0.12), radius: 3, x: 0, y: 1)

                    Image(systemName: statusBadgeSymbolName)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 17, height: 17)
                        .background(statusSymbolColor, in: Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 2)
                        )
                        .offset(x: 2, y: 2)
                }
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(L10n.appDisplayName)
                            .font(.headline)
                        statusBadge
                    }
                    Text(statusDescriptionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle(L10n.tr("settings.master.toggle"), isOn: masterEnabledBinding)
                    .toggleStyle(.switch)
                    .accessibilityLabel(Text(L10n.tr("settings.master.toggle")))
            }
            .padding(14)
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

            // Gatekeeper AppTranslocation 随机临时路径告警横幅
            if AppEnvironmentInspector.isAppTranslocated {
                appTranslocationBanner
            }

            // 第三方滚轮软件冲突共存提示条
            if !controller.conflictingApps.isEmpty {
                conflictingAppsBanner
            }

            // 登录时自动启动卡片
            launchAtLoginCard

            // 未获辅助功能权限时的醒目横幅
            if !controller.isAccessibilityTrusted {
                accessibilityPermissionBanner
            }

            // 多外接鼠标并存锁定提示条（歧义态、多鼠同时在线或已手动指定态）
            if controller.isMultiMouseAmbiguous
                || (controller.config.pinnedDeviceKey?.isEmpty == false)
                || distinctConnectedMice.count >= 2
            {
                multiMousePinningBanner
            }

            // 已连接外接鼠标硬件卡片区
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(L10n.tr("settings.devices.title"), systemImage: "computermouse.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        controller.refreshDevices()
                    } label: {
                        Label(L10n.tr("settings.devices.refresh"), systemImage: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if controller.connectedMice.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "cable.connector.slash")
                            .foregroundStyle(.secondary)
                        Text(L10n.tr("settings.devices.empty"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(controller.connectedMice) { mouse in
                        connectedMouseCard(mouse)
                    }
                }
            }
            .padding(14)
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var multiMousePinningBanner: some View {
        let isAmbiguous = controller.isMultiMouseAmbiguous
        let currentPinned = controller.config.pinnedDeviceKey
        let hasPinned = (currentPinned?.isEmpty == false)
        let tintColor: Color = isAmbiguous ? .orange : (hasPinned ? .accentColor : .secondary)
        let connectedKeys = Set(distinctConnectedMice.map(\.deviceKey))

        let bannerTitle: String = {
            if isAmbiguous {
                return L10n.tr("settings.multimouse.ambiguous_title")
            }
            if hasPinned {
                return L10n.tr("settings.multimouse.pinned_title")
            }
            return L10n.tr("settings.multimouse.multi_connected_title")
        }()

        let bannerBody: String = {
            if isAmbiguous {
                return L10n.tr("settings.multimouse.ambiguous_body")
            }
            if hasPinned {
                return L10n.tr("settings.multimouse.pinned_body")
            }
            return L10n.tr("settings.multimouse.multi_connected_body")
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isAmbiguous ? "computermouse" : (hasPinned ? "pin.circle.fill" : "computermouse.fill"))
                    .font(.title3)
                    .foregroundStyle(tintColor)

                VStack(alignment: .leading, spacing: 3) {
                    Text(bannerTitle)
                        .font(.subheadline.weight(.semibold))

                    Text(bannerBody)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                Text(L10n.tr("settings.multimouse.picker_label"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker(L10n.tr("settings.multimouse.picker_label"), selection: pinnedMouseBinding) {
                    Text(L10n.tr("settings.multimouse.auto_option"))
                        .tag(PinnedMouseSelection.automatic)

                    ForEach(distinctConnectedMice) { mouse in
                        Text(MouseFormatting.deviceTitle(for: mouse))
                            .tag(PinnedMouseSelection.pinned(mouse.deviceKey))
                    }

                    if let pinned = currentPinned, !pinned.isEmpty, !connectedKeys.contains(pinned) {
                        Text(L10n.format("settings.profile.offline_fmt", pinned))
                            .tag(PinnedMouseSelection.pinned(pinned))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)

                Spacer()

                if currentPinned != nil {
                    Button(L10n.tr("settings.multimouse.reset_auto")) {
                        controller.config.pinnedDeviceKey = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .background(
            tintColor.opacity(0.10),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tintColor.opacity(0.40), lineWidth: 1)
        )
    }

    private var appTranslocationBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "folder.badge.questionmark")
                    .font(.title2)
                    .foregroundStyle(.red)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("settings.translocation.title"))
                        .font(.subheadline.weight(.semibold))
                    Text(L10n.tr("settings.translocation.body"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                AppEnvironmentInspector.openApplicationsFolderInFinder()
            } label: {
                Label(L10n.tr("settings.translocation.open_apps"), systemImage: "folder")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)
        }
        .padding(14)
        .background(
            Color.red.opacity(0.10),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.red.opacity(0.42), lineWidth: 1)
        )
    }

    private var conflictingAppsBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(.yellow)

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("settings.conflict.title"))
                        .font(.subheadline.weight(.semibold))
                    Text(L10n.tr("settings.conflict.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Button {
                    controller.refreshConflictingApps()
                } label: {
                    Label(L10n.tr("settings.conflict.recheck"), systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(controller.conflictingApps, id: \.bundleIdentifier) { conflict in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(conflict.localizedName)
                                .font(.caption.weight(.semibold))
                            Text(conflict.bundleIdentifier)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Text(L10n.conflictHint(for: conflict))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color(nsColor: .controlBackgroundColor).opacity(0.75),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                }
            }
        }
        .padding(14)
        .background(
            Color.yellow.opacity(0.11),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.yellow.opacity(0.45), lineWidth: 1)
        )
    }

    private var accessibilityPermissionBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("settings.perm.banner_title"))
                        .font(.subheadline.weight(.semibold))
                    Text(L10n.tr("settings.perm.banner_body"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                Button {
                    controller.requestAccessibilityPermission(prompt: true)
                } label: {
                    Label(L10n.tr("settings.perm.prompt_button"), systemImage: "hand.raised.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)

                Button {
                    controller.openSystemAccessibilitySettings()
                } label: {
                    Label(L10n.tr("settings.perm.open_system_button"), systemImage: "gearshape")
                }
                .buttonStyle(.bordered)

                Button {
                    controller.recheckAccessibilityNow()
                } label: {
                    Label(L10n.tr("settings.perm.recheck_button"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }

            DisclosureGroup(
                L10n.tr("settings.perm.troubleshoot_disclosure"),
                isExpanded: $isBannerTroubleshootingExpanded
            ) {
                tccScopedResetDetailContent
                    .padding(.top, 8)
            }
            .font(.caption.weight(.medium))
        }
        .padding(14)
        .background(
            Color.orange.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
        )
    }

    private var tccScopedResetDetailContent: some View {
        let currentID = AppIdentity.currentBundleID
        return VStack(alignment: .leading, spacing: 8) {
            Text(L10n.format("settings.perm.troubleshoot_body", currentID))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                controller.resetAndRepromptAccessibilityPermission()
            } label: {
                Label(
                    L10n.format("settings.perm.reset_this_app_button", currentID),
                    systemImage: "arrow.counterclockwise.circle"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var launchAtLoginCard: some View {
        let login = controller.launchAtLoginStatus
        let badgeColor: Color = login.isEnabled ? .green : .secondary
        let badgeLabel: String = login.isEnabled
            ? L10n.tr("settings.launch.enabled")
            : L10n.tr("settings.launch.disabled")

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "power.circle.fill")
                    .font(.title3)
                    .foregroundStyle(login.isEnabled ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("settings.launch.title"))
                            .font(.subheadline.weight(.semibold))
                        Text(badgeLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(badgeColor.opacity(0.14), in: Capsule())
                    }
                    Text(L10n.launchAtLoginSummary(for: login))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle(L10n.tr("settings.launch.title"), isOn: launchAtLoginBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel(Text(L10n.tr("settings.launch.title")))
                    .accessibilityValue(Text(badgeLabel))
            }

            if let errorMsg = controller.launchAtLoginError, !errorMsg.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMsg)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func connectedMouseCard(_ mouse: ConnectedMouseInfo) -> some View {
        let key = mouse.deviceKey
        let hz = MouseFormatting.pollingRateHz(for: mouse)
        let isEditingThisMouse = (effectiveSelectedDeviceKey == key)
        let isActiveMouse = (!controller.isMultiMouseAmbiguous && controller.activeDeviceKey == key)
        let deviceOverride = controller.config.deviceProfiles[key]
        let hasCustomProfile = (deviceOverride?.hasAnyOverride == true)
        let isReceiver = mouse.isWirelessReceiver || MousePresetCatalog.isUSBWirelessReceiver(mouse)
        let recommended = isReceiver ? nil : MousePresetCatalog.recommendedPreset(for: mouse)
        let appliedPreset = resolvedPreset(forID: deviceOverride?.presetID)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "computermouse.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 32, height: 32)
                    .background(
                        Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(mouse.productName)
                            .font(.subheadline.weight(.semibold))
                        if !mouse.manufacturer.isEmpty {
                            Text("· \(mouse.manufacturer)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if isActiveMouse {
                            badgeCapsule(L10n.tr("settings.devices.active_badge"), color: .green)
                        }
                        if hasCustomProfile {
                            badgeCapsule(L10n.tr("settings.devices.custom_badge"), color: .accentColor)
                        }
                        if isReceiver {
                            badgeCapsule(L10n.tr("settings.devices.receiver_badge"), color: .secondary)
                        }
                    }

                    HStack(spacing: 6) {
                        hardwareMetaPill(
                            mouse.transport.isEmpty
                                ? L10n.tr("settings.devices.external_transport")
                                : mouse.transport
                        )
                        hardwareMetaPill(L10n.format("settings.devices.buttons_fmt", mouse.buttonCount))
                        if let hz {
                            hardwareMetaPill(
                                L10n.format("settings.devices.polling_fmt", hz),
                                highlight: hz >= 1000
                            )
                        }
                        hardwareMetaPill(key)
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    Button {
                        if isEditingThisMouse {
                            selectedDeviceKey = nil
                        } else {
                            selectedDeviceKey = key
                        }
                    } label: {
                        Label(
                            isEditingThisMouse
                                ? L10n.tr("settings.devices.editing_button")
                                : L10n.tr("settings.devices.configure_button"),
                            systemImage: isEditingThisMouse ? "checkmark.circle.fill" : "slider.horizontal.3"
                        )
                        .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(isEditingThisMouse ? .accentColor : nil)
                    .controlSize(.small)

                    vendorPresetsMenu(
                        label: L10n.tr("settings.devices.presets_menu"),
                        targetDeviceKey: key,
                        currentPresetID: deviceOverride?.presetID,
                        hasCustomOverride: hasCustomProfile,
                        selectTargetOnApply: true
                    )
                }
            }

            if isReceiver {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 1)
                    Text(L10n.tr("settings.devices.receiver_hint"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else if let recommended {
                if appliedPreset?.id == recommended.id {
                    let isCustomized = isEffectiveConfigCustomized(
                        controller.config.effectiveConfig(forDeviceKey: key),
                        fromPreset: recommended
                    )
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(isCustomized ? Color.accentColor : .green)
                        Text(
                            L10n.format(
                                isCustomized
                                    ? "settings.devices.applied_preset_custom_fmt"
                                    : "settings.devices.applied_preset_fmt",
                                L10n.presetDisplayName(for: recommended)
                            )
                        )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                        Text(L10n.format("settings.devices.recommended_fmt", L10n.presetDisplayName(for: recommended)))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Button(L10n.tr("settings.devices.apply_recommended")) {
                            controller.applyPreset(recommended, forDeviceKey: key)
                            selectedDeviceKey = key
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        Color.accentColor.opacity(0.09),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                }
            } else if let appliedPreset {
                let isCustomized = isEffectiveConfigCustomized(
                    controller.config.effectiveConfig(forDeviceKey: key),
                    fromPreset: appliedPreset
                )
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(isCustomized ? Color.accentColor : .green)
                    Text(
                        L10n.format(
                            isCustomized
                                ? "settings.devices.applied_preset_custom_fmt"
                                : "settings.devices.applied_preset_fmt",
                            L10n.presetDisplayName(for: appliedPreset)
                        )
                    )
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(
            isEditingThisMouse ? Color.accentColor.opacity(0.06) : Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isEditingThisMouse ? Color.accentColor.opacity(0.45) : Color.clear,
                    lineWidth: 1.2
                )
        )
    }

    private func badgeCapsule(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func hardwareMetaPill(_ text: String, highlight: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 11, weight: highlight ? .semibold : .regular, design: .monospaced))
            .foregroundStyle(highlight ? Color.accentColor : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (highlight ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06)),
                in: Capsule()
            )
    }

    private func resolvedPreset(forID presetID: String?) -> MousePresetDescriptor? {
        guard let presetID, !presetID.isEmpty else { return nil }
        return MousePresetCatalog.allPresets.first { $0.id == presetID }
    }

    private func isEffectiveConfigCustomized(
        _ config: WheelGlideConfig,
        fromPreset preset: MousePresetDescriptor
    ) -> Bool {
        config.mode != preset.mode
            || config.speedPreset != preset.speedPreset
            || abs(config.stepSizeMultiplier - preset.stepSizeMultiplier) > 0.001
            || config.invertHorizontalScroll != preset.invertHorizontalScroll
            || config.freeSpinAdaptiveDamping != preset.freeSpinAdaptiveDamping
            || config.preciseLowSpeed != preset.preciseLowSpeed
            || config.fastScrollFlywheel != false
    }

    private func vendorPresetsMenu(
        label: String,
        targetDeviceKey: String?,
        currentPresetID: String?,
        hasCustomOverride: Bool,
        selectTargetOnApply: Bool
    ) -> some View {
        Menu {
            Section(
                targetDeviceKey == nil
                    ? L10n.tr("settings.profile.vendor_presets_apply_global")
                    : L10n.tr("settings.profile.vendor_presets_apply_device")
            ) {
                ForEach(MousePresetCatalog.allPresets) { preset in
                    Button {
                        controller.applyPreset(preset, forDeviceKey: targetDeviceKey)
                        if selectTargetOnApply, let targetDeviceKey {
                            selectedDeviceKey = targetDeviceKey
                        }
                    } label: {
                        if currentPresetID == preset.id {
                            Label(
                                "\(L10n.presetDisplayName(for: preset)) — \(L10n.presetSummary(for: preset))",
                                systemImage: "checkmark"
                            )
                        } else {
                            Text("\(L10n.presetDisplayName(for: preset)) — \(L10n.presetSummary(for: preset))")
                        }
                    }
                }
            }

            if let targetDeviceKey, hasCustomOverride {
                Divider()
                Button(role: .destructive) {
                    controller.updateDeviceOverride(nil, forDeviceKey: targetDeviceKey)
                } label: {
                    Label(
                        L10n.tr("settings.profile.clear_override"),
                        systemImage: "arrow.uturn.backward"
                    )
                }
            }
        } label: {
            Label(label, systemImage: "wand.and.stars")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    // MARK: - 2. 滚动方向与手感核心区（支持全局默认 / 按设备覆盖无缝切换）

    private var directionAndFeelSection: some View {
        SectionCard(title: L10n.tr("settings.feel.section_title"), symbol: "dial.high.fill") {
            VStack(alignment: .leading, spacing: 14) {
                // 顶部：配置作用范围（Profile Target）与主流鼠标预设栏
                profileScopeControlBar

                Divider()

                // X / Y 双轴独立方向反转
                VStack(alignment: .leading, spacing: 10) {
                    SettingToggleRow(
                        title: L10n.tr("settings.feel.invert_vertical_title"),
                        subtitle: L10n.tr("settings.feel.invert_vertical_subtitle"),
                        isOn: invertVerticalBinding
                    )

                    SettingToggleRow(
                        title: L10n.tr("settings.feel.invert_horizontal_title"),
                        subtitle: L10n.tr("settings.feel.invert_horizontal_subtitle"),
                        isOn: invertHorizontalBinding
                    )
                }

                Divider()

                // 三大模式卡片式选择
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.tr("settings.feel.mode_heading"))
                        .font(.subheadline.weight(.medium))

                    HStack(spacing: 10) {
                        ForEach(ScrollMode.allCases, id: \.self) { mode in
                            modeCard(mode)
                        }
                    }
                }

                Divider()

                // 速度档位 + 步长倍率滑块 + 恢复默认手感 / 恢复跟随全局
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.tr("settings.feel.speed_preset"))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Picker(L10n.tr("settings.feel.speed_preset"), selection: speedPresetBinding) {
                            ForEach(ScrollSpeedPreset.allCases, id: \.self) { preset in
                                Text(L10n.speedPresetTitle(for: preset)).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 210)
                        .accessibilityLabel(Text(L10n.tr("settings.feel.speed_preset")))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L10n.tr("settings.feel.step_multiplier"))
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(String(format: "%.2fx", scopedEffectiveConfig.stepSizeMultiplier))
                                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                .foregroundStyle(Color.accentColor)

                            if let key = effectiveSelectedDeviceKey {
                                Button(L10n.tr("settings.profile.clear_override_short")) {
                                    controller.updateDeviceOverride(nil, forDeviceKey: key)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(!selectedDeviceHasOverride)
                            } else {
                                Button(L10n.tr("settings.feel.reset_defaults")) {
                                    controller.resetFeelParametersToDefaults()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        HStack(spacing: 8) {
                            Text("0.5x")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Slider(
                                value: sliderMultiplierBinding,
                                in: 0.5...2.5,
                                step: 0.05
                            )
                            .accessibilityLabel(Text(L10n.tr("settings.feel.step_multiplier")))
                            .accessibilityValue(
                                Text(String(format: "%.2fx", scopedEffectiveConfig.stepSizeMultiplier))
                            )
                            Text("2.5x")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Divider()

                // 进阶物理手感开关（含无极飞轮自适应短阻尼）
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("settings.feel.advanced_heading"))
                        .font(.subheadline.weight(.medium))

                    SettingToggleRow(
                        title: L10n.tr("settings.feel.freespin_adaptive_title"),
                        subtitle: L10n.tr("settings.feel.freespin_adaptive_subtitle"),
                        isOn: freeSpinAdaptiveBinding
                    )

                    SettingToggleRow(
                        title: L10n.tr("settings.feel.precise_title"),
                        subtitle: L10n.tr("settings.feel.precise_subtitle"),
                        isOn: preciseLowSpeedBinding
                    )

                    SettingToggleRow(
                        title: L10n.tr("settings.feel.flywheel_title"),
                        subtitle: L10n.tr("settings.feel.flywheel_subtitle"),
                        isOn: flywheelBinding
                    )

                    SettingToggleRow(
                        title: L10n.tr("settings.feel.reverse_stop_title"),
                        subtitle: L10n.tr("settings.feel.reverse_stop_subtitle"),
                        isOn: reverseStopBinding
                    )
                }
            }
        }
    }

    private var profileScopeControlBar: some View {
        let selectedMouse = selectedConnectedMouse
        let isReceiver = selectedMouse.map {
            $0.isWirelessReceiver || MousePresetCatalog.isUSBWirelessReceiver($0)
        } ?? false
        let recommended: MousePresetDescriptor? = {
            guard let selectedMouse, !isReceiver else { return nil }
            return MousePresetCatalog.recommendedPreset(for: selectedMouse)
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(L10n.tr("settings.profile.target_label"), systemImage: "scope")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker(L10n.tr("settings.profile.target_label"), selection: profileScopeBinding) {
                    Text(L10n.tr("settings.profile.global_default"))
                        .tag(ProfileScopeTarget.global)

                    ForEach(distinctConnectedMice) { mouse in
                        let hasCustom = (controller.config.deviceProfiles[mouse.deviceKey]?.hasAnyOverride == true)
                        let label = hasCustom
                            ? "\(MouseFormatting.deviceTitle(for: mouse)) · ★"
                            : MouseFormatting.deviceTitle(for: mouse)
                        Text(label)
                            .tag(ProfileScopeTarget.device(mouse.deviceKey))
                    }

                    ForEach(offlineCustomizedDeviceKeys, id: \.self) { offlineKey in
                        Text(L10n.format("settings.profile.offline_fmt", offlineKey))
                            .tag(ProfileScopeTarget.device(offlineKey))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)

                if effectiveSelectedDeviceKey != nil {
                    if selectedDeviceHasOverride {
                        badgeCapsule(L10n.tr("settings.profile.badge_custom"), color: .accentColor)
                    } else {
                        badgeCapsule(L10n.tr("settings.profile.badge_inheriting"), color: .secondary)
                    }
                }

                Spacer(minLength: 4)

                vendorPresetsMenu(
                    label: L10n.tr("settings.profile.vendor_presets"),
                    targetDeviceKey: effectiveSelectedDeviceKey,
                    currentPresetID: selectedDeviceOverride?.presetID,
                    hasCustomOverride: selectedDeviceHasOverride,
                    selectTargetOnApply: false
                )
            }

            if let key = effectiveSelectedDeviceKey {
                let targetName = selectedMouse.map { MouseFormatting.deviceTitle(for: $0) } ?? key
                HStack(alignment: .center, spacing: 8) {
                    Text(
                        selectedDeviceHasOverride
                            ? L10n.format("settings.profile.scope_hint_device_custom", targetName)
                            : L10n.format("settings.profile.scope_hint_device_inherit", targetName)
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    if selectedDeviceHasOverride {
                        Button {
                            controller.updateDeviceOverride(nil, forDeviceKey: key)
                        } label: {
                            Label(
                                L10n.tr("settings.profile.clear_override"),
                                systemImage: "arrow.uturn.backward"
                            )
                            .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

                if isReceiver {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(L10n.tr("settings.devices.receiver_hint"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if let recommended, selectedDeviceOverride?.presetID != recommended.id {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                        Text(L10n.format("settings.devices.recommended_fmt", L10n.presetDisplayName(for: recommended)))
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button(L10n.tr("settings.devices.apply_recommended")) {
                            controller.applyPreset(recommended, forDeviceKey: key)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                }
            } else {
                Text(L10n.tr("settings.profile.scope_hint_global"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(
            Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }

    private func modeCard(_ mode: ScrollMode) -> some View {
        let isSelected = scopedEffectiveConfig.mode == mode
        let symbol: String = {
            switch mode {
            case .linear: return "stairs"
            case .smoothRegular: return "waveform.path"
            case .smoothHigh: return "sparkles"
            }
        }()

        return Button {
            if let key = effectiveSelectedDeviceKey {
                var override = controller.config.deviceProfiles[key] ?? DeviceProfileOverride()
                override.mode = mode
                controller.updateDeviceOverride(override, forDeviceKey: key)
            } else {
                controller.config.mode = mode
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    Spacer()
                    if mode == .smoothHigh {
                        Text(L10n.tr("mode.recommended_badge"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isSelected ? .white : Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(
                                isSelected ? Color.accentColor : Color.accentColor.opacity(0.15),
                                in: Capsule()
                            )
                    }
                }

                Text(MouseFormatting.modeCardTitle(for: mode))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text(MouseFormatting.modeCardSubtitle(for: mode))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
            .background(
                isSelected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color.primary.opacity(0.1),
                        lineWidth: isSelected ? 1.8 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - 3. 修饰键与侧键增强区

    private var modifiersAndSideButtonsSection: some View {
        SectionCard(title: L10n.tr("settings.modifiers.section_title"), symbol: "command.square.fill") {
            VStack(alignment: .leading, spacing: 10) {
                SettingToggleRow(
                    title: L10n.tr("settings.modifiers.shift_title"),
                    subtitle: L10n.tr("settings.modifiers.shift_subtitle"),
                    isOn: $controller.config.shiftToHorizontal
                )

                Divider()

                SettingToggleRow(
                    title: L10n.tr("settings.modifiers.option_title"),
                    subtitle: L10n.tr("settings.modifiers.option_subtitle"),
                    isOn: $controller.config.optionToPrecise
                )

                Divider()

                SettingToggleRow(
                    title: L10n.tr("settings.modifiers.control_title"),
                    subtitle: L10n.tr("settings.modifiers.control_subtitle"),
                    isOn: $controller.config.controlToFastPage
                )

                Divider()

                SettingToggleRow(
                    title: L10n.tr("settings.modifiers.command_title"),
                    subtitle: L10n.tr("settings.modifiers.command_subtitle"),
                    isOn: $controller.config.commandToZoom
                )

                Divider()

                SettingToggleRow(
                    title: L10n.tr("settings.modifiers.side_title"),
                    subtitle: L10n.tr("settings.modifiers.side_subtitle"),
                    isOn: $controller.config.sideButtonsBackForward
                )
            }
        }
    }

    // MARK: - 4. 按应用排除区

    private var appExclusionSection: some View {
        let candidateApp = appTracker.resolveTargetExternalApp(
            controllerBundleID: controller.frontmostAppBundleID,
            controllerAppName: controller.frontmostAppName
        )
        let isCandidateAlreadyExcluded = candidateApp.map {
            controller.config.excludedBundleIDs.contains($0.bundleID)
        } ?? false

        return SectionCard(title: L10n.tr("settings.exclude.section_title"), symbol: "macwindow.badge.plus") {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.tr("settings.exclude.description"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        if let candidateApp, !isCandidateAlreadyExcluded {
                            controller.toggleExcludeApp(bundleID: candidateApp.bundleID)
                        }
                    } label: {
                        if let candidateApp {
                            Label(
                                isCandidateAlreadyExcluded
                                    ? L10n.format("settings.exclude.already_excluded_fmt", candidateApp.name)
                                    : L10n.format("settings.exclude.exclude_recent_fmt", candidateApp.name),
                                systemImage: "plus.app"
                            )
                        } else {
                            Label(L10n.tr("settings.exclude.exclude_recent_empty"), systemImage: "plus.app")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(candidateApp == nil || isCandidateAlreadyExcluded)

                    Button {
                        pickApplicationToExclude()
                    } label: {
                        Label(L10n.tr("settings.exclude.choose_app"), systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if controller.config.excludedBundleIDs.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle")
                            .foregroundStyle(.secondary)
                        Text(L10n.tr("settings.exclude.none"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(spacing: 6) {
                        ForEach(controller.config.excludedBundleIDs, id: \.self) { bundleID in
                            excludedAppRow(bundleID: bundleID)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5. 权限与升级排障折叠入口

    private var troubleshootingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(
                isExpanded: $isFooterTroubleshootingExpanded
            ) {
                tccScopedResetDetailContent
                    .padding(.top, 8)
            } label: {
                Label(L10n.tr("settings.perm.troubleshoot_card_title"), systemImage: "wrench.and.screwdriver.fill")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func excludedAppRow(bundleID: String) -> some View {
        let appName = ExternalAppTracker.resolveAppName(for: bundleID)
        let appIcon = ExternalAppTracker.resolveAppIcon(for: bundleID)

        return HStack(spacing: 10) {
            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: "app.dashed")
                    .frame(width: 20, height: 20)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(appName)
                    .font(.caption.weight(.semibold))
                Text(bundleID)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(role: .destructive) {
                controller.toggleExcludeApp(bundleID: bundleID)
            } label: {
                Label(L10n.tr("settings.exclude.remove"), systemImage: "trash")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private func pickApplicationToExclude() {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("settings.exclude.panel_title")
        panel.message = L10n.tr("settings.exclude.panel_message")
        panel.prompt = L10n.tr("settings.exclude.panel_prompt")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        if panel.runModal() == .OK {
            for url in panel.urls {
                if let bundleID = Bundle(url: url)?.bundleIdentifier,
                   !bundleID.isEmpty,
                   !appTracker.isSelfBundleID(bundleID),
                   !controller.config.excludedBundleIDs.contains(bundleID)
                {
                    controller.toggleExcludeApp(bundleID: bundleID)
                }
            }
        }
    }

    // MARK: - Status Helpers

    private var statusBadgeSymbolName: String {
        if !controller.config.isEnabled {
            return "pause.fill"
        }
        if !controller.isAccessibilityTrusted {
            return "exclamationmark"
        }
        if controller.isTapRunning {
            return "checkmark"
        }
        return "arrow.clockwise"
    }

    private var statusSymbolColor: Color {
        if !controller.config.isEnabled {
            return .secondary
        }
        if !controller.isAccessibilityTrusted {
            return .orange
        }
        if controller.isTapRunning {
            return .green
        }
        return .blue
    }

    private var statusBadge: some View {
        let (label, color): (String, Color) = {
            if !controller.config.isEnabled {
                return (L10n.tr("settings.status.paused"), .secondary)
            }
            if !controller.isAccessibilityTrusted {
                return (L10n.tr("settings.status.untrusted"), .orange)
            }
            if controller.isTapRunning {
                return (L10n.tr("settings.status.active"), .green)
            }
            return (L10n.tr("settings.status.recovering"), .blue)
        }()

        return Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var statusDescriptionText: String {
        let fps = NSScreen.main?.maximumFramesPerSecond ?? 120
        if !controller.config.isEnabled {
            return L10n.tr("settings.status.desc_paused")
        }
        if !controller.isAccessibilityTrusted {
            return L10n.tr("settings.status.desc_untrusted")
        }
        let runtimeEffective = controller.config.effectiveConfig(forDeviceKey: controller.activeDeviceKey)
        return L10n.format(
            "settings.status.desc_active",
            fps,
            MouseFormatting.modeCardTitle(for: runtimeEffective.mode)
        )
    }
}

// MARK: - 通用卡片与开关组件

private struct SectionCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol)
                .font(.headline)

            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct SettingToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .accessibilityLabel(Text(title))
    }
}
