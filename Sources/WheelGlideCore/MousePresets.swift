import Foundation

// MARK: - 规范化硬件 VID:PID 键工具

public enum DeviceKey {
    /// 将整数 VendorID / ProductID 格式化为小写四位十六进制 `"vvvv:pppp"`（如 `"046d:b034"`）
    public static func make(vendorID: Int, productID: Int) -> String {
        String(format: "%04x:%04x", vendorID & 0xFFFF, productID & 0xFFFF)
    }

    /// 规范化任意 `"046D:B034"` / `"0x046d:0xb034"` / `"046d-b034"` 字符串为小写 `"vvvv:pppp"`；
    /// 严格校验单分隔符语法（拒绝 `"046d::b034"` 等畸形键污染合法配置），非法格式或全零 `"0000:0000"` 返回 `nil`。
    public static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(
            maxSplits: 2,
            omittingEmptySubsequences: false,
            whereSeparator: { $0 == ":" || $0 == "-" || $0 == "/" }
        )
        guard parts.count == 2 else { return nil }

        func parseHex16(_ segment: Substring) -> UInt16? {
            let body = segment.hasPrefix("0x") ? segment.dropFirst(2) : segment
            guard !body.isEmpty, body.count <= 4 else { return nil }
            guard body.unicodeScalars.allSatisfy({
                ("0"..."9").contains($0) || ("a"..."f").contains($0)
            }) else {
                return nil
            }
            return UInt16(body, radix: 16)
        }

        guard let vid = parseHex16(parts[0]),
              let pid = parseHex16(parts[1]),
              !(vid == 0 && pid == 0)
        else {
            return nil
        }
        return make(vendorID: Int(vid), productID: Int(pid))
    }
}

// MARK: - 主流外接鼠标预设描述符与预设目录

public struct MousePresetDescriptor: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var displayNameEN: String
    public var displayNameZH: String
    public var summaryEN: String
    public var summaryZH: String
    public var mode: ScrollMode
    public var speedPreset: ScrollSpeedPreset
    public var stepSizeMultiplier: Double
    public var invertHorizontalScroll: Bool
    public var freeSpinAdaptiveDamping: Bool
    public var preciseLowSpeed: Bool

    public init(
        id: String,
        displayNameEN: String,
        displayNameZH: String,
        summaryEN: String,
        summaryZH: String,
        mode: ScrollMode,
        speedPreset: ScrollSpeedPreset,
        stepSizeMultiplier: Double,
        invertHorizontalScroll: Bool = false,
        freeSpinAdaptiveDamping: Bool = false,
        preciseLowSpeed: Bool = false
    ) {
        self.id = id
        self.displayNameEN = displayNameEN
        self.displayNameZH = displayNameZH
        self.summaryEN = summaryEN
        self.summaryZH = summaryZH
        self.mode = mode
        self.speedPreset = speedPreset
        self.stepSizeMultiplier = WheelGlideConfig.sanitizeStepMultiplier(stepSizeMultiplier)
        self.invertHorizontalScroll = invertHorizontalScroll
        self.freeSpinAdaptiveDamping = freeSpinAdaptiveDamping
        self.preciseLowSpeed = preciseLowSpeed
    }

    public func localizedDisplayName(chinese: Bool = AppIdentity.prefersChineseLocale) -> String {
        chinese ? displayNameZH : displayNameEN
    }

    public var displayName: String {
        localizedDisplayName()
    }

    public func localizedSummary(chinese: Bool = AppIdentity.prefersChineseLocale) -> String {
        chinese ? summaryZH : summaryEN
    }

    public var summary: String {
        localizedSummary()
    }
}

public enum MousePresetCatalog {
    public static let logitechVendorID: Int = 0x046D
    public static let razerVendorID: Int = 0x1532
    public static let keychronVendorID: Int = 0x3434
    public static let kensingtonVendorID: Int = 0x047D
    public static let elecomVendorID: Int = 0x056E
    public static let ploopyVendorID: Int = 0x5043

    /// 通用多设备无线接收器 PID 表（免 IOHIDDeviceOpen 下仅暴露接收器级 VID:PID，不自动猜测后端具体型号）
    public static let knownWirelessReceiverPIDsByVendor: [Int: Set<Int>] = [
        logitechVendorID: [
            0xC52B, // Logitech Unifying Receiver
            0xC548, // Logi Bolt USB Receiver
            0xC534, // Logitech Nano Receiver
            0xC539, // Logitech Lightspeed Receiver
            0xC53A, // Logitech Powerplay / Lightspeed Receiver
            0xC53F, // Logitech Lightspeed Receiver
            0xC547, // Logitech Lightspeed Pro Receiver
            0xC54D  // Logitech Lightspeed Receiver
        ]
    ]

    private static let logitechMXMasterPIDs: Set<Int> = [
        0xB019, 0xB01E, 0xB023, 0xB028, 0xB034, 0xB035, 0x4069, 0x4082
    ]

    private static let logitechMXAnywherePIDs: Set<Int> = [
        0xB01F, 0xB025, 0xB02D, 0xB037, 0x4072, 0x4090
    ]

    public static let allPresets: [MousePresetDescriptor] = [
        MousePresetDescriptor(
            id: "logitech.mx-master",
            displayNameEN: "Logitech MX Master (MagSpeed + Thumbwheel)",
            displayNameZH: "罗技 MX Master 系列（MagSpeed 电磁飞轮 + 拇指横轮）",
            summaryEN: "Damped inertia with MagSpeed free-spin short tail & finger-catch stop; natural thumbwheel polarity.",
            summaryZH: "舒展阻尼惯性配合电磁自由飞轮短尾急刹，防双重惯性失控；独立保持拇指横滚轮直觉方向。",
            mode: .smoothHigh,
            speedPreset: .medium,
            stepSizeMultiplier: 0.90,
            invertHorizontalScroll: false,
            freeSpinAdaptiveDamping: true,
            preciseLowSpeed: false
        ),
        MousePresetDescriptor(
            id: "logitech.mx-anywhere",
            displayNameEN: "Logitech MX Anywhere (Compact MagSpeed)",
            displayNameZH: "罗技 MX Anywhere 系列（紧凑型 MagSpeed 飞轮）",
            summaryEN: "Damped inertia tuned for compact MagSpeed wheel with adaptive free-spin damping.",
            summaryZH: "针对紧凑型 MagSpeed 电磁滚轮调校的阻尼惯性与高速自适应短尾收敛。",
            mode: .smoothHigh,
            speedPreset: .medium,
            stepSizeMultiplier: 0.90,
            invertHorizontalScroll: false,
            freeSpinAdaptiveDamping: true,
            preciseLowSpeed: false
        ),
        MousePresetDescriptor(
            id: "logitech.g-series",
            displayNameEN: "Logitech G / PRO Series",
            displayNameZH: "罗技 G / PRO 游戏与双模滚轮鼠标",
            summaryEN: "Responsive 45ms smoothing for crisp gaming notches, compatible with G502 hyper-fast wheel.",
            summaryZH: "45ms 干脆跟手平滑，兼顾 GPX 刻度精准微调与 G502 双模无极滚轮保护。",
            mode: .smoothRegular,
            speedPreset: .medium,
            stepSizeMultiplier: 1.00,
            invertHorizontalScroll: false,
            freeSpinAdaptiveDamping: true,
            preciseLowSpeed: true
        ),
        MousePresetDescriptor(
            id: "razer.generic",
            displayNameEN: "Razer Mouse (Viper / DeathAdder / Basilisk)",
            displayNameZH: "雷蛇 Razer 系列（Viper / 炼狱蝰蛇 / 巴塞利斯蛇）",
            summaryEN: "Low-latency regular smoothing with precise slow-notch control and Basilisk Smart-Reel support.",
            summaryZH: "低延迟常规顺滑配合慢拨精细降敏，兼容巴塞利斯蛇 Smart-Reel 智能飞轮。",
            mode: .smoothRegular,
            speedPreset: .medium,
            stepSizeMultiplier: 0.95,
            invertHorizontalScroll: false,
            freeSpinAdaptiveDamping: true,
            preciseLowSpeed: true
        ),
        MousePresetDescriptor(
            id: "keychron.generic",
            displayNameEN: "Keychron Mouse (M1 / M3 / M4 / M6)",
            displayNameZH: "Keychron 鼠标系列（M1 / M3 / M4 / M6）",
            summaryEN: "Balanced damped glide with precise single-notch control and M6 infinite-wheel protection.",
            summaryZH: "均衡阻尼滑行与单格精细步幅，同时适配 M6 无极滚轮高速短阻尼收敛。",
            mode: .smoothHigh,
            speedPreset: .medium,
            stepSizeMultiplier: 0.95,
            invertHorizontalScroll: false,
            freeSpinAdaptiveDamping: true,
            preciseLowSpeed: true
        ),
        MousePresetDescriptor(
            id: "trackball.generic",
            displayNameEN: "Trackball / Scroll Ring (Kensington / Elecom / MX Ergo)",
            displayNameZH: "轨迹球与滚轮环（Kensington / 宜丽客 / MX Ergo）",
            summaryEN: "Fine low-speed control with free-spin detector disabled to prevent high-density scroll ring false triggers.",
            summaryZH: "低速精细步幅调校，显式关闭飞轮自适应短阻尼，防止高密度滚轮环快速旋转被误判截断。",
            mode: .smoothHigh,
            speedPreset: .low,
            stepSizeMultiplier: 0.80,
            invertHorizontalScroll: false,
            freeSpinAdaptiveDamping: false,
            preciseLowSpeed: true
        )
    ]

    public static func preset(withID id: String) -> MousePresetDescriptor? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return allPresets.first { $0.id == trimmed }
    }

    /// 识别通用 USB 2.4GHz 无线接收器（如罗技 Bolt `046d:c548`、Unifying `046d:c52b` 等）
    public static func isUSBWirelessReceiver(_ mouse: ConnectedMouseInfo) -> Bool {
        if let pids = knownWirelessReceiverPIDsByVendor[mouse.vendorID],
           pids.contains(mouse.productID)
        {
            return true
        }
        let lowerTransport = mouse.transport.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lowerTransport == "usb" || lowerTransport == "2.4ghz" else {
            return false
        }
        let lowerName = mouse.productName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let genericReceiverTokens = [
            "usb receiver",
            "bolt receiver",
            "logi bolt",
            "unifying",
            "nano receiver",
            "wireless receiver",
            "2.4g receiver",
            "2.4ghz receiver"
        ]
        return genericReceiverTokens.contains { lowerName.contains($0) }
    }

    /// 按「排除通用多设备接收器 -> 精确 VID:PID -> 产品名特征词 -> 厂商通用分类」顺序匹配推荐预设
    public static func recommendedPreset(for mouse: ConnectedMouseInfo) -> MousePresetDescriptor? {
        // 通用接收器下后端配对型号未知，不自动猜测具体预设，交由用户在 UI 一键选择
        if isUSBWirelessReceiver(mouse) {
            return nil
        }

        let lowerName = mouse.productName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerMfg = mouse.manufacturer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. 轨迹球与滚轮环优先识别（含罗技 MX Ergo / M575、Kensington、Elecom 等）
        let trackballTokens = [
            "trackball", "slimblade", "expert mouse", "orbit", "mx ergo", "m575", "deft", "huge", "ploopy"
        ]
        if mouse.vendorID == kensingtonVendorID
            || mouse.vendorID == elecomVendorID
            || mouse.vendorID == ploopyVendorID
            || trackballTokens.contains(where: { lowerName.contains($0) })
        {
            return preset(withID: "trackball.generic")
        }

        // 2. 罗技（0x046D）细分型号
        if mouse.vendorID == logitechVendorID || lowerMfg.contains("logitech") {
            if logitechMXMasterPIDs.contains(mouse.productID) || lowerName.contains("mx master") {
                return preset(withID: "logitech.mx-master")
            }
            if logitechMXAnywherePIDs.contains(mouse.productID) || lowerName.contains("mx anywhere") {
                return preset(withID: "logitech.mx-anywhere")
            }
            if isLogitechGSeriesName(lowerName) {
                return preset(withID: "logitech.g-series")
            }
        }

        // 3. 雷蛇（0x1532）
        if mouse.vendorID == razerVendorID || lowerMfg.contains("razer") || lowerName.contains("razer") {
            return preset(withID: "razer.generic")
        }

        // 4. Keychron（0x3434，排除纯键盘复合接口）
        if mouse.vendorID == keychronVendorID || lowerMfg.contains("keychron") || lowerName.contains("keychron") {
            if lowerName.contains("keyboard") && !lowerName.contains("mouse") {
                return nil
            }
            return preset(withID: "keychron.generic")
        }

        return nil
    }

    private static func isLogitechGSeriesName(_ lowerName: String) -> Bool {
        if lowerName.contains("g pro")
            || lowerName.contains("pro x superlight")
            || lowerName.contains("superlight")
            || lowerName.contains("lightspeed")
        {
            return true
        }
        // 匹配 "g502", "g304", "g305", "g703", "g903", "logitech g..." 等词首 token
        let words = lowerName.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        for word in words {
            if word.first == "g", word.count >= 4, word.dropFirst().allSatisfy(\.isNumber) {
                return true
            }
        }
        return false
    }
}

// MARK: - 免权限 Per-Device 当前生效配置解析器

public struct ActiveDeviceResolution: Equatable, Sendable {
    public let effectiveConfig: WheelGlideConfig
    public let activeDeviceKey: String?
    public let isMultiMouseAmbiguous: Bool
    public let candidateDeviceKeys: [String]

    public init(
        effectiveConfig: WheelGlideConfig,
        activeDeviceKey: String?,
        isMultiMouseAmbiguous: Bool,
        candidateDeviceKeys: [String]
    ) {
        self.effectiveConfig = effectiveConfig
        self.activeDeviceKey = activeDeviceKey
        self.isMultiMouseAmbiguous = isMultiMouseAmbiguous
        self.candidateDeviceKeys = candidateDeviceKeys
    }
}

public enum ActiveDeviceResolver {
    /// 基于全局配置与当前已连接外接鼠标列表，确定性计算生效配置、`activeDeviceKey` 与多鼠歧义标志：
    /// - 0 只外接鼠标：使用全局默认配置（`activeDeviceKey = nil`, `ambiguous = false`；离线 `pinnedDeviceKey` 保留在配置中供重连恢复，绝不幽灵接管）；
    /// - 1 种在线 `deviceKey`（含同一型号或同一接收器的多接口合并）：精确绑定该唯一在线 `deviceKey`（`ambiguous = false`）；
    /// - `>= 2` 种不同在线 `deviceKey`：
    ///   - 若 `pinnedDeviceKey` 当前在线（`uniqueKeys.contains(pinned)`）：采用该锁定设备的有效配置，`activeDeviceKey = pinned`, `ambiguous = false`；
    ///   - 若未锁定（或锁定设备当前离线）且所有在线鼠标解析出的 `effectiveConfig` 逐字段完全一致：采用该共同有效配置，置 `activeDeviceKey = nil`（不虚构单一物理归属，防止快捷菜单误改排序首鼠引发意外回退）, `ambiguous = false`；
    ///   - 若存在差异：诚实回退全局默认配置，置 `activeDeviceKey = nil`, `isMultiMouseAmbiguous = true`。
    public static func resolve(
        config: WheelGlideConfig,
        connectedMice: [ConnectedMouseInfo]
    ) -> ActiveDeviceResolution {
        let normalizedGlobal = config.normalized()

        var seen = Set<String>()
        var uniqueKeys: [String] = []
        for mouse in connectedMice {
            if let key = DeviceKey.normalize(mouse.deviceKey), seen.insert(key).inserted {
                uniqueKeys.append(key)
            }
        }
        uniqueKeys.sort()

        if uniqueKeys.isEmpty {
            return ActiveDeviceResolution(
                effectiveConfig: normalizedGlobal.effectiveConfig(forDeviceKey: nil),
                activeDeviceKey: nil,
                isMultiMouseAmbiguous: false,
                candidateDeviceKeys: []
            )
        }

        if uniqueKeys.count == 1 {
            let onlyKey = uniqueKeys[0]
            return ActiveDeviceResolution(
                effectiveConfig: normalizedGlobal.effectiveConfig(forDeviceKey: onlyKey),
                activeDeviceKey: onlyKey,
                isMultiMouseAmbiguous: false,
                candidateDeviceKeys: uniqueKeys
            )
        }

        // >= 2 种不同外接鼠标并存：仅当 pinnedDeviceKey 真实在线时才锁定生效
        if let pinned = normalizedGlobal.pinnedDeviceKey, uniqueKeys.contains(pinned) {
            return ActiveDeviceResolution(
                effectiveConfig: normalizedGlobal.effectiveConfig(forDeviceKey: pinned),
                activeDeviceKey: pinned,
                isMultiMouseAmbiguous: false,
                candidateDeviceKeys: uniqueKeys
            )
        }

        let resolvedConfigs = uniqueKeys.map { normalizedGlobal.effectiveConfig(forDeviceKey: $0) }
        if let firstResolved = resolvedConfigs.first,
           resolvedConfigs.dropFirst().allSatisfy({ $0 == firstResolved })
        {
            return ActiveDeviceResolution(
                effectiveConfig: firstResolved,
                activeDeviceKey: nil,
                isMultiMouseAmbiguous: false,
                candidateDeviceKeys: uniqueKeys
            )
        }

        return ActiveDeviceResolution(
            effectiveConfig: normalizedGlobal.effectiveConfig(forDeviceKey: nil),
            activeDeviceKey: nil,
            isMultiMouseAmbiguous: true,
            candidateDeviceKeys: uniqueKeys
        )
    }
}
