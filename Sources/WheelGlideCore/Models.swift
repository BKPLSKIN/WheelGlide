import AppKit
import Foundation

// MARK: - 应用统一身份与双语环境判定

public enum AppIdentity {
    public static let defaultBundleID = "io.github.wheelglide.app"
    public static let appSupportDirectoryName = "WheelGlide"
    public static let appBundleName = "WheelGlide.app"
    public static let executableName = "WheelGlide"

    /// 动态解析当前运行实例的 Bundle Identifier：
    /// 1. 优先支持环境变量 `WHEELGLIDE_BUNDLE_ID` 显式覆盖（便于 CLI / CI 测试注入）；
    /// 2. 读取应用包 `Bundle.main.bundleIdentifier`（过滤 SwiftPM / XCTest 测试宿主标识符）；
    /// 3. 回退至开源默认标识 `io.github.wheelglide.app`。
    public static var currentBundleID: String {
        if let envID = ProcessInfo.processInfo.environment["WHEELGLIDE_BUNDLE_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envID.isEmpty
        {
            return envID
        }
        if let mainID = Bundle.main.bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !mainID.isEmpty,
           !mainID.hasPrefix("com.apple.dt."),
           !mainID.hasPrefix("org.swift.")
        {
            return mainID
        }
        return defaultBundleID
    }

    /// 按 `WHEELGLIDE_LANG` -> `LC_ALL` -> `LC_MESSAGES` -> `LANG` 顺序解析显式语言环境变量：
    /// - 忽略 `C` / `C.UTF-8` / `POSIX` / `UTF-8` 等中性编码占位值（返回 `nil` 以回退系统首选语言）；
    /// - 匹配 `zh*` 返回 `true`（简体中文），匹配 `en*` 或其他明确 ISO 语言主码返回 `false`（英文）。
    public static func parseExplicitChinesePreference(
        fromEnvironment environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool? {
        let orderedKeys = ["WHEELGLIDE_LANG", "LC_ALL", "LC_MESSAGES", "LANG"]
        for key in orderedKeys {
            guard let rawValue = environment[key] else { continue }
            if let resolved = parseLocaleTagForChinesePreference(rawValue) {
                return resolved
            }
        }
        return nil
    }

    /// 解析单个 POSIX / BCP-47 语言标签；若为空串或 `C`/`C.UTF-8`/`POSIX`/`UTF-8` 等中性值则返回 `nil`
    public static func parseLocaleTagForChinesePreference(_ rawTag: String) -> Bool? {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        // 剥离 `.UTF-8` 等字符集后缀与 `@modifier` 修饰符
        let withoutModifier = trimmed.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        let baseLocale = withoutModifier.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? withoutModifier

        let neutralTokens: Set<String> = ["c", "posix", "utf-8", "utf8", "ascii", "us-ascii"]
        if baseLocale.isEmpty || neutralTokens.contains(baseLocale) || neutralTokens.contains(trimmed) {
            return nil
        }

        // 提取首段语言主码（如 zh_CN -> zh, zh-Hans-SG -> zh, en_US -> en）
        let primarySubtag = baseLocale
            .split(whereSeparator: { $0 == "_" || $0 == "-" })
            .first
            .map(String.init) ?? baseLocale

        guard primarySubtag.count >= 2,
              primarySubtag.count <= 3,
              !neutralTokens.contains(primarySubtag),
              primarySubtag.unicodeScalars.allSatisfy({ CharacterSet.lowercaseLetters.contains($0) })
        else {
            return nil
        }

        return primarySubtag == "zh"
    }

    /// 综合环境变量、应用 Bundle 首选本地化与系统语言列表判定是否使用简体中文
    public static func resolvePrefersChinese(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundlePreferredLocalizations: [String]? = (Bundle.main.bundlePath.hasSuffix(".app") ? Bundle.main.preferredLocalizations : nil),
        systemPreferredLanguages: [String] = Locale.preferredLanguages
    ) -> Bool {
        if let explicit = parseExplicitChinesePreference(fromEnvironment: environment) {
            return explicit
        }
        if let bundleLocs = bundlePreferredLocalizations {
            for item in bundleLocs {
                let lower = item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if lower.hasPrefix("zh") { return true }
                if lower.hasPrefix("en") { return false }
            }
        }
        if let primary = systemPreferredLanguages.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           primary.hasPrefix("zh")
        {
            return true
        }
        return false
    }

    /// 根据显式环境变量（忽略 `C.UTF-8` 等占位值）或系统首选语言自动选择简中 / 英文展示
    public static var prefersChineseLocale: Bool {
        resolvePrefersChinese()
    }
}

// MARK: - 滚动模式与速度档位

public enum ScrollMode: String, Codable, CaseIterable, Sendable {
    case linear         // 即时步进 / Crisp Steps
    case smoothRegular  // 常规顺滑 / Smooth
    case smoothHigh     // 阻尼惯性 / Damped Inertia

    public func localizedDisplayName(chinese: Bool = AppIdentity.prefersChineseLocale) -> String {
        if chinese {
            switch self {
            case .linear:
                return "即时步进"
            case .smoothRegular:
                return "常规顺滑"
            case .smoothHigh:
                return "阻尼惯性"
            }
        } else {
            switch self {
            case .linear:
                return "Crisp Steps"
            case .smoothRegular:
                return "Smooth"
            case .smoothHigh:
                return "Damped Inertia"
            }
        }
    }

    public var displayName: String {
        localizedDisplayName()
    }

    public func localizedSubtitle(chinese: Bool = AppIdentity.prefersChineseLocale) -> String {
        if chinese {
            switch self {
            case .linear:
                return "剥离系统非线性加速，每格确定性步长直达，无滑行尾迹"
            case .smoothRegular:
                return "短时间常数粘性指数收敛（τ=45ms），跟手干脆不拖沓"
            case .smoothHigh:
                return "舒展粘性阻尼惯性（τ=85ms）与原生手势相位闭合，支持反向一格急停"
            }
        } else {
            switch self {
            case .linear:
                return "Removes system acceleration for deterministic per-notch steps with zero coasting"
            case .smoothRegular:
                return "Short-tau viscous decay (τ=45ms) for responsive, low-latency pixel smoothing"
            case .smoothHigh:
                return "Extended viscous damping (τ=85ms) with native gesture phases and instant reverse stop"
            }
        }
    }

    public var subtitle: String {
        localizedSubtitle()
    }
}

public enum ScrollSpeedPreset: String, Codable, CaseIterable, Sendable {
    case low
    case medium
    case high

    public func localizedDisplayName(chinese: Bool = AppIdentity.prefersChineseLocale) -> String {
        if chinese {
            switch self {
            case .low:
                return "低速"
            case .medium:
                return "中速"
            case .high:
                return "高速"
            }
        } else {
            switch self {
            case .low:
                return "Low"
            case .medium:
                return "Medium"
            case .high:
                return "High"
            }
        }
    }

    public var displayName: String {
        localizedDisplayName()
    }
}

// MARK: - 按设备独立覆盖配置（Per-Device Profile Override）

public struct DeviceProfileOverride: Codable, Equatable, Sendable {
    public var presetID: String?
    public var invertMouseScroll: Bool?
    public var invertHorizontalScroll: Bool?
    public var mode: ScrollMode?
    public var speedPreset: ScrollSpeedPreset?
    public var stepSizeMultiplier: Double?
    public var preciseLowSpeed: Bool?
    public var fastScrollFlywheel: Bool?
    public var instantReverseStop: Bool?
    public var freeSpinAdaptiveDamping: Bool?

    public init(
        presetID: String? = nil,
        invertMouseScroll: Bool? = nil,
        invertHorizontalScroll: Bool? = nil,
        mode: ScrollMode? = nil,
        speedPreset: ScrollSpeedPreset? = nil,
        stepSizeMultiplier: Double? = nil,
        preciseLowSpeed: Bool? = nil,
        fastScrollFlywheel: Bool? = nil,
        instantReverseStop: Bool? = nil,
        freeSpinAdaptiveDamping: Bool? = nil
    ) {
        let trimmedPreset = presetID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.presetID = (trimmedPreset?.isEmpty == false) ? trimmedPreset : nil
        self.invertMouseScroll = invertMouseScroll
        self.invertHorizontalScroll = invertHorizontalScroll
        self.mode = mode
        self.speedPreset = speedPreset
        if let mult = stepSizeMultiplier {
            self.stepSizeMultiplier = mult.isFinite ? WheelGlideConfig.sanitizeStepMultiplier(mult) : nil
        } else {
            self.stepSizeMultiplier = nil
        }
        self.preciseLowSpeed = preciseLowSpeed
        self.fastScrollFlywheel = fastScrollFlywheel
        self.instantReverseStop = instantReverseStop
        self.freeSpinAdaptiveDamping = freeSpinAdaptiveDamping
    }

    public var hasAnyOverride: Bool {
        presetID != nil
            || invertMouseScroll != nil
            || invertHorizontalScroll != nil
            || mode != nil
            || speedPreset != nil
            || stepSizeMultiplier != nil
            || preciseLowSpeed != nil
            || fastScrollFlywheel != nil
            || instantReverseStop != nil
            || freeSpinAdaptiveDamping != nil
    }

    public func normalized() -> DeviceProfileOverride {
        DeviceProfileOverride(
            presetID: presetID,
            invertMouseScroll: invertMouseScroll,
            invertHorizontalScroll: invertHorizontalScroll,
            mode: mode,
            speedPreset: speedPreset,
            stepSizeMultiplier: stepSizeMultiplier,
            preciseLowSpeed: preciseLowSpeed,
            fastScrollFlywheel: fastScrollFlywheel,
            instantReverseStop: instantReverseStop,
            freeSpinAdaptiveDamping: freeSpinAdaptiveDamping
        )
    }

    /// 当需要将携带 `presetID` 的设备覆盖转为自定义覆盖并清空 `presetID` 时，
    /// 先将预设的推荐基线值具化到未显式覆盖的字段上，防止修改单个开关意外丢失预设的模式/档位/倍率。
    public func materializingPresetBaseline(clearingPresetID: Bool = false) -> DeviceProfileOverride {
        var copy = self.normalized()
        if let pid = copy.presetID, let preset = MousePresetCatalog.preset(withID: pid) {
            if copy.mode == nil { copy.mode = preset.mode }
            if copy.speedPreset == nil { copy.speedPreset = preset.speedPreset }
            if copy.stepSizeMultiplier == nil { copy.stepSizeMultiplier = preset.stepSizeMultiplier }
            if copy.invertHorizontalScroll == nil { copy.invertHorizontalScroll = preset.invertHorizontalScroll }
            if copy.freeSpinAdaptiveDamping == nil { copy.freeSpinAdaptiveDamping = preset.freeSpinAdaptiveDamping }
            if copy.preciseLowSpeed == nil { copy.preciseLowSpeed = preset.preciseLowSpeed }
            if copy.fastScrollFlywheel == nil { copy.fastScrollFlywheel = false }
        }
        if clearingPresetID {
            copy.presetID = nil
        }
        return copy.normalized()
    }

    private enum CodingKeys: String, CodingKey {
        case presetID
        case invertMouseScroll
        case invertHorizontalScroll
        case mode
        case speedPreset
        case stepSizeMultiplier
        case preciseLowSpeed
        case fastScrollFlywheel
        case instantReverseStop
        case freeSpinAdaptiveDamping
    }

    public init(from decoder: any Decoder) throws {
        // 要求顶层必须是键值字典容器（损坏的字符串/数组条目会在此抛错并由外层 LossyDecodableValue 整条隔离跳过），
        // 字典内部各字段容错解码，单个枚举拼写错误不连累同一设备的其他合法覆盖项。
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func lenient<T: Decodable>(_ t: T.Type, _ k: CodingKeys) -> T? {
            (try? c.decodeIfPresent(t, forKey: k)) ?? nil
        }
        self.init(
            presetID: lenient(String.self, .presetID),
            invertMouseScroll: lenient(Bool.self, .invertMouseScroll),
            invertHorizontalScroll: lenient(Bool.self, .invertHorizontalScroll),
            mode: lenient(ScrollMode.self, .mode),
            speedPreset: lenient(ScrollSpeedPreset.self, .speedPreset),
            stepSizeMultiplier: lenient(Double.self, .stepSizeMultiplier),
            preciseLowSpeed: lenient(Bool.self, .preciseLowSpeed),
            fastScrollFlywheel: lenient(Bool.self, .fastScrollFlywheel),
            instantReverseStop: lenient(Bool.self, .instantReverseStop),
            freeSpinAdaptiveDamping: lenient(Bool.self, .freeSpinAdaptiveDamping)
        )
    }
}

/// 逐条容错解码包装器：当某条设备覆盖 JSON 损坏或含未知枚举值时仅跳过该条，绝不重置整份配置文件
private struct LossyDecodableValue<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        self.value = try? Value(from: decoder)
    }
}

// MARK: - 核心配置结构体（v2 Schema，100% 向后兼容 v1.0 config.json）

public struct WheelGlideConfig: Codable, Equatable, Sendable {
    public static let currentSchemaVersion: Int = 2
    public static let minStepSizeMultiplier: Double = 0.1
    public static let maxStepSizeMultiplier: Double = 10.0
    public static let naturalScrollingUserInfoKey = CodingUserInfoKey(rawValue: "io.github.wheelglide.naturalScrolling")!

    public static var selfBundleIdentifier: String {
        AppIdentity.currentBundleID
    }

    public var configSchemaVersion: Int
    public var isEnabled: Bool
    public var invertMouseScroll: Bool
    public var invertHorizontalScroll: Bool
    public var mode: ScrollMode
    public var speedPreset: ScrollSpeedPreset
    public var stepSizeMultiplier: Double
    public var preciseLowSpeed: Bool
    public var fastScrollFlywheel: Bool
    public var instantReverseStop: Bool
    public var freeSpinAdaptiveDamping: Bool
    public var shiftToHorizontal: Bool
    public var optionToPrecise: Bool
    public var controlToFastPage: Bool
    public var commandToZoom: Bool
    public var sideButtonsBackForward: Bool
    public var excludedBundleIDs: [String]
    public var pinnedDeviceKey: String?
    public var deviceProfiles: [String: DeviceProfileOverride]

    public init(
        isEnabled: Bool = true,
        invertMouseScroll: Bool = SystemEnvironmentSupport.isSystemNaturalScrollingEnabled(),
        mode: ScrollMode = .smoothHigh,
        speedPreset: ScrollSpeedPreset = .medium,
        stepSizeMultiplier: Double = 1.0,
        preciseLowSpeed: Bool = false,
        fastScrollFlywheel: Bool = false,
        instantReverseStop: Bool = true,
        shiftToHorizontal: Bool = true,
        optionToPrecise: Bool = true,
        controlToFastPage: Bool = true,
        commandToZoom: Bool = false,
        sideButtonsBackForward: Bool = true,
        excludedBundleIDs: [String] = [],
        configSchemaVersion: Int = WheelGlideConfig.currentSchemaVersion,
        invertHorizontalScroll: Bool = false,
        freeSpinAdaptiveDamping: Bool = true,
        pinnedDeviceKey: String? = nil,
        deviceProfiles: [String: DeviceProfileOverride] = [:]
    ) {
        self.configSchemaVersion = max(Self.currentSchemaVersion, configSchemaVersion)
        self.isEnabled = isEnabled
        self.invertMouseScroll = invertMouseScroll
        self.invertHorizontalScroll = invertHorizontalScroll
        self.mode = mode
        self.speedPreset = speedPreset
        self.stepSizeMultiplier = Self.sanitizeStepMultiplier(stepSizeMultiplier)
        self.preciseLowSpeed = preciseLowSpeed
        self.fastScrollFlywheel = fastScrollFlywheel
        self.instantReverseStop = instantReverseStop
        self.freeSpinAdaptiveDamping = freeSpinAdaptiveDamping
        self.shiftToHorizontal = shiftToHorizontal
        self.optionToPrecise = optionToPrecise
        self.controlToFastPage = controlToFastPage
        self.commandToZoom = commandToZoom
        self.sideButtonsBackForward = sideButtonsBackForward
        self.excludedBundleIDs = Self.sanitizeExcludedBundleIDs(excludedBundleIDs)
        self.pinnedDeviceKey = pinnedDeviceKey.flatMap(DeviceKey.normalize)
        self.deviceProfiles = Self.sanitizeDeviceProfiles(deviceProfiles)
    }

    /// 首次启动默认配置：垂直轴自动对齐系统「自然滚动」偏好，水平拇指轮默认不反转，开启自由飞轮自适应短阻尼
    public static var defaultConfig: WheelGlideConfig {
        WheelGlideConfig(
            invertMouseScroll: SystemEnvironmentSupport.isSystemNaturalScrollingEnabled(),
            fastScrollFlywheel: false,
            invertHorizontalScroll: false,
            freeSpinAdaptiveDamping: true
        )
    }

    /// 对外提供统一的边界消毒（防止手工修改 JSON 或代码赋值传入 NaN/Infinity/越界倍率或非法设备键）
    public func normalized() -> WheelGlideConfig {
        var copy = self
        copy.configSchemaVersion = max(Self.currentSchemaVersion, copy.configSchemaVersion)
        copy.stepSizeMultiplier = Self.sanitizeStepMultiplier(copy.stepSizeMultiplier)
        copy.excludedBundleIDs = Self.sanitizeExcludedBundleIDs(copy.excludedBundleIDs)
        copy.pinnedDeviceKey = copy.pinnedDeviceKey.flatMap(DeviceKey.normalize)
        copy.deviceProfiles = Self.sanitizeDeviceProfiles(copy.deviceProfiles)
        return copy
    }

    /// 解析指定硬件 `deviceKey`（如 `"046d:b034"`）对应的平坦生效配置：
    /// 继承链：`全局基线 -> 绑定的预设基线 (presetID) -> 设备显式非 nil 覆盖项`
    public func effectiveConfig(forDeviceKey key: String?) -> WheelGlideConfig {
        var resolved = self.normalized()
        guard let rawKey = key,
              let normKey = DeviceKey.normalize(rawKey),
              let override = resolved.deviceProfiles[normKey]
        else {
            return resolved
        }

        if let presetID = override.presetID,
           let preset = MousePresetCatalog.preset(withID: presetID)
        {
            resolved.mode = preset.mode
            resolved.speedPreset = preset.speedPreset
            resolved.stepSizeMultiplier = preset.stepSizeMultiplier
            resolved.invertHorizontalScroll = preset.invertHorizontalScroll
            resolved.freeSpinAdaptiveDamping = preset.freeSpinAdaptiveDamping
            resolved.preciseLowSpeed = preset.preciseLowSpeed
            resolved.fastScrollFlywheel = false
        }

        if let val = override.invertMouseScroll {
            resolved.invertMouseScroll = val
        }
        if let val = override.invertHorizontalScroll {
            resolved.invertHorizontalScroll = val
        }
        if let val = override.mode {
            resolved.mode = val
        }
        if let val = override.speedPreset {
            resolved.speedPreset = val
        }
        if let val = override.stepSizeMultiplier {
            resolved.stepSizeMultiplier = Self.sanitizeStepMultiplier(val)
        }
        if let val = override.preciseLowSpeed {
            resolved.preciseLowSpeed = val
        }
        if let val = override.fastScrollFlywheel {
            resolved.fastScrollFlywheel = val
        }
        if let val = override.instantReverseStop {
            resolved.instantReverseStop = val
        }
        if let val = override.freeSpinAdaptiveDamping {
            resolved.freeSpinAdaptiveDamping = val
        }

        return resolved.normalized()
    }

    public static func sanitizeStepMultiplier(_ raw: Double) -> Double {
        guard raw.isFinite else { return 1.0 }
        return min(max(raw, minStepSizeMultiplier), maxStepSizeMultiplier)
    }

    public static func sanitizeExcludedBundleIDs(_ rawIDs: [String]) -> [String] {
        let currentSelf = AppIdentity.currentBundleID
        let defaultSelf = AppIdentity.defaultBundleID
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(rawIDs.count)
        for item in rawIDs {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != currentSelf, trimmed != defaultSelf else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    public static func sanitizeDeviceProfiles(
        _ rawProfiles: [String: DeviceProfileOverride]
    ) -> [String: DeviceProfileOverride] {
        guard !rawProfiles.isEmpty else { return [:] }
        var grouped: [String: [DeviceProfileOverride]] = [:]
        for (rawKey, rawOverride) in rawProfiles {
            guard let normKey = DeviceKey.normalize(rawKey) else { continue }
            let clean = rawOverride.normalized()
            guard clean.hasAnyOverride else { continue }
            grouped[normKey, default: []].append(clean)
        }
        var sanitized: [String: DeviceProfileOverride] = [:]
        for (normKey, candidates) in grouped {
            guard let first = candidates.first,
                  candidates.allSatisfy({ $0 == first })
            else {
                // 大小写别名若指向互相矛盾的配置则整组丢弃，杜绝字典遍历随机顺序导致行为不确定
                continue
            }
            sanitized[normKey] = first
        }
        return sanitized
    }

    private enum CodingKeys: String, CodingKey {
        case configSchemaVersion
        case isEnabled
        case invertMouseScroll
        case invertVerticalScroll
        case invertHorizontalScroll
        case mode
        case speedPreset
        case stepSizeMultiplier
        case preciseLowSpeed
        case fastScrollFlywheel
        case instantReverseStop
        case freeSpinAdaptiveDamping
        case shiftToHorizontal
        case optionToPrecise
        case controlToFastPage
        case commandToZoom
        case sideButtonsBackForward
        case excludedBundleIDs
        case pinnedDeviceKey
        case deviceProfiles
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let naturalDefault = (decoder.userInfo[Self.naturalScrollingUserInfoKey] as? Bool)
            ?? SystemEnvironmentSupport.isSystemNaturalScrollingEnabled()

        func decodeLenient<T: Decodable>(_ type: T.Type, forKey key: CodingKeys) -> T? {
            (try? container.decodeIfPresent(type, forKey: key)) ?? nil
        }

        let decodedVersion = decodeLenient(Int.self, forKey: .configSchemaVersion) ?? 1
        self.configSchemaVersion = max(Self.currentSchemaVersion, decodedVersion)
        self.isEnabled = decodeLenient(Bool.self, forKey: .isEnabled) ?? true

        let explicitMouseInvert = decodeLenient(Bool.self, forKey: .invertMouseScroll)
        let aliasVertInvert = decodeLenient(Bool.self, forKey: .invertVerticalScroll)
        let legacyOrExplicitVert = explicitMouseInvert ?? aliasVertInvert
        self.invertMouseScroll = legacyOrExplicitVert ?? naturalDefault

        if let explicitHoriz = decodeLenient(Bool.self, forKey: .invertHorizontalScroll) {
            self.invertHorizontalScroll = explicitHoriz
        } else if decodedVersion < 2, let legacyInvert = legacyOrExplicitVert {
            // v1.0 存量配置升级迁移：v1.0 单开关同时反转纵横两轴，升级至 v2 时沿用旧值确保拇指轮方向零突变；
            // 全新安装（无旧文件或 v2 缺省）仍默认 false。
            self.invertHorizontalScroll = legacyInvert
        } else {
            self.invertHorizontalScroll = false
        }

        self.mode = decodeLenient(ScrollMode.self, forKey: .mode) ?? .smoothHigh
        self.speedPreset = decodeLenient(ScrollSpeedPreset.self, forKey: .speedPreset) ?? .medium
        let decodedMult = decodeLenient(Double.self, forKey: .stepSizeMultiplier) ?? 1.0
        self.stepSizeMultiplier = Self.sanitizeStepMultiplier(decodedMult)
        self.preciseLowSpeed = decodeLenient(Bool.self, forKey: .preciseLowSpeed) ?? false
        self.fastScrollFlywheel = decodeLenient(Bool.self, forKey: .fastScrollFlywheel) ?? false
        self.instantReverseStop = decodeLenient(Bool.self, forKey: .instantReverseStop) ?? true
        self.freeSpinAdaptiveDamping = decodeLenient(Bool.self, forKey: .freeSpinAdaptiveDamping) ?? true
        self.shiftToHorizontal = decodeLenient(Bool.self, forKey: .shiftToHorizontal) ?? true
        self.optionToPrecise = decodeLenient(Bool.self, forKey: .optionToPrecise) ?? true
        self.controlToFastPage = decodeLenient(Bool.self, forKey: .controlToFastPage) ?? true
        self.commandToZoom = decodeLenient(Bool.self, forKey: .commandToZoom) ?? false
        self.sideButtonsBackForward = decodeLenient(Bool.self, forKey: .sideButtonsBackForward) ?? true

        let decodedExcluded = decodeLenient([String].self, forKey: .excludedBundleIDs) ?? []
        self.excludedBundleIDs = Self.sanitizeExcludedBundleIDs(decodedExcluded)

        self.pinnedDeviceKey = decodeLenient(String.self, forKey: .pinnedDeviceKey).flatMap(DeviceKey.normalize)

        let rawProfiles = decodeLenient([String: LossyDecodableValue<DeviceProfileOverride>].self, forKey: .deviceProfiles) ?? [:]
        var validProfiles: [String: DeviceProfileOverride] = [:]
        for (rawKey, box) in rawProfiles {
            if let value = box.value {
                validProfiles[rawKey] = value
            }
        }
        self.deviceProfiles = Self.sanitizeDeviceProfiles(validProfiles)
    }

    public func encode(to encoder: any Encoder) throws {
        let clean = self.normalized()
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(clean.configSchemaVersion, forKey: .configSchemaVersion)
        try container.encode(clean.isEnabled, forKey: .isEnabled)
        try container.encode(clean.invertMouseScroll, forKey: .invertMouseScroll)
        try container.encode(clean.invertHorizontalScroll, forKey: .invertHorizontalScroll)
        try container.encode(clean.mode, forKey: .mode)
        try container.encode(clean.speedPreset, forKey: .speedPreset)
        try container.encode(clean.stepSizeMultiplier, forKey: .stepSizeMultiplier)
        try container.encode(clean.preciseLowSpeed, forKey: .preciseLowSpeed)
        try container.encode(clean.fastScrollFlywheel, forKey: .fastScrollFlywheel)
        try container.encode(clean.instantReverseStop, forKey: .instantReverseStop)
        try container.encode(clean.freeSpinAdaptiveDamping, forKey: .freeSpinAdaptiveDamping)
        try container.encode(clean.shiftToHorizontal, forKey: .shiftToHorizontal)
        try container.encode(clean.optionToPrecise, forKey: .optionToPrecise)
        try container.encode(clean.controlToFastPage, forKey: .controlToFastPage)
        try container.encode(clean.commandToZoom, forKey: .commandToZoom)
        try container.encode(clean.sideButtonsBackForward, forKey: .sideButtonsBackForward)
        try container.encode(clean.excludedBundleIDs, forKey: .excludedBundleIDs)
        try container.encodeIfPresent(clean.pinnedDeviceKey, forKey: .pinnedDeviceKey)
        try container.encode(clean.deviceProfiles, forKey: .deviceProfiles)
    }
}

// MARK: - 外接鼠标信息与遥测样本

public struct ConnectedMouseInfo: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var productName: String
    public var manufacturer: String
    public var transport: String
    public var vendorID: Int
    public var productID: Int
    public var buttonCount: Int
    public var reportIntervalMicroseconds: Int?

    public init(
        id: String,
        productName: String,
        manufacturer: String,
        transport: String,
        vendorID: Int,
        productID: Int,
        buttonCount: Int,
        reportIntervalMicroseconds: Int? = nil
    ) {
        self.id = id
        self.productName = productName
        self.manufacturer = manufacturer
        self.transport = transport
        self.vendorID = vendorID
        self.productID = productID
        self.buttonCount = buttonCount
        self.reportIntervalMicroseconds = reportIntervalMicroseconds
    }

    /// 规范化小写四位十六进制 `"vvvv:pppp"` 键（如 `"3434:d028"`、`"046d:b034"`）
    public var deviceKey: String {
        DeviceKey.make(vendorID: vendorID, productID: productID)
    }

    /// 是否为通用 USB 无线接收器（如罗技 Bolt `046d:c548`、Unifying `046d:c52b` 等）
    public var isWirelessReceiver: Bool {
        MousePresetCatalog.isUSBWirelessReceiver(self)
    }

    /// 隐藏包含 USB 物理拓扑 locationID 或设备名后缀的实例键，仅保留公开的 VID:PID
    public func redacted() -> ConnectedMouseInfo {
        var copy = self
        copy.id = String(format: "%04x:%04x:<redacted>", vendorID, productID)
        return copy
    }
}

public struct ScrollTelemetrySample: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var isContinuousPassThrough: Bool
    public var rawPointDeltaY: Int64
    public var rawPointDeltaX: Int64
    public var emittedPixelsY: Int32
    public var emittedPixelsX: Int32
    public var ticksPerSecond: Double
    public var activeMode: ScrollMode
    public var frontmostBundleID: String?
    public var wasExcludedApp: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        isContinuousPassThrough: Bool,
        rawPointDeltaY: Int64,
        rawPointDeltaX: Int64,
        emittedPixelsY: Int32,
        emittedPixelsX: Int32,
        ticksPerSecond: Double,
        activeMode: ScrollMode,
        frontmostBundleID: String? = nil,
        wasExcludedApp: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.isContinuousPassThrough = isContinuousPassThrough
        self.rawPointDeltaY = rawPointDeltaY
        self.rawPointDeltaX = rawPointDeltaX
        self.emittedPixelsY = emittedPixelsY
        self.emittedPixelsX = emittedPixelsX
        self.ticksPerSecond = ticksPerSecond
        self.activeMode = activeMode
        self.frontmostBundleID = frontmostBundleID
        self.wasExcludedApp = wasExcludedApp
    }
}

// MARK: - 第三方滚轮工具共存与冲突检测

public struct ConflictingAppInfo: Identifiable, Codable, Equatable, Sendable {
    public var bundleIdentifier: String
    public var localizedName: String
    public var warningHint: String

    public var id: String { bundleIdentifier }

    public init(
        bundleIdentifier: String,
        localizedName: String,
        warningHint: String
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
        self.warningHint = warningHint
    }
}

public enum ConflictDetector {
    public struct KnownConflictRule: Sendable {
        public let bundleIdentifier: String
        public let defaultName: String
        public let zhHint: String
        public let enHint: String
    }

    public static let knownRules: [KnownConflictRule] = [
        KnownConflictRule(
            bundleIdentifier: "com.lujjjh.LinearMouse",
            defaultName: "LinearMouse",
            zhHint: "检测到 LinearMouse 正在运行：请关闭其中重叠的滚轮平滑或方向反转，以免发生双重反转或双重加速。",
            enHint: "LinearMouse is running: disable overlapping scroll smoothing or direction inversion to avoid double processing."
        ),
        KnownConflictRule(
            bundleIdentifier: "com.caldis.Mos",
            defaultName: "Mos",
            zhHint: "检测到 Mos 正在运行：建议仅保留一款滚轮平滑工具，避免重复注入连续滚动事件。",
            enHint: "Mos is running: keep only one smooth-scrolling utility active to avoid duplicate synthetic scroll streams."
        ),
        KnownConflictRule(
            bundleIdentifier: "com.pilotmoon.scroll-reverser",
            defaultName: "Scroll Reverser",
            zhHint: "检测到 Scroll Reverser 正在运行：若两边同时开启鼠标方向反转，方向将互相抵消。",
            enHint: "Scroll Reverser is running: enabling mouse inversion in both apps will cancel out scroll direction."
        ),
        KnownConflictRule(
            bundleIdentifier: "com.nuebling.mac-mouse-fix",
            defaultName: "Mac Mouse Fix",
            zhHint: "检测到另一款鼠标滚轮增强应用正在运行：请关闭重叠的滚轮平滑或侧键映射以免冲突。",
            enHint: "Another mouse utility is running: disable overlapping scroll smoothing or side-button remapping."
        ),
        KnownConflictRule(
            bundleIdentifier: "com.nuebling.mac-mouse-fix.helper",
            defaultName: "Mac Mouse Fix Helper",
            zhHint: "检测到后台鼠标拦截服务正在运行：可能先行改写滚轮与侧键事件，建议仅保留其一运行。",
            enHint: "Background mouse helper is active and may intercept wheel or button events before this app."
        ),
        KnownConflictRule(
            bundleIdentifier: "com.logi.optionsplus",
            defaultName: "Logi Options+",
            zhHint: "检测到 Logi Options+：建议在其滚轮设置中关闭「平滑滚动」，否则离散刻度会被转为连续事件而跳过独立反转与阻尼平滑。",
            enHint: "Logi Options+ detected: turn off 'Smooth Scrolling' in Logi Options+ so discrete wheel notches are not converted into continuous events."
        )
    ]

    /// 纯函数冲突判定（支持注入运行中进程列表与语言偏好，便于确定性单元测试）
    public static func detect(
        runningApps: [(bundleIdentifier: String, localizedName: String?)],
        chinese: Bool = AppIdentity.prefersChineseLocale
    ) -> [ConflictingAppInfo] {
        let selfID = AppIdentity.currentBundleID
        var nameByBundleID: [String: String] = [:]
        for entry in runningApps {
            let trimmed = entry.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != selfID else { continue }
            if nameByBundleID[trimmed] == nil {
                let candidateName = entry.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
                nameByBundleID[trimmed] = (candidateName?.isEmpty == false) ? candidateName! : ""
            }
        }

        var detected: [ConflictingAppInfo] = []
        for rule in knownRules {
            guard let foundName = nameByBundleID[rule.bundleIdentifier] else { continue }
            let resolvedName = foundName.isEmpty ? rule.defaultName : foundName
            let hint = chinese ? rule.zhHint : rule.enHint
            detected.append(ConflictingAppInfo(
                bundleIdentifier: rule.bundleIdentifier,
                localizedName: resolvedName,
                warningHint: hint
            ))
        }
        return detected
    }

    /// 扫描当前系统正在运行的进程列表，检测已知滚轮改写软件
    public static func detectRunningConflicts(
        chinese: Bool = AppIdentity.prefersChineseLocale
    ) -> [ConflictingAppInfo] {
        var snapshot: [(bundleIdentifier: String, localizedName: String?)] = []
        for app in NSWorkspace.shared.runningApplications {
            guard !app.isTerminated, let bundleID = app.bundleIdentifier else { continue }
            snapshot.append((bundleIdentifier: bundleID, localizedName: app.localizedName))
        }
        // Logi Options+ 常以无 Dock 守护进程 com.logi.optionsplus.agent 形态驻留，映射回主规则提示
        let hasMainLogi = snapshot.contains { $0.bundleIdentifier == "com.logi.optionsplus" }
        if !hasMainLogi, snapshot.contains(where: { $0.bundleIdentifier == "com.logi.optionsplus.agent" }) {
            snapshot.append((bundleIdentifier: "com.logi.optionsplus", localizedName: "Logi Options+"))
        }
        return detect(runningApps: snapshot, chinese: chinese)
    }
}

// MARK: - 路径与隐私脱敏辅助工具

public enum DiagnosticsRedactor {
    /// 将任意包含当前主目录或 macOS 用户主目录的本地绝对路径脱敏替换为 `~`
    public static func redactPath(
        _ rawPath: String,
        homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        guard !rawPath.isEmpty else { return rawPath }
        var output = rawPath

        let normalizedHome = homeDirectoryPath.hasSuffix("/")
            ? String(homeDirectoryPath.dropLast())
            : homeDirectoryPath
        if !normalizedHome.isEmpty, normalizedHome != "/" {
            if output == normalizedHome {
                return "~"
            }
            if output.hasPrefix(normalizedHome + "/") {
                output = "~" + output.dropFirst(normalizedHome.count)
            }
        }

        // 按路径分段匹配 macOS 用户目录（不使用连续斜杠前缀字面量，确保 Mach-O 二进制零路径特征残留）
        if output.first == "/" {
            let afterRoot = output.dropFirst()
            if let firstSlash = afterRoot.firstIndex(of: "/") {
                let rootDir = afterRoot[..<firstSlash]
                if rootDir == "Users" {
                    let afterUsers = afterRoot[afterRoot.index(after: firstSlash)...]
                    if let secondSlash = afterUsers.firstIndex(of: "/") {
                        let userSeg = afterUsers[..<secondSlash]
                        if !userSeg.isEmpty && userSeg != "Shared" {
                            output = "~" + afterUsers[secondSlash...]
                        }
                    } else if !afterUsers.isEmpty && afterUsers != "Shared" {
                        output = "~"
                    }
                }
            }
        }
        return output
    }
}

// MARK: - 诊断报告

public struct DiagnosticsReport: Codable, Equatable, Sendable {
    public var bundleIdentifier: String
    public var macOSVersion: String
    public var refreshRateHz: Int
    public var accessibilityTrusted: Bool
    public var systemNaturalScrolling: Bool
    public var eventTapActive: Bool
    public var residentInstancePID: Int32?
    public var appBundlePath: String
    public var currentExecutablePath: String
    public var installedInApplications: Bool
    public var launchAtLoginStatus: LaunchAgentStatus
    public var connectedExternalMice: [ConnectedMouseInfo]
    public var conflictingApps: [ConflictingAppInfo]
    public var configPath: String
    public var currentConfig: WheelGlideConfig

    public init(
        bundleIdentifier: String = AppIdentity.currentBundleID,
        macOSVersion: String,
        refreshRateHz: Int,
        accessibilityTrusted: Bool,
        systemNaturalScrolling: Bool,
        eventTapActive: Bool,
        residentInstancePID: Int32? = nil,
        appBundlePath: String = LaunchAgentManager.canonicalInstalledAppPath,
        currentExecutablePath: String = LaunchAgentManager.canonicalInstalledExecutablePath,
        installedInApplications: Bool = false,
        launchAtLoginStatus: LaunchAgentStatus = LaunchAgentStatus(),
        connectedExternalMice: [ConnectedMouseInfo],
        conflictingApps: [ConflictingAppInfo] = [],
        configPath: String,
        currentConfig: WheelGlideConfig
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.macOSVersion = macOSVersion
        self.refreshRateHz = refreshRateHz
        self.accessibilityTrusted = accessibilityTrusted
        self.systemNaturalScrolling = systemNaturalScrolling
        self.eventTapActive = eventTapActive
        self.residentInstancePID = residentInstancePID
        self.appBundlePath = appBundlePath
        self.currentExecutablePath = currentExecutablePath
        self.installedInApplications = installedInApplications
        self.launchAtLoginStatus = launchAtLoginStatus
        self.connectedExternalMice = connectedExternalMice
        self.conflictingApps = conflictingApps
        self.configPath = configPath
        self.currentConfig = currentConfig
    }

    /// 返回脱敏后的诊断副本（替换用户主目录为 `~`，隐藏外设端口实例键）
    public func redacted(
        homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> DiagnosticsReport {
        var copy = self
        copy.appBundlePath = DiagnosticsRedactor.redactPath(copy.appBundlePath, homeDirectoryPath: homeDirectoryPath)
        copy.currentExecutablePath = DiagnosticsRedactor.redactPath(copy.currentExecutablePath, homeDirectoryPath: homeDirectoryPath)
        copy.configPath = DiagnosticsRedactor.redactPath(copy.configPath, homeDirectoryPath: homeDirectoryPath)
        copy.launchAtLoginStatus = copy.launchAtLoginStatus.redacted(homeDirectoryPath: homeDirectoryPath)
        copy.connectedExternalMice = copy.connectedExternalMice.map { $0.redacted() }
        return copy
    }

    public func formattedSummary(
        redacted shouldRedact: Bool = true,
        chinese: Bool = AppIdentity.prefersChineseLocale
    ) -> String {
        let report = shouldRedact ? self.redacted() : self
        var lines: [String] = []

        if chinese {
            lines.append("=== WheelGlide 系统与滚轮修正诊断报告 ===")
            lines.append("应用标识: \(report.bundleIdentifier)")
            lines.append("系统版本: \(report.macOSVersion)")
            lines.append("屏幕刷新率: \(report.refreshRateHz) Hz")
            lines.append("当前运行位置: \(report.appBundlePath)")
            lines.append("正式安装状态: \(report.installedInApplications ? "已安装至 /Applications/WheelGlide.app" : "未在 /Applications 检测到标准应用包")")
            lines.append("登录自动启动: \(report.launchAtLoginStatus.localizedSummary(chinese: true))")
            lines.append("LaunchAgent 配置: \(report.launchAtLoginStatus.plistPath) (\(report.launchAtLoginStatus.plistExists ? "存在" : "未创建"))")
            lines.append("辅助功能权限: \(report.accessibilityTrusted ? "已授权 (Trusted)" : "未授权 (Untrusted - 需在「系统设置 -> 隐私与安全性 -> 辅助功能」中开启)")")
            lines.append("系统自然滚动: \(report.systemNaturalScrolling ? "开启 (触控板保持原生方向)" : "关闭")")
            if let pid = report.residentInstancePID, pid > 0 {
                let pidDesc = shouldRedact ? "常驻中" : "PID \(pid)"
                lines.append("常驻服务进程: 运行中 (\(pidDesc)) | 事件拦截: \(report.eventTapActive ? "活跃 (Active)" : "待机 (Standby)")")
            } else {
                lines.append("事件拦截状态: \(report.eventTapActive ? "活跃 (Active)" : "未运行 (Inactive)")")
            }

            lines.append("")
            lines.append("--- 已连接外接鼠标 (\(report.connectedExternalMice.count)) ---")
            if report.connectedExternalMice.isEmpty {
                lines.append("  (当前未检测到外接鼠标)")
            } else {
                for mouse in report.connectedExternalMice {
                    let vidHex = String(format: "0x%04x", mouse.vendorID)
                    let pidHex = String(format: "0x%04x", mouse.productID)
                    let rateDesc: String
                    if let interval = mouse.reportIntervalMicroseconds, interval > 0 {
                        let hz = max(1, Int((1_000_000.0 / Double(interval)).rounded()))
                        rateDesc = "\(hz)Hz (\(interval)μs)"
                    } else {
                        rateDesc = "未知"
                    }
                    lines.append("  • \(mouse.productName) [\(mouse.manufacturer)] (ID: \(mouse.id))")
                    lines.append("    通道: \(mouse.transport) | VID/PID: \(vidHex):\(pidHex) | 按键数: \(mouse.buttonCount) | 回报率: \(rateDesc)")
                }
            }

            lines.append("")
            lines.append("--- 潜在冲突软件检测 (\(report.conflictingApps.count)) ---")
            if report.conflictingApps.isEmpty {
                lines.append("  无已知冲突进程")
            } else {
                for app in report.conflictingApps {
                    lines.append("  ⚠️ \(app.localizedName) (\(app.bundleIdentifier)): \(app.warningHint)")
                }
            }

            lines.append("")
            lines.append("--- 当前修正配置 ---")
            lines.append("配置文件: \(report.configPath)")
            lines.append("总开关: \(report.currentConfig.isEnabled ? "已启用" : "已暂停")")
            lines.append("方向反转: 垂直滚轮=\(report.currentConfig.invertMouseScroll ? "开启" : "关闭") | 水平拇指轮=\(report.currentConfig.invertHorizontalScroll ? "开启" : "关闭")")
            lines.append("滚动模式: \(report.currentConfig.mode.localizedDisplayName(chinese: true)) (\(report.currentConfig.mode.rawValue))")
            lines.append("速度档位: \(report.currentConfig.speedPreset.localizedDisplayName(chinese: true)) | 步长倍率: \(String(format: "%.2fx", report.currentConfig.stepSizeMultiplier))")
            lines.append("手感细节: 慢拨精准=\(report.currentConfig.preciseLowSpeed) | 连拨动量=\(report.currentConfig.fastScrollFlywheel) | 反向急停=\(report.currentConfig.instantReverseStop) | 飞轮自适应短阻尼=\(report.currentConfig.freeSpinAdaptiveDamping)")
            lines.append("设备配置: 已定制 \(report.currentConfig.deviceProfiles.count) 台外接鼠标独立参数\(report.currentConfig.pinnedDeviceKey.map { " (锁定设备: \($0))" } ?? "")")
            lines.append("修饰与侧键: Shift横滚=\(report.currentConfig.shiftToHorizontal) | Option精滚=\(report.currentConfig.optionToPrecise) | Ctrl快滚=\(report.currentConfig.controlToFastPage) | Cmd缩放=\(report.currentConfig.commandToZoom) | 侧键前进后退=\(report.currentConfig.sideButtonsBackForward)")
            if report.currentConfig.excludedBundleIDs.isEmpty {
                lines.append("排除应用: 无")
            } else if shouldRedact {
                lines.append("排除应用: 已配置 \(report.currentConfig.excludedBundleIDs.count) 个应用 (使用 --full 查看详情)")
            } else {
                lines.append("排除应用 (\(report.currentConfig.excludedBundleIDs.count)): \(report.currentConfig.excludedBundleIDs.joined(separator: ", "))")
            }
        } else {
            lines.append("=== WheelGlide System & Wheel Diagnostics ===")
            lines.append("Bundle Identifier: \(report.bundleIdentifier)")
            lines.append("macOS Version: \(report.macOSVersion)")
            lines.append("Display Refresh Rate: \(report.refreshRateHz) Hz")
            lines.append("Running Bundle Path: \(report.appBundlePath)")
            lines.append("Applications Install: \(report.installedInApplications ? "Installed at /Applications/WheelGlide.app" : "Not found in /Applications")")
            lines.append("Launch at Login: \(report.launchAtLoginStatus.localizedSummary(chinese: false))")
            lines.append("LaunchAgent Plist: \(report.launchAtLoginStatus.plistPath) (\(report.launchAtLoginStatus.plistExists ? "Present" : "Absent"))")
            lines.append("Accessibility Permission: \(report.accessibilityTrusted ? "Granted (Trusted)" : "Not Granted (Untrusted)")")
            lines.append("System Natural Scrolling: \(report.systemNaturalScrolling ? "Enabled" : "Disabled")")
            if let pid = report.residentInstancePID, pid > 0 {
                let pidDesc = shouldRedact ? "Resident" : "PID \(pid)"
                lines.append("Resident Service: Running (\(pidDesc)) | Event Tap: \(report.eventTapActive ? "Active" : "Standby")")
            } else {
                lines.append("Event Tap Status: \(report.eventTapActive ? "Active" : "Inactive")")
            }

            lines.append("")
            lines.append("--- Connected External Mice (\(report.connectedExternalMice.count)) ---")
            if report.connectedExternalMice.isEmpty {
                lines.append("  (No external mouse detected)")
            } else {
                for mouse in report.connectedExternalMice {
                    let vidHex = String(format: "0x%04x", mouse.vendorID)
                    let pidHex = String(format: "0x%04x", mouse.productID)
                    let rateDesc: String
                    if let interval = mouse.reportIntervalMicroseconds, interval > 0 {
                        let hz = max(1, Int((1_000_000.0 / Double(interval)).rounded()))
                        rateDesc = "\(hz)Hz (\(interval)μs)"
                    } else {
                        rateDesc = "Unknown"
                    }
                    lines.append("  • \(mouse.productName) [\(mouse.manufacturer)] (ID: \(mouse.id))")
                    lines.append("    Transport: \(mouse.transport) | VID/PID: \(vidHex):\(pidHex) | Buttons: \(mouse.buttonCount) | Report Rate: \(rateDesc)")
                }
            }

            lines.append("")
            lines.append("--- Potential Conflicting Utilities (\(report.conflictingApps.count)) ---")
            if report.conflictingApps.isEmpty {
                lines.append("  None detected")
            } else {
                for app in report.conflictingApps {
                    lines.append("  ⚠️ \(app.localizedName) (\(app.bundleIdentifier)): \(app.warningHint)")
                }
            }

            lines.append("")
            lines.append("--- Active Configuration ---")
            lines.append("Config Path: \(report.configPath)")
            lines.append("Master Switch: \(report.currentConfig.isEnabled ? "Enabled" : "Paused")")
            lines.append("Invert Scroll: Vertical=\(report.currentConfig.invertMouseScroll ? "On" : "Off") | HorizontalThumbwheel=\(report.currentConfig.invertHorizontalScroll ? "On" : "Off")")
            lines.append("Scroll Mode: \(report.currentConfig.mode.localizedDisplayName(chinese: false)) (\(report.currentConfig.mode.rawValue))")
            lines.append("Speed Preset: \(report.currentConfig.speedPreset.localizedDisplayName(chinese: false)) | Step Multiplier: \(String(format: "%.2fx", report.currentConfig.stepSizeMultiplier))")
            lines.append("Feel Options: PreciseLowSpeed=\(report.currentConfig.preciseLowSpeed) | MomentumBoost=\(report.currentConfig.fastScrollFlywheel) | InstantReverseStop=\(report.currentConfig.instantReverseStop) | FreeSpinAdaptiveDamping=\(report.currentConfig.freeSpinAdaptiveDamping)")
            lines.append("Device Profiles: \(report.currentConfig.deviceProfiles.count) customized\(report.currentConfig.pinnedDeviceKey.map { " (Pinned: \($0))" } ?? "")")
            lines.append("Modifiers & Buttons: ShiftHorizontal=\(report.currentConfig.shiftToHorizontal) | OptionPrecise=\(report.currentConfig.optionToPrecise) | CtrlFastPage=\(report.currentConfig.controlToFastPage) | CmdZoom=\(report.currentConfig.commandToZoom) | SideButtons=\(report.currentConfig.sideButtonsBackForward)")
            if report.currentConfig.excludedBundleIDs.isEmpty {
                lines.append("Excluded Apps: None")
            } else if shouldRedact {
                lines.append("Excluded Apps: \(report.currentConfig.excludedBundleIDs.count) configured (pass --full to expand)")
            } else {
                lines.append("Excluded Apps (\(report.currentConfig.excludedBundleIDs.count)): \(report.currentConfig.excludedBundleIDs.joined(separator: ", "))")
            }
        }

        return lines.joined(separator: "\n")
    }
}

// MARK: - 配置原子持久化工具（含损坏文件自动备份保护）

public enum ConfigPersistence {
    public static func defaultSupportDirectoryURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent(AppIdentity.appSupportDirectoryName, isDirectory: true)
    }

    public static func defaultConfigURL() -> URL {
        defaultSupportDirectoryURL()
            .appendingPathComponent("config.json", isDirectory: false)
    }

    public static func load(
        from url: URL,
        backupCorrupted: Bool = false,
        naturalScrollingProvider: () -> Bool = { SystemEnvironmentSupport.isSystemNaturalScrollingEnabled() }
    ) -> WheelGlideConfig {
        let naturalScrolling = naturalScrollingProvider()
        let smartDefault = WheelGlideConfig(
            invertMouseScroll: naturalScrolling,
            fastScrollFlywheel: false
        )
        guard FileManager.default.fileExists(atPath: url.path) else {
            return smartDefault
        }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.userInfo[WheelGlideConfig.naturalScrollingUserInfoKey] = naturalScrolling
            let decoded = try decoder.decode(WheelGlideConfig.self, from: data)
            return decoded.normalized()
        } catch {
            if backupCorrupted {
                backupCorruptedFileIfPossible(at: url)
            }
            return smartDefault
        }
    }

    @discardableResult
    public static func save(_ config: WheelGlideConfig, to url: URL) -> Bool {
        do {
            // 高版本配置只读保护：若磁盘上已存在由更新版本写入的配置（configSchemaVersion > currentSchemaVersion），
            // 拒绝降级覆盖以免抹除未来版本新增字段。
            if FileManager.default.fileExists(atPath: url.path),
               let existingData = try? Data(contentsOf: url),
               let jsonObj = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any],
               let diskSchema = jsonObj["configSchemaVersion"] as? Int,
               diskSchema > WheelGlideConfig.currentSchemaVersion
            {
                return false
            }
            if config.configSchemaVersion > WheelGlideConfig.currentSchemaVersion {
                return false
            }

            let normalizedConfig = config.normalized()
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(normalizedConfig)
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public static func backupCorruptedFileIfPossible(at url: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let directory = url.deletingLastPathComponent()
        let backupName = "config.corrupt.\(UUID().uuidString.prefix(8)).json"
        let backupURL = directory.appendingPathComponent(backupName, isDirectory: false)
        do {
            try FileManager.default.copyItem(at: url, to: backupURL)
            return backupURL
        } catch {
            return nil
        }
    }
}
