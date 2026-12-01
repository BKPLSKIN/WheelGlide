import AppKit
import Foundation
import WheelGlideCore

enum AppLanguage: String, Sendable {
    case en = "en"
    case zhHans = "zh-Hans"
}

/// 零外部依赖的中英双语本地化中枢：
/// 优先加载 `.app/Contents/Resources/{en,zh-Hans}.lproj/Localizable.strings`，
/// 在命令行裸二进制运行或单元测试未挂载 `.app` Bundle 时无缝回退至内存静态字典。
enum L10n {
    private static let missingSentinel = "__WHEELGLIDE_MISSING_KEY__"

    static var currentLanguage: AppLanguage {
        AppIdentity.prefersChineseLocale ? .zhHans : .en
    }

    static var isChinese: Bool {
        currentLanguage == .zhHans
    }

    static var appDisplayName: String {
        tr("app.display_name")
    }

    static func tr(_ key: String) -> String {
        let lang = currentLanguage
        if let bundlePath = Bundle.main.path(forResource: lang.rawValue, ofType: "lproj"),
           let langBundle = Bundle(path: bundlePath)
        {
            let resolved = langBundle.localizedString(
                forKey: key,
                value: missingSentinel,
                table: "Localizable"
            )
            if resolved != missingSentinel {
                return resolved
            }
        }

        switch lang {
        case .zhHans:
            return zhHansFallback[key] ?? enFallback[key] ?? key
        case .en:
            return enFallback[key] ?? key
        }
    }

    static func format(_ key: String, _ args: any CVarArg...) -> String {
        let template = tr(key)
        let locale = isChinese ? Locale(identifier: "zh_Hans_CN") : Locale(identifier: "en_US_POSIX")
        return String(format: template, locale: locale, arguments: args)
    }

    // MARK: - Domain Formatting

    static func modeTitle(for mode: ScrollMode) -> String {
        switch mode {
        case .linear:
            return tr("mode.linear.title")
        case .smoothRegular:
            return tr("mode.smooth_regular.title")
        case .smoothHigh:
            return tr("mode.smooth_high.title")
        }
    }

    static func modeSubtitle(for mode: ScrollMode) -> String {
        switch mode {
        case .linear:
            return tr("mode.linear.subtitle")
        case .smoothRegular:
            return tr("mode.smooth_regular.subtitle")
        case .smoothHigh:
            return tr("mode.smooth_high.subtitle")
        }
    }

    static func speedPresetTitle(for preset: ScrollSpeedPreset) -> String {
        switch preset {
        case .low:
            return tr("speed.low")
        case .medium:
            return tr("speed.medium")
        case .high:
            return tr("speed.high")
        }
    }

    static func presetDisplayName(for preset: MousePresetDescriptor) -> String {
        isChinese ? preset.displayNameZH : preset.displayNameEN
    }

    static func presetSummary(for preset: MousePresetDescriptor) -> String {
        isChinese ? preset.summaryZH : preset.summaryEN
    }

    static func launchAtLoginSummary(for status: LaunchAgentStatus) -> String {
        if status.isEnabled {
            if status.isLoadedInLaunchd, let pid = status.servicePID, pid > 0 {
                return format("launch.summary.enabled_running", pid)
            }
            if status.isLoadedInLaunchd {
                return tr("launch.summary.enabled_loaded")
            }
            return tr("launch.summary.enabled_next_login")
        } else {
            if status.isLoadedInLaunchd && status.isManagedCurrentProcess {
                return tr("launch.summary.disabled_session_active")
            }
            if status.plistExists && status.isDisabledInLaunchd {
                return tr("launch.summary.disabled_launchd")
            }
            return tr("launch.summary.off")
        }
    }

    static func conflictHint(for app: ConflictingAppInfo) -> String {
        switch app.bundleIdentifier.lowercased() {
        case "com.logi.optionsplus", "com.logi.optionsplus.agent":
            return tr("conflict.hint.optionsplus")
        case "com.lujjjh.linearmouse":
            return tr("conflict.hint.linearmouse")
        case "com.caldis.mos":
            return tr("conflict.hint.mos")
        case "com.pilotmoon.scroll-reverser":
            return tr("conflict.hint.scrollreverser")
        case "com.nuebling.mac-mouse-fix", "com.nuebling.mac-mouse-fix.helper":
            return tr("conflict.hint.other_interceptor")
        default:
            return app.warningHint.isEmpty ? tr("conflict.hint.other_interceptor") : app.warningHint
        }
    }

    // MARK: - In-Memory Fallback Tables (CLI / Unbundled Execution)

    private static let enFallback: [String: String] = [
        "app.display_name": "WheelGlide",
        "cli.json_error": "Error: Failed to serialize diagnostics report to JSON.\n",
        "cli.lock_error": "Error: Unable to acquire single-instance lock (errno %d).\n",
        "cli.unknown_flags": "Unknown command-line option(s): %@\nRun with --help to see supported options.\n",
        "cli.trace.starting": "Recording %.1fs redacted scroll trace… Roll your mouse wheel now.\n",
        "cli.trace.saved": "Saved redacted diagnostic trace to: %@\n",
        "cli.trace.error_busy": "Error: Another diagnostic trace recording is already in progress. Wait a moment and retry.\n",
        "cli.trace.error_untrusted": "Error: Accessibility permission is required to capture scroll trace events. Grant access in System Settings → Privacy & Security → Accessibility first.\n",
        "cli.trace.error_paused": "Error: WheelGlide is currently paused or its event tap is inactive. Enable WheelGlide first, then retry.\n",
        "cli.trace.error_timeout": "Error: Timed out or failed while capturing diagnostic scroll trace.\n",
        "cli.trace.error_invalid_arg": "Error: Invalid or missing argument value for %@.\n",
        "cli.trace.error_write": "Error: Failed to write diagnostic trace file: %@\n",
        "cli.help_text": """
        WheelGlide — Native macOS Mouse Wheel Smoothing & Independent Inversion

        Usage:
          %@ [options]

        Options:
          (no arguments)           Launch menu bar resident app (no Dock icon; opens Settings if already running)
          --open-settings          Launch menu bar app and immediately open Preferences & Live Monitor
          --prompt-accessibility   Launch or notify resident instance to request Accessibility permission
          --diagnose               Print hardware, installation, login item, permission & scroll config report (redacted by default)
          --status                 Alias for --diagnose
          --json                   Print structured diagnostics report as formatted JSON (redacted by default)
          --full                   Include unredacted file paths and instance identifiers with --diagnose / --status / --json
          --record-trace           Record a 3-second zero-PII scroll event trace and print JSON to stdout
          --duration <seconds>     Trace recording duration in seconds for --record-trace (0.5–10.0, default: 3.0)
          --output, -o <file>      Write --record-trace JSON output to <file> instead of stdout
          --help, -h               Show this help message and exit
        """,
        "mode.linear.title": "Crisp Steps",
        "mode.linear.subtitle": "Instant discrete steps scaled smoothly by wheel velocity, with zero coasting tail",
        "mode.smooth_regular.title": "Smooth",
        "mode.smooth_regular.subtitle": "Responsive viscous exponential decay (τ=45ms) with a crisp, snappy stop",
        "mode.smooth_high.title": "Damped Inertia",
        "mode.smooth_high.subtitle": "Fluid damped inertia curve (τ=85ms) with momentum blending and instant reverse stop",
        "mode.recommended_badge": "Recommended",
        "speed.low": "Low",
        "speed.medium": "Medium",
        "speed.high": "High",
        "launch.summary.enabled_running": "Enabled (Managed by LaunchAgent, PID %d)",
        "launch.summary.enabled_loaded": "Enabled (LaunchAgent registered)",
        "launch.summary.enabled_next_login": "Enabled (Starts automatically at next login)",
        "launch.summary.disabled_session_active": "Disabled (Current session stays active; won't launch at next login)",
        "launch.summary.disabled_launchd": "Disabled in launchd",
        "launch.summary.off": "Off",
        "menubar.a11y.active": "WheelGlide: Active",
        "menubar.a11y.recovering": "WheelGlide: Reconnecting",
        "menubar.a11y.warning": "WheelGlide: Accessibility Permission Needed",
        "menubar.a11y.paused": "WheelGlide: Paused",
        "menubar.tooltip.active": "WheelGlide: Active (%@)",
        "menubar.tooltip.recovering": "WheelGlide: Accessibility granted, restoring event tap",
        "menubar.tooltip.warning": "WheelGlide: Waiting for Accessibility permission",
        "menubar.tooltip.paused": "WheelGlide: Paused",
        "menubar.toggle.enabled": "WheelGlide Enabled",
        "menubar.toggle.paused": "WheelGlide Paused (Click to Enable)",
        "menubar.translocated": "⚠️ Running from Temporary Path — Move to /Applications…",
        "menubar.conflict_detected": "⚠️ Conflicting Scroll Tool Active (%@)…",
        "menubar.perm.trusted_active": "Accessibility Granted · Event Tap Active",
        "menubar.perm.trusted_standby": "Accessibility Granted · Engine Standby / Reconnecting",
        "menubar.perm.untrusted_prompt": "⚠️ Accessibility Not Granted — Request Permission…",
        "menubar.perm.open_settings": "Open System Accessibility Settings…",
        "menubar.perm.recheck": "Recheck Permission Now",
        "menubar.perm.troubleshoot": "Still Untrusted? Open Troubleshooting Guide…",
        "menubar.mouse.none": "External Mouse: None Detected (Trackpad Passed Through)",
        "menubar.mouse.item": "External Mouse: %@",
        "menubar.mouse.active_suffix": "%@ · Active",
        "menubar.mouse.custom_badge": "Custom Profile",
        "menubar.mouse.receiver_badge": "USB Receiver",
        "menubar.mouse.submenu.device_id": "Device ID: %@",
        "menubar.mouse.submenu.receiver_hint": "USB Receiver: Pick MX Master / Logitech G preset manually",
        "menubar.mouse.submenu.recommended": "Recommended Preset: %@",
        "menubar.mouse.submenu.presets_header": "Apply Vendor Preset",
        "menubar.mouse.submenu.clear_override": "Clear Device Override (Follow Global)",
        "menubar.multimouse.menu_title": "Active Mouse Profile: %@",
        "menubar.multimouse.ambiguous_alert": "⚠️ Multiple Mice Connected — Pin Active Profile",
        "menubar.multimouse.auto": "Auto-Detect (Fallback to Global When Ambiguous)",
        "menubar.section.mode": "Scroll Mode",
        "menubar.section.mode_device": "Scroll Mode (%@)",
        "menubar.invert": "Invert External Mouse Wheel (Keep Trackpad Natural)",
        "menubar.invert_vertical": "Invert Vertical Scroll (Keep Trackpad Natural)",
        "menubar.invert_horizontal": "Invert Horizontal Thumbwheel",
        "menubar.exclude.resume_in": "Resume WheelGlide in “%@”",
        "menubar.exclude.exclude_app": "Exclude Current App “%@”",
        "menubar.exclude.none": "Exclude Current App (No Active External App)",
        "menubar.launch.toggle": "Launch at Login",
        "menubar.launch.status": "Login Item: %@",
        "menubar.open_preferences": "Preferences & Live Monitor…",
        "menubar.quit": "Quit WheelGlide",
        "window.title": "WheelGlide — Preferences & Live Monitor",
        "window.subtitle": "Native macOS Mouse Wheel Smoothing & Independent Inversion",
        "settings.master.toggle": "Enable",
        "settings.status.paused": "Paused",
        "settings.status.untrusted": "Permission Needed",
        "settings.status.active": "Active",
        "settings.status.recovering": "Reconnecting",
        "settings.status.desc_paused": "Engine paused; event tap and frame timer are stopped",
        "settings.status.desc_untrusted": "Grant Accessibility permission below to enable external mouse scroll processing",
        "settings.status.desc_active": "Target up to %dHz · Active mode: %@",
        "settings.translocation.title": "Running from Gatekeeper Randomized Path (AppTranslocation)",
        "settings.translocation.body": "macOS mounted this downloaded app in a temporary read-only folder. Accessibility permissions and Launch at Login will break after restart. Please quit WheelGlide, move WheelGlide.app into /Applications, and relaunch.",
        "settings.translocation.open_apps": "Open /Applications in Finder",
        "settings.conflict.title": "Coexistence Notice: Overlapping Scroll Utility Detected",
        "settings.conflict.subtitle": "Running multiple scroll interceptors simultaneously can cause double direction inversion, jerky acceleration, or bypassed discrete ticks.",
        "settings.conflict.recheck": "Recheck",
        "conflict.hint.optionsplus": "Turn off “Smooth Scrolling” in Logi Options+; otherwise its continuous scroll events bypass independent wheel inversion and damping.",
        "conflict.hint.linearmouse": "Disable overlapping scroll smoothing or direction inversion for the same mouse in LinearMouse to avoid double processing.",
        "conflict.hint.mos": "Pause smooth scrolling or reverse scroll in Mos so two event taps do not interpolate the same wheel ticks.",
        "conflict.hint.scrollreverser": "Disable mouse reversal in Scroll Reverser; otherwise double inversion will cancel out.",
        "conflict.hint.other_interceptor": "Another scroll/button interceptor is running. Disable overlapping wheel smoothing and side-button mappings to prevent duplicate actions.",
        "settings.launch.title": "Launch at Login",
        "settings.launch.enabled": "On",
        "settings.launch.disabled": "Off",
        "settings.perm.banner_title": "macOS Accessibility Permission Required",
        "settings.perm.banner_body": "Intercepting discrete external mouse wheel ticks and synthesizing high-refresh smooth scroll phases requires Accessibility access. Built-in trackpad gestures are always passed through untouched.",
        "settings.perm.prompt_button": "Prompt System Authorization",
        "settings.perm.open_system_button": "Open System Settings → Accessibility",
        "settings.perm.recheck_button": "Recheck Now",
        "settings.perm.troubleshoot_disclosure": "Troubleshooting: Already enabled the toggle but still showing untrusted?",
        "settings.perm.troubleshoot_card_title": "Permission & Upgrade Troubleshooting",
        "settings.perm.troubleshoot_body": "After rebuilding locally with an ad-hoc signature or switching signing certificates, macOS tccd may retain a stale code hash for this app. The action below runs tccutil for %@ ONLY — it clears only this app's stale Accessibility entry without affecting any other apps on your Mac, then prompts again.",
        "settings.perm.reset_this_app_button": "Reset Accessibility Entry for This App Only (%@)",
        "settings.devices.title": "Connected External Mice",
        "settings.devices.refresh": "Refresh",
        "settings.devices.empty": "No external USB / Bluetooth mouse detected. Built-in trackpad retains native macOS natural scrolling and gestures.",
        "settings.devices.external_transport": "External",
        "settings.devices.buttons_fmt": "%d Buttons",
        "settings.devices.polling_fmt": "%d Hz Polling",
        "settings.devices.active_badge": "Active",
        "settings.devices.custom_badge": "Custom Profile",
        "settings.devices.receiver_badge": "Receiver",
        "settings.devices.configure_button": "Configure",
        "settings.devices.editing_button": "Editing",
        "settings.devices.presets_menu": "Presets",
        "settings.devices.recommended_fmt": "Recommended: %@",
        "settings.devices.apply_recommended": "Apply Preset",
        "settings.devices.applied_preset_fmt": "Preset: %@",
        "settings.devices.applied_preset_custom_fmt": "Preset: %@ (Customized)",
        "settings.devices.receiver_hint": "Connected via USB wireless receiver (Bolt / Unifying): macOS exposes the receiver ID without invasive HID channel opening. You can manually pick MX Master or Logitech G from Presets.",
        "settings.multimouse.ambiguous_title": "Multiple External Mice with Different Profiles Detected",
        "settings.multimouse.ambiguous_body": "macOS scroll events do not carry per-device hardware IDs without Input Monitoring privileges. WheelGlide is safely using Global Default — select a mouse below to pin its profile while multiple mice stay connected.",
        "settings.multimouse.multi_connected_title": "Multiple External Mice Connected",
        "settings.multimouse.multi_connected_body": "All connected mice currently share matching scroll settings. You can pin a specific mouse below if you want to customize it independently.",
        "settings.multimouse.pinned_title": "Active Profile Pinned to Specific Mouse",
        "settings.multimouse.pinned_body": "Scroll physics currently use the pinned device profile below whenever that mouse is connected.",
        "settings.multimouse.picker_label": "Active Profile",
        "settings.multimouse.auto_option": "Automatic (Single-Mouse Match)",
        "settings.multimouse.reset_auto": "Switch to Auto",
        "settings.profile.target_label": "Profile Target",
        "settings.profile.global_default": "Global Default (All Uncustomized Mice)",
        "settings.profile.global_short": "Global Default",
        "settings.profile.offline_fmt": "Saved Device (%@ · Disconnected)",
        "settings.profile.badge_custom": "Custom Profile",
        "settings.profile.badge_inheriting": "Following Global",
        "settings.profile.clear_override": "Clear Device Override (Follow Global)",
        "settings.profile.clear_override_short": "Follow Global",
        "settings.profile.vendor_presets": "Vendor Presets",
        "settings.profile.vendor_presets_apply_global": "Apply Preset to Global Default",
        "settings.profile.vendor_presets_apply_device": "Apply Preset to Selected Mouse",
        "settings.profile.scope_hint_global": "Editing Global Default settings shared by any external mouse without a per-device override.",
        "settings.profile.scope_hint_device_custom": "Editing independent profile for %@ — overrides Global Default when this mouse is active.",
        "settings.profile.scope_hint_device_inherit": "%@ currently follows Global Default. Adjusting any control or preset below creates an independent profile for it.",
        "settings.feel.section_title": "Scroll Direction & Physics",
        "settings.feel.invert_title": "Invert External Mouse Scroll Direction",
        "settings.feel.invert_subtitle": "Pull wheel down = scroll page down; built-in trackpad & Magic Mouse natural scrolling stay untouched",
        "settings.feel.invert_vertical_title": "Invert Vertical Scroll",
        "settings.feel.invert_vertical_subtitle": "Pull wheel down = scroll page down; Shift + vertical wheel horizontal pan follows this direction, while built-in trackpad natural scrolling stays untouched",
        "settings.feel.invert_horizontal_title": "Invert Horizontal Thumbwheel",
        "settings.feel.invert_horizontal_subtitle": "Off by default; independently flips physical horizontal wheels and thumbwheels (such as Logitech MX Master)",
        "settings.feel.mode_heading": "Smooth Scroll Mode",
        "settings.feel.speed_preset": "Base Speed Preset",
        "settings.feel.step_multiplier": "Step Size Multiplier",
        "settings.feel.reset_defaults": "Reset Feel",
        "settings.feel.advanced_heading": "Fine-Tuning",
        "settings.feel.precise_title": "Precise Low-Speed Ticks",
        "settings.feel.precise_subtitle": "Reduces displacement on single slow wheel notches for line-by-line code and text positioning",
        "settings.feel.freespin_adaptive_title": "Free-Spin Adaptive Damping (MagSpeed Anti-Double-Inertia)",
        "settings.feel.freespin_adaptive_subtitle": "Automatically tightens coasting tails during sustained high-speed free-spin (e.g. Logitech MagSpeed) and stops cleanly on finger catch, while keeping 3–6 notch flicks fluid",
        "settings.feel.flywheel_title": "Rapid-Spin Momentum Boost",
        "settings.feel.flywheel_subtitle": "Applies bounded momentum gain on fast consecutive spins (up to 3.0x, capped at 2.5× viewport; keep off for free-spinning wheels)",
        "settings.feel.reverse_stop_title": "Instant Stop on Reverse Notch",
        "settings.feel.reverse_stop_subtitle": "Halts coasting inertia immediately on a single opposite notch and seals app-level momentum",
        "settings.modifiers.section_title": "Modifier Keys & Mouse Side Buttons",
        "settings.modifiers.shift_title": "Shift + Wheel: Horizontal Scroll",
        "settings.modifiers.shift_subtitle": "Hold Shift while scrolling vertically to pan horizontally across wide tables and timelines",
        "settings.modifiers.option_title": "Option + Wheel: Pixel-Level Fine Scroll",
        "settings.modifiers.option_subtitle": "Hold Option while scrolling for ultra-fine pixel-step adjustments",
        "settings.modifiers.control_title": "Control + Wheel: Half-Page Fast Scroll",
        "settings.modifiers.control_subtitle": "Hold Control while scrolling to jump rapidly across long documents based on display height",
        "settings.modifiers.command_title": "Command + Wheel: App Zoom (⌘+ / ⌘-)",
        "settings.modifiers.command_subtitle": "Hold Command while scrolling vertically to send standard zoom shortcuts",
        "settings.modifiers.side_title": "Mouse Side Buttons (Button 4/5): Back / Forward",
        "settings.modifiers.side_subtitle": "Maps ⌘[/⌘] in Finder/Safari/Preview, ⌥⌘[/⌥⌘] in Notes/Freeform, and ⌃⌘←/⌃⌘→ in Xcode; passes through elsewhere",
        "settings.exclude.section_title": "Per-App Exclusion (Pass-Through)",
        "settings.exclude.description": "Excluded apps bypass wheel smoothing, direction inversion, and side-button mapping completely (ideal for 3D CAD or games).",
        "settings.exclude.already_excluded_fmt": "Excluded “%@”",
        "settings.exclude.exclude_recent_fmt": "Exclude Previous App (%@)",
        "settings.exclude.exclude_recent_empty": "Exclude Previous Frontmost App",
        "settings.exclude.choose_app": "Choose App (.app)…",
        "settings.exclude.none": "No excluded apps; scroll processing is active across all applications.",
        "settings.exclude.remove": "Remove",
        "settings.exclude.panel_title": "Choose Application(s) to Exclude",
        "settings.exclude.panel_message": "Selected apps will receive unmodified macOS wheel and side-button events",
        "settings.exclude.panel_prompt": "Exclude",
        "telemetry.title": "Live Scroll Event Monitor",
        "telemetry.clear": "Clear",
        "telemetry.subtitle": "Rate-limited sampling only while this window is visible; sleeps automatically when closed or occluded.",
        "telemetry.counter.intercepted": "External Mouse · Processed",
        "telemetry.counter.passthrough": "Trackpad / Excluded · Native",
        "telemetry.empty.title": "Waiting for mouse wheel or trackpad events…",
        "telemetry.empty.subtitle": "Roll your external mouse wheel or swipe with two fingers on the trackpad\nto compare processed pixel deltas against native pass-through.",
        "telemetry.badge.continuous": "Trackpad / Continuous · Native",
        "telemetry.badge.excluded": "Excluded App · Bypassed",
        "telemetry.badge.processed": "External Mouse · Processed",
        "telemetry.delta.continuous_x": "X: %@pt -> Native",
        "telemetry.delta.continuous_y": "Y: %@pt -> Native",
        "telemetry.delta.excluded_x": "H-raw %@ -> Bypassed",
        "telemetry.delta.excluded_xy": "raw (%@, %@) -> Bypassed",
        "telemetry.delta.excluded_y": "raw %@ -> Bypassed",
        "telemetry.delta.processed_x": "H-raw %@ -> %@",
        "telemetry.delta.processed_xy": "V:%@ H:%@ -> V:%@ H:%@",
        "telemetry.delta.processed_y": "raw %@ -> %@",
        "telemetry.trace.section_title": "Diagnostic Event Trace",
        "telemetry.trace.record_button": "Record 3s Diagnostic Trace",
        "telemetry.trace.re_record_button": "Re-record",
        "telemetry.trace.recording_status_fmt": "Recording trace… %.1fs left",
        "telemetry.trace.recording_hint": "Roll your mouse wheel or thumbwheel now to capture timing and phase behavior.",
        "telemetry.trace.stop_early": "Stop Early",
        "telemetry.trace.ready_fmt": "Redacted trace ready (%@)",
        "telemetry.trace.copy_json": "Copy Redacted JSON (for GitHub Issue)",
        "telemetry.trace.copied_feedback": "Copied Redacted JSON!",
        "telemetry.trace.save_json": "Save .json File…",
        "telemetry.trace.privacy_note": "100% zero-PII JSON: contains no file paths, usernames, app names, or window/cursor privacy data.",
        "telemetry.trace.inactive_hint": "Enable WheelGlide and grant Accessibility permission first to record live wheel traces.",
        "telemetry.trace.save_panel_title": "Save Redacted Diagnostic Trace",
        "telemetry.trace.save_panel_message": "Export zero-PII scroll event trace JSON for bug reports or deterministic replay",
        "telemetry.trace.save_error_fmt": "Failed to save file: %@"
    ]

    private static let zhHansFallback: [String: String] = [
        "app.display_name": "WheelGlide",
        "cli.json_error": "错误：无法将诊断报告序列化为 JSON。\n",
        "cli.lock_error": "错误：无法获取单实例运行锁（errno %d）。\n",
        "cli.unknown_flags": "未知命令行选项: %@\n请使用 --help 查看支持的选项。\n",
        "cli.trace.starting": "正在录制 %.1f 秒脱敏滚轮事件轨迹… 请现在拨动外接鼠标滚轮。\n",
        "cli.trace.saved": "已将脱敏排障轨迹保存至：%@\n",
        "cli.trace.error_busy": "错误：当前已有另一项排障轨迹录制正在进行中，请稍候再试。\n",
        "cli.trace.error_untrusted": "错误：录制滚轮轨迹需要 macOS「辅助功能」权限，请先在「系统设置 -> 隐私与安全性 -> 辅助功能」中完成授权。\n",
        "cli.trace.error_paused": "错误：当前常驻 WheelGlide 处于暂停或待机状态，请先启用引擎后再录制轨迹。\n",
        "cli.trace.error_timeout": "错误：滚轮排障轨迹录制超时或未能生成有效数据。\n",
        "cli.trace.error_invalid_arg": "错误：选项 %@ 缺少参数或数值无效。\n",
        "cli.trace.error_write": "错误：无法写入轨迹文件：%@\n",
        "cli.help_text": """
        WheelGlide — 原生 macOS 鼠标滚轮平滑与独立反转工具

        用法:
          %@ [选项]

        命令行选项:
          (无参数)                 启动菜单栏常驻应用（无 Dock 图标；若已有常驻实例则唤醒其设置窗口）
          --open-settings          启动菜单栏应用并立即打开「偏好设置与实时监视器」窗口
          --prompt-accessibility   启动或通知常驻实例立即发起「辅助功能」系统授权提示
          --diagnose               输出硬件、安装位置、登录自启、权限与滚轮配置诊断摘要（默认自动脱敏路径）
          --status                 等同于 --diagnose
          --json                   以格式化 JSON 输出结构化诊断报告（默认自动脱敏路径）
          --full                   配合 --diagnose / --status / --json 展开未脱敏的完整本机路径与实例标识
          --record-trace           录制 3 秒零隐私滚轮事件排障轨迹并向标准输出打印脱敏 JSON
          --duration <秒>          指定 --record-trace 录制时长（0.5–10.0 秒，默认 3.0 秒）
          --output, -o <文件>      将 --record-trace 生成的脱敏 JSON 保存到指定文件
          --help, -h               显示本帮助信息并退出
        """,
        "mode.linear.title": "即时步进",
        "mode.linear.subtitle": "剥离系统非线性跳变加速，按拨速曲线即时步进，无惯性滑行尾迹",
        "mode.smooth_regular.title": "常规顺滑",
        "mode.smooth_regular.subtitle": "短时间常数粘性指数衰减（τ=45ms），跟手干脆、收尾利落",
        "mode.smooth_high.title": "阻尼惯性",
        "mode.smooth_high.subtitle": "舒展阻尼惯性曲线（τ=85ms），支持同向动量衔接与反向一格急停",
        "mode.recommended_badge": "推荐",
        "speed.low": "低速",
        "speed.medium": "中速",
        "speed.high": "高速",
        "launch.summary.enabled_running": "已开启（LaunchAgent 托管运行中，PID %d）",
        "launch.summary.enabled_loaded": "已开启（LaunchAgent 已注册就绪）",
        "launch.summary.enabled_next_login": "已开启（下次登录时由 launchd 自动启动）",
        "launch.summary.disabled_session_active": "已关闭（当前会话保持运行，下次登录不再自启）",
        "launch.summary.disabled_launchd": "已关闭（launchd 登录项已禁用）",
        "launch.summary.off": "未开启",
        "menubar.a11y.active": "WheelGlide：运行中",
        "menubar.a11y.recovering": "WheelGlide：恢复连接中",
        "menubar.a11y.warning": "WheelGlide：待辅助功能授权",
        "menubar.a11y.paused": "WheelGlide：已暂停",
        "menubar.tooltip.active": "WheelGlide：运行中（%@）",
        "menubar.tooltip.recovering": "WheelGlide：辅助功能已授权，正在恢复事件通道",
        "menubar.tooltip.warning": "WheelGlide：等待辅助功能权限授权",
        "menubar.tooltip.paused": "WheelGlide：已暂停",
        "menubar.toggle.enabled": "已启用 WheelGlide",
        "menubar.toggle.paused": "WheelGlide 已暂停（点击启用）",
        "menubar.translocated": "⚠️ 当前位于临时隔离路径 — 请移入 /Applications 运行…",
        "menubar.conflict_detected": "⚠️ 检测到冲突滚轮工具（%@）…",
        "menubar.perm.trusted_active": "辅助功能已授权 · 拦截引擎活跃",
        "menubar.perm.trusted_standby": "辅助功能已授权 · 引擎待机/重连中",
        "menubar.perm.untrusted_prompt": "⚠️ 辅助功能未授权 — 点击弹出授权提示…",
        "menubar.perm.open_settings": "打开系统「辅助功能」设置…",
        "menubar.perm.recheck": "立即重新检测权限状态",
        "menubar.perm.troubleshoot": "已开启仍无效？打开权限排障向导…",
        "menubar.mouse.none": "外接鼠标：未检测到设备（触控板原生透传）",
        "menubar.mouse.item": "外接鼠标：%@",
        "menubar.mouse.active_suffix": "%@ · 当前生效",
        "menubar.mouse.custom_badge": "独立配置",
        "menubar.mouse.receiver_badge": "无线接收器",
        "menubar.mouse.submenu.device_id": "硬件标识：%@",
        "menubar.mouse.submenu.receiver_hint": "接收器连接：可手动点选 MX Master 或 Logitech G 预设",
        "menubar.mouse.submenu.recommended": "推荐预设：%@（一键套用）",
        "menubar.mouse.submenu.presets_header": "套用主流鼠标预设",
        "menubar.mouse.submenu.clear_override": "清除设备覆盖（恢复跟随全局）",
        "menubar.multimouse.menu_title": "多鼠配置锁定：%@",
        "menubar.multimouse.ambiguous_alert": "⚠️ 多鼠标配置冲突 — 点击指定生效设备",
        "menubar.multimouse.auto": "自动识别（多鼠差异时回退全局默认）",
        "menubar.section.mode": "滚动模式",
        "menubar.section.mode_device": "滚动模式（%@）",
        "menubar.invert": "反转外接鼠标滚轮方向（保留触控板自然滚动）",
        "menubar.invert_vertical": "反转垂直滚轮方向（保留触控板自然滚动）",
        "menubar.invert_horizontal": "反转水平滚轮（拇指轮）方向",
        "menubar.exclude.resume_in": "在「%@」中恢复 WheelGlide",
        "menubar.exclude.exclude_app": "排除当前应用「%@」",
        "menubar.exclude.none": "排除当前应用（暂无外部活跃应用）",
        "menubar.launch.toggle": "登录时自动启动",
        "menubar.launch.status": "自启状态：%@",
        "menubar.open_preferences": "打开设置与实时监视器…",
        "menubar.quit": "退出 WheelGlide",
        "window.title": "WheelGlide — 偏好设置与实时监视器",
        "window.subtitle": "原生 macOS 鼠标滚轮平滑与独立反转工具",
        "settings.master.toggle": "启用",
        "settings.status.paused": "已暂停",
        "settings.status.untrusted": "待辅助功能授权",
        "settings.status.active": "运行中",
        "settings.status.recovering": "连接恢复中",
        "settings.status.desc_paused": "引擎已暂停，事件监听与后台帧定时器均已停止",
        "settings.status.desc_untrusted": "请完成下方辅助功能授权以启用外接鼠标滚轮处理",
        "settings.status.desc_active": "最高目标帧率 %dHz · 当前模式：%@",
        "settings.translocation.title": "当前运行在系统隔离临时目录（AppTranslocation）",
        "settings.translocation.body": "macOS 将未移动的下载应用挂载到了随机只读路径运行，这会导致重启后「辅助功能」授权失效且无法稳定登录自启。请先退出应用，将 WheelGlide.app 移入 /Applications（应用程序）文件夹后再打开。",
        "settings.translocation.open_apps": "在访达中打开 /Applications",
        "settings.conflict.title": "共存提示：检测到其他滚轮处理工具正在运行",
        "settings.conflict.subtitle": "同时运行多个滚轮事件拦截器可能导致滚动方向双重翻转、位移叠加暴冲或独立反转被绕过。",
        "settings.conflict.recheck": "重新检测",
        "conflict.hint.optionsplus": "建议在 Logi Options+ 中关闭「平滑滚动」，否则其发出的连续相位事件会绕过外接鼠标独立反转与阻尼计算。",
        "conflict.hint.linearmouse": "建议在 LinearMouse 中关闭针对同一鼠标的滚动平滑或方向反转，避免双重翻转或位移叠加。",
        "conflict.hint.mos": "建议在 Mos 中暂停平滑滚动或方向反转，避免两个事件拦截器同时插值同一滚轮刻度。",
        "conflict.hint.scrollreverser": "建议关闭 Scroll Reverser 的鼠标反转开关，否则两次方向取反会相互抵消。",
        "conflict.hint.other_interceptor": "检测到另一款滚轮/侧键拦截工具正在运行，建议关闭重叠的滚轮平滑与侧键映射以免双重触发。",
        "settings.launch.title": "登录时自动启动",
        "settings.launch.enabled": "已开启",
        "settings.launch.disabled": "未开启",
        "settings.perm.banner_title": "尚未获得 macOS「辅助功能」权限",
        "settings.perm.banner_body": "拦截外接鼠标离散滚轮并合成高帧率平滑滚动相位需要辅助功能权限。授权后引擎将自动激活，内置触控板与 Magic Mouse 事件始终原样透传。",
        "settings.perm.prompt_button": "弹出系统授权提示",
        "settings.perm.open_system_button": "打开系统设置 -> 辅助功能",
        "settings.perm.recheck_button": "立即重新检测",
        "settings.perm.troubleshoot_disclosure": "权限排障：已在系统设置中打开开关仍提示未授权？",
        "settings.perm.troubleshoot_card_title": "权限与本地重编排障",
        "settings.perm.troubleshoot_body": "在无公证自编译（ad-hoc 签名）覆盖升级或切换签名证书后，系统 tccd 可能缓存了旧版代码哈希导致开关失效。下方操作仅对当前应用（%@）执行定向重置，绝不会清空或影响本机其他软件的辅助功能授权，重置后将自动重新发起授权请求。",
        "settings.perm.reset_this_app_button": "仅重置当前应用的辅助功能授权记录（%@）",
        "settings.devices.title": "已接入外接鼠标硬件",
        "settings.devices.refresh": "刷新设备",
        "settings.devices.empty": "当前未检测到外接 USB / 蓝牙鼠标。内置触控板保持系统原生自然滚动与手势。",
        "settings.devices.external_transport": "外部通道",
        "settings.devices.buttons_fmt": "%d 键",
        "settings.devices.polling_fmt": "%d Hz 回报率",
        "settings.devices.active_badge": "当前生效",
        "settings.devices.custom_badge": "独立配置",
        "settings.devices.receiver_badge": "接收器",
        "settings.devices.configure_button": "独立配置",
        "settings.devices.editing_button": "正在编辑",
        "settings.devices.presets_menu": "套用预设",
        "settings.devices.recommended_fmt": "推荐预设：%@",
        "settings.devices.apply_recommended": "一键套用",
        "settings.devices.applied_preset_fmt": "已用预设：%@",
        "settings.devices.applied_preset_custom_fmt": "已用预设：%@（已微调）",
        "settings.devices.receiver_hint": "通过罗技 Bolt / Unifying 等无线接收器接入时，免权限模式下仅暴露接收器 ID；可在预设菜单手动选择 MX Master 或 Logitech G 等预设。",
        "settings.multimouse.ambiguous_title": "检测到多只不同配置的外接鼠标同时接入",
        "settings.multimouse.ambiguous_body": "macOS 公开滚轮事件不携带物理设备序列号（免输入监控权限）。当前已安全回退至「全局默认」，你可在下方一键指定当前优先使用哪只鼠标的配置：",
        "settings.multimouse.multi_connected_title": "已同时接入多只外接鼠标",
        "settings.multimouse.multi_connected_body": "当前接入的多只鼠标滚轮参数一致；如需单独定制并固定使用其中某只鼠标的配置，可在下方锁定：",
        "settings.multimouse.pinned_title": "已手动指定当前生效的鼠标配置",
        "settings.multimouse.pinned_body": "当所选鼠标在线时，引擎将固定套用该设备的滚轮参数；也可随时切回自动识别。",
        "settings.multimouse.picker_label": "生效配置源",
        "settings.multimouse.auto_option": "自动识别（单鼠自动匹配）",
        "settings.multimouse.reset_auto": "切回自动",
        "settings.profile.target_label": "配置作用范围",
        "settings.profile.global_default": "全局默认（所有未单独定制的鼠标）",
        "settings.profile.global_short": "全局默认",
        "settings.profile.offline_fmt": "已存设备（%@ · 未连接）",
        "settings.profile.badge_custom": "独立配置",
        "settings.profile.badge_inheriting": "跟随全局",
        "settings.profile.clear_override": "清除设备覆盖恢复跟随全局",
        "settings.profile.clear_override_short": "恢复跟随全局",
        "settings.profile.vendor_presets": "主流鼠标预设",
        "settings.profile.vendor_presets_apply_global": "将预设套用至全局默认",
        "settings.profile.vendor_presets_apply_device": "将预设套用至当前鼠标",
        "settings.profile.scope_hint_global": "当前正在编辑「全局默认」参数，对所有未单独定制覆盖的外接鼠标生效。",
        "settings.profile.scope_hint_device_custom": "当前正在编辑 %@ 的独立配置，该鼠标生效时将自动覆盖全局默认参数。",
        "settings.profile.scope_hint_device_inherit": "%@ 当前跟随全局默认；调整下方任意开关、滑块或套用预设将自动为其创建独立配置。",
        "settings.feel.section_title": "滚动方向与手感核心",
        "settings.feel.invert_title": "反转外接鼠标滚轮方向",
        "settings.feel.invert_subtitle": "鼠标下拨 = 页面下滚；内置触控板与 Magic Mouse 自然滚动保持开启且不受影响",
        "settings.feel.invert_vertical_title": "反转垂直滚轮方向",
        "settings.feel.invert_vertical_subtitle": "鼠标下拨 = 页面下滚；Shift + 垂直滚轮横移同样跟随此方向，内置触控板与 Magic Mouse 自然滚动不受影响",
        "settings.feel.invert_horizontal_title": "反转水平滚轮（拇指轮）方向",
        "settings.feel.invert_horizontal_subtitle": "默认关闭，适配罗技 MX Master 等独立物理水平滚轮 / 拇指轮的左右滚动方向",
        "settings.feel.mode_heading": "平滑滚动模式",
        "settings.feel.speed_preset": "基础速度档位",
        "settings.feel.step_multiplier": "步长倍率",
        "settings.feel.reset_defaults": "恢复默认手感",
        "settings.feel.advanced_heading": "进阶物理手感",
        "settings.feel.precise_title": "慢拨精准模式",
        "settings.feel.precise_subtitle": "慢速逐格轻拨时压低起步像素，方便逐行阅读与代码精确定位",
        "settings.feel.freespin_adaptive_title": "无极飞轮自适应短阻尼（MagSpeed 防双重惯性）",
        "settings.feel.freespin_adaptive_subtitle": "识别罗技 MagSpeed 等高速自由飞轮并平滑收紧阻尼尾迹，配合手指按停快速收敛消除双重惯性过冲，同时保留普通 3–6 格拨动的丝滑尾迹",
        "settings.feel.flywheel_title": "连续快刷动量提速",
        "settings.feel.flywheel_subtitle": "连续快速刷轮时温和叠加动量增益（最高 3.0x，总行程封顶 2.5 倍视口高度；罗技自由飞轮鼠标建议保持关闭）",
        "settings.feel.reverse_stop_title": "反向拨动一格瞬间急停",
        "settings.feel.reverse_stop_subtitle": "惯性滑行途中反方向轻拨一格立即刹停，并闭合浏览器 / 编辑器自发惯性",
        "settings.modifiers.section_title": "修饰键与鼠标侧键增强",
        "settings.modifiers.shift_title": "Shift + 滚轮：横向滚动",
        "settings.modifiers.shift_subtitle": "按住 Shift 拨动垂直滚轮时自动映射为水平滚动（适用于宽表格与时间轴）",
        "settings.modifiers.option_title": "Option + 滚轮：像素级微调",
        "settings.modifiers.option_subtitle": "按住 Option 拨动滚轮时临时切入超小步长精准微调模式",
        "settings.modifiers.control_title": "Control + 滚轮：半屏快滚",
        "settings.modifiers.control_subtitle": "按住 Control 拨动滚轮时按指针所在屏幕高度执行大幅快滚",
        "settings.modifiers.command_title": "Command + 滚轮：应用缩放 (⌘+ / ⌘-)",
        "settings.modifiers.command_subtitle": "按住 Command 拨动垂直滚轮时发送标准缩放快捷键",
        "settings.modifiers.side_title": "鼠标侧键（Button 4/5）：按应用前进 / 后退",
        "settings.modifiers.side_subtitle": "为 Finder/Safari/预览 等映射 ⌘[/⌘]，备忘录/无边记映射 ⌥⌘[/⌥⌘]，Xcode 映射导航后退/前进 ⌃⌘←/⌃⌘→；其余应用原样放行",
        "settings.exclude.section_title": "按应用排除（原样放行）",
        "settings.exclude.description": "加入排除列表的应用将完全跳过滚轮平滑、方向反转与侧键映射，保持系统原始输入行为（适合 3D 建模或游戏）。",
        "settings.exclude.already_excluded_fmt": "已排除「%@」",
        "settings.exclude.exclude_recent_fmt": "排除上一个前台应用（%@）",
        "settings.exclude.exclude_recent_empty": "排除上一个前台应用",
        "settings.exclude.choose_app": "选择应用 (.app)…",
        "settings.exclude.none": "当前未排除任何应用，滚轮平滑与反转对全部应用生效。",
        "settings.exclude.remove": "移除",
        "settings.exclude.panel_title": "选择要排除的应用程序",
        "settings.exclude.panel_message": "选中的应用将保持系统原始滚轮与侧键行为",
        "settings.exclude.panel_prompt": "加入排除",
        "telemetry.title": "实时滚轮事件监视器",
        "telemetry.clear": "清空记录",
        "telemetry.subtitle": "仅在本窗口可见期间限频采样渲染，关闭或完全遮挡自动休眠。",
        "telemetry.counter.intercepted": "外接鼠标 · 累计处理",
        "telemetry.counter.passthrough": "触控板/排除 · 原生透传",
        "telemetry.empty.title": "等待滚轮或触控板事件…",
        "telemetry.empty.subtitle": "上下拨动外接鼠标滚轮或双指滑动触控板，\n此处将实时对比「目标处理位移」与「原生透传」。",
        "telemetry.badge.continuous": "触控板/连续 · 原生透传",
        "telemetry.badge.excluded": "排除应用 · 原生放行",
        "telemetry.badge.processed": "外接鼠标 · 已平滑",
        "telemetry.delta.continuous_x": "X: %@pt -> 原样透传",
        "telemetry.delta.continuous_y": "Y: %@pt -> 原样透传",
        "telemetry.delta.excluded_x": "横向 raw %@ -> 排除跳过",
        "telemetry.delta.excluded_xy": "raw (%@, %@) -> 排除跳过",
        "telemetry.delta.excluded_y": "raw %@ -> 排除跳过",
        "telemetry.delta.processed_x": "横向 raw %@ -> %@",
        "telemetry.delta.processed_xy": "纵向:%@ 横向:%@ -> 纵向:%@ 横向:%@",
        "telemetry.delta.processed_y": "raw %@ -> %@",
        "telemetry.trace.section_title": "排障事件轨迹录制",
        "telemetry.trace.record_button": "录制 3 秒排障轨迹",
        "telemetry.trace.re_record_button": "重新录制",
        "telemetry.trace.recording_status_fmt": "正在录制滚轮轨迹… 剩余 %.1f 秒",
        "telemetry.trace.recording_hint": "请现在拨动鼠标主滚轮或拇指横轮以复现并采集相位轨迹…",
        "telemetry.trace.stop_early": "提前结束",
        "telemetry.trace.ready_fmt": "脱敏轨迹已生成（%@）",
        "telemetry.trace.copy_json": "复制脱敏 JSON（用于 GitHub Issue）",
        "telemetry.trace.copied_feedback": "已复制脱敏 JSON！",
        "telemetry.trace.save_json": "保存 .json 文件…",
        "telemetry.trace.privacy_note": "100% 零隐私采集：不含任何文件路径、用户名、应用名或窗口/光标隐私信息。",
        "telemetry.trace.inactive_hint": "请先启用 WheelGlide 并完成辅助功能授权后再录制实时排障轨迹。",
        "telemetry.trace.save_panel_title": "保存脱敏排障事件轨迹",
        "telemetry.trace.save_panel_message": "导出不含任何路径、用户名或窗口隐私信息的滚轮轨迹 JSON（可用于 GitHub Issue）",
        "telemetry.trace.save_error_fmt": "保存文件失败：%@"
    ]
}

enum AppEnvironmentInspector {
    /// 检测当前进程是否处于 macOS Gatekeeper AppTranslocation 随机只读隔离挂载路径
    static var isAppTranslocated: Bool {
        if Bundle.main.bundlePath.contains("/AppTranslocation/") {
            return true
        }
        let runtimePaths = SingleInstanceCoordinator.currentExecutableAndBundlePaths()
        return runtimePaths.bundlePath.contains("/AppTranslocation/")
            || runtimePaths.executablePath.contains("/AppTranslocation/")
    }

    @MainActor
    static func openApplicationsFolderInFinder() {
        let appsURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        NSWorkspace.shared.open(appsURL)
    }
}
