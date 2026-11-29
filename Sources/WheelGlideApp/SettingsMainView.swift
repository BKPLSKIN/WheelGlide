import AppKit
import WheelGlideCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsMainView: View {
    @ObservedObject var controller: ScrollEngineController
    @ObservedObject var appTracker: ExternalAppTracker
    @State private var isBannerTroubleshootingExpanded: Bool = false
    @State private var isFooterTroubleshootingExpanded: Bool = false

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

    private var sliderMultiplierBinding: Binding<Double> {
        Binding(
            get: { min(max(controller.config.stepSizeMultiplier, 0.5), 2.5) },
            set: { newValue in
                controller.config.stepSizeMultiplier = newValue
            }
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

            // 右侧：实时滚轮事件监视器（Live Telemetry）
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
        let hz = MouseFormatting.pollingRateHz(for: mouse)
        return HStack(spacing: 12) {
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
                    hardwareMetaPill(MouseFormatting.vidPidHex(for: mouse))
                }
            }

            Spacer()
        }
        .padding(10)
        .background(
            Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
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

    // MARK: - 2. 滚动方向与手感核心区

    private var directionAndFeelSection: some View {
        SectionCard(title: L10n.tr("settings.feel.section_title"), symbol: "dial.high.fill") {
            VStack(alignment: .leading, spacing: 14) {
                // 独立反转开关
                SettingToggleRow(
                    title: L10n.tr("settings.feel.invert_title"),
                    subtitle: L10n.tr("settings.feel.invert_subtitle"),
                    isOn: $controller.config.invertMouseScroll
                )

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

                // 速度档位 + 步长倍率滑块 + 恢复默认手感
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.tr("settings.feel.speed_preset"))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Picker(L10n.tr("settings.feel.speed_preset"), selection: $controller.config.speedPreset) {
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
                            Text(String(format: "%.2fx", controller.config.stepSizeMultiplier))
                                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                            Button(L10n.tr("settings.feel.reset_defaults")) {
                                controller.resetFeelParametersToDefaults()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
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
                            .accessibilityValue(Text(String(format: "%.2fx", controller.config.stepSizeMultiplier)))
                            Text("2.5x")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Divider()

                // 进阶手感开关
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("settings.feel.advanced_heading"))
                        .font(.subheadline.weight(.medium))

                    SettingToggleRow(
                        title: L10n.tr("settings.feel.precise_title"),
                        subtitle: L10n.tr("settings.feel.precise_subtitle"),
                        isOn: $controller.config.preciseLowSpeed
                    )

                    SettingToggleRow(
                        title: L10n.tr("settings.feel.flywheel_title"),
                        subtitle: L10n.tr("settings.feel.flywheel_subtitle"),
                        isOn: $controller.config.fastScrollFlywheel
                    )

                    SettingToggleRow(
                        title: L10n.tr("settings.feel.reverse_stop_title"),
                        subtitle: L10n.tr("settings.feel.reverse_stop_subtitle"),
                        isOn: $controller.config.instantReverseStop
                    )
                }
            }
        }
    }

    private func modeCard(_ mode: ScrollMode) -> some View {
        let isSelected = controller.config.mode == mode
        let symbol: String = {
            switch mode {
            case .linear: return "stairs"
            case .smoothRegular: return "waveform.path"
            case .smoothHigh: return "sparkles"
            }
        }()

        return Button {
            controller.config.mode = mode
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
        return L10n.format(
            "settings.status.desc_active",
            fps,
            MouseFormatting.modeCardTitle(for: controller.config.mode)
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
