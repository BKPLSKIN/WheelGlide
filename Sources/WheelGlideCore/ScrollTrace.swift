import CoreGraphics
import Foundation

// MARK: - 公开零隐私排障轨迹 JSON 模型（纯英文键名，零路径/用户名/BundleID/坐标/序列号）

public enum TraceStopReason: String, Codable, Equatable, Sendable {
    case duration
    case capacity
    case manual
    case runtimeStopped
}

public enum TraceTransportKind: String, Codable, Equatable, Sendable {
    case usb
    case bluetooth
    case bluetoothLE
    case wirelessReceiver
    case other

    public static func from(mouse: ConnectedMouseInfo) -> TraceTransportKind {
        if mouse.isWirelessReceiver {
            return .wirelessReceiver
        }
        let lower = mouse.transport.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "usb", "2.4ghz":
            return .usb
        case "bluetooth":
            return .bluetooth
        case "bluetooth low energy", "bluetoothlowenergy", "ble":
            return .bluetoothLE
        default:
            return .other
        }
    }
}

public struct TraceDeviceHint: Codable, Equatable, Sendable {
    /// 规范化四位小写十六进制 `"vvvv:pppp"`（绝不含产品自由文本、序列号或 USB locationID）
    public var vidPid: String
    public var transport: TraceTransportKind
    public var reportRateHz: Int?

    public init(
        vidPid: String,
        transport: TraceTransportKind,
        reportRateHz: Int? = nil
    ) {
        self.vidPid = DeviceKey.normalize(vidPid) ?? "0000:0000"
        self.transport = transport
        self.reportRateHz = reportRateHz
    }

    public static func from(mouse: ConnectedMouseInfo) -> TraceDeviceHint {
        let hz: Int?
        if let interval = mouse.reportIntervalMicroseconds, interval > 0 {
            hz = max(1, Int((1_000_000.0 / Double(interval)).rounded()))
        } else {
            hz = nil
        }
        return TraceDeviceHint(
            vidPid: mouse.deviceKey,
            transport: .from(mouse: mouse),
            reportRateHz: hz
        )
    }
}

public struct TraceSanitizedConfig: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var mode: ScrollMode
    public var speedPreset: ScrollSpeedPreset
    public var stepSizeMultiplier: Double
    public var invertVerticalScroll: Bool
    public var invertHorizontalScroll: Bool
    public var preciseLowSpeed: Bool
    public var fastScrollFlywheel: Bool
    public var instantReverseStop: Bool
    public var freeSpinAdaptiveDamping: Bool
    public var shiftToHorizontal: Bool
    public var optionToPrecise: Bool
    public var controlToFastPage: Bool
    public var commandToZoom: Bool
    public var excludedAppCount: Int

    public init(from config: WheelGlideConfig) {
        let clean = config.normalized()
        self.isEnabled = clean.isEnabled
        self.mode = clean.mode
        self.speedPreset = clean.speedPreset
        self.stepSizeMultiplier = clean.stepSizeMultiplier
        self.invertVerticalScroll = clean.invertMouseScroll
        self.invertHorizontalScroll = clean.invertHorizontalScroll
        self.preciseLowSpeed = clean.preciseLowSpeed
        self.fastScrollFlywheel = clean.fastScrollFlywheel
        self.instantReverseStop = clean.instantReverseStop
        self.freeSpinAdaptiveDamping = clean.freeSpinAdaptiveDamping
        self.shiftToHorizontal = clean.shiftToHorizontal
        self.optionToPrecise = clean.optionToPrecise
        self.controlToFastPage = clean.controlToFastPage
        self.commandToZoom = clean.commandToZoom
        self.excludedAppCount = clean.excludedBundleIDs.count
    }

    public func toEngineConfig() -> WheelGlideConfig {
        WheelGlideConfig(
            isEnabled: isEnabled,
            invertMouseScroll: invertVerticalScroll,
            mode: mode,
            speedPreset: speedPreset,
            stepSizeMultiplier: stepSizeMultiplier,
            preciseLowSpeed: preciseLowSpeed,
            fastScrollFlywheel: fastScrollFlywheel,
            instantReverseStop: instantReverseStop,
            shiftToHorizontal: shiftToHorizontal,
            optionToPrecise: optionToPrecise,
            controlToFastPage: controlToFastPage,
            commandToZoom: commandToZoom,
            sideButtonsBackForward: false,
            excludedBundleIDs: [ScrollTraceReplayer.syntheticExcludedBundlePlaceholder],
            invertHorizontalScroll: invertHorizontalScroll,
            freeSpinAdaptiveDamping: freeSpinAdaptiveDamping
        )
    }

    /// 供运行时与回放器共用的统一配置切换封口判据（防止录制期改极性/倍率/设备归属后回放分叉或残留旧档曲线）
    public static func shouldSealActiveMotion(
        previous: TraceSanitizedConfig,
        updated: TraceSanitizedConfig,
        deviceKeyChanged: Bool = false,
        isExcludedFrontmostApp: Bool
    ) -> Bool {
        if (!updated.isEnabled && previous.isEnabled) || isExcludedFrontmostApp || deviceKeyChanged {
            return true
        }
        return previous.mode != updated.mode
            || previous.speedPreset != updated.speedPreset
            || abs(previous.stepSizeMultiplier - updated.stepSizeMultiplier) > 1e-9
            || previous.invertVerticalScroll != updated.invertVerticalScroll
            || previous.invertHorizontalScroll != updated.invertHorizontalScroll
            || previous.preciseLowSpeed != updated.preciseLowSpeed
            || previous.fastScrollFlywheel != updated.fastScrollFlywheel
            || previous.instantReverseStop != updated.instantReverseStop
            || previous.freeSpinAdaptiveDamping != updated.freeSpinAdaptiveDamping
            || previous.shiftToHorizontal != updated.shiftToHorizontal
            || previous.optionToPrecise != updated.optionToPrecise
            || previous.controlToFastPage != updated.controlToFastPage
    }
}

public struct TraceDisplayContext: Codable, Equatable, Sendable {
    public var viewportWidth: Double
    public var viewportHeight: Double
    public var refreshRateHz: Double

    public init(viewportWidth: Double, viewportHeight: Double, refreshRateHz: Double) {
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.refreshRateHz = ScrollEngineStateMachine.clampRefreshRate(refreshRateHz)
    }

    public var isValidBounds: Bool {
        viewportWidth.isFinite && viewportHeight.isFinite && refreshRateHz.isFinite
            && viewportWidth > 0 && viewportWidth <= 1_000_000
            && viewportHeight > 0 && viewportHeight <= 1_000_000
            && refreshRateHz >= 30 && refreshRateHz <= 480
    }
}

public enum TraceEntryKind: String, Codable, Equatable, Sendable {
    case scrollInput
    case continuousBypass
    case timerFrame
    case sealControl
    case configChanged
}

public struct TraceAxisRawDelta: Codable, Equatable, Sendable {
    public var point: Int64
    public var line: Int64
    public var fixed: Double

    public init(point: Int64, line: Int64, fixed: Double) {
        self.point = point
        self.line = line
        self.fixed = fixed.isFinite ? fixed : 0.0
    }
}

public struct TraceRawInputPayload: Codable, Equatable, Sendable {
    public var hardwareRelativeNs: Int64?
    public var isContinuous: Bool
    public var isTablet: Bool
    public var scrollPhaseRaw: Int64
    public var momentumPhaseRaw: Int64
    /// 标准修饰键位图：bit0=alphaShift, bit1=shift, bit2=control, bit3=option, bit4=command
    public var modifiersMask: UInt8
    public var vertical: TraceAxisRawDelta
    public var horizontal: TraceAxisRawDelta

    public init(
        hardwareRelativeNs: Int64?,
        isContinuous: Bool,
        isTablet: Bool,
        scrollPhaseRaw: Int64,
        momentumPhaseRaw: Int64,
        modifiersMask: UInt8,
        vertical: TraceAxisRawDelta,
        horizontal: TraceAxisRawDelta
    ) {
        self.hardwareRelativeNs = hardwareRelativeNs
        self.isContinuous = isContinuous
        self.isTablet = isTablet
        self.scrollPhaseRaw = scrollPhaseRaw
        self.momentumPhaseRaw = momentumPhaseRaw
        self.modifiersMask = modifiersMask & 0x1F
        self.vertical = vertical
        self.horizontal = horizontal
    }
}

public enum TraceOutputPacketKind: String, Codable, Equatable, Sendable {
    case pixel
    case line
    case zoomIn
    case zoomOut
    case shortcut
}

public struct TraceSubmittedFrame: Codable, Equatable, Sendable {
    public var kind: TraceOutputPacketKind
    public var pixelY: Int32
    public var pixelX: Int32
    public var lineY: Int32
    public var lineX: Int32
    public var scrollPhaseRaw: UInt32
    public var momentumPhaseRaw: UInt32
    public var modifiersMask: UInt8

    public init(
        kind: TraceOutputPacketKind,
        pixelY: Int32 = 0,
        pixelX: Int32 = 0,
        lineY: Int32 = 0,
        lineX: Int32 = 0,
        scrollPhaseRaw: UInt32 = 0,
        momentumPhaseRaw: UInt32 = 0,
        modifiersMask: UInt8 = 0
    ) {
        self.kind = kind
        self.pixelY = pixelY
        self.pixelX = pixelX
        self.lineY = lineY
        self.lineX = lineX
        self.scrollPhaseRaw = scrollPhaseRaw
        self.momentumPhaseRaw = momentumPhaseRaw
        self.modifiersMask = modifiersMask & 0x1F
    }
}

public struct TraceEntry: Codable, Equatable, Sendable {
    public var index: Int
    public var elapsedNs: UInt64
    public var kind: TraceEntryKind
    public var isExcludedApp: Bool
    public var swallowedOriginal: Bool
    public var deviceKeyChanged: Bool?
    public var display: TraceDisplayContext?
    public var updatedConfig: TraceSanitizedConfig?
    public var input: TraceRawInputPayload?
    public var scheduledPixelsY: Int32
    public var scheduledPixelsX: Int32
    public var droppedPixelsY: Int32
    public var droppedPixelsX: Int32
    public var submittedFrames: [TraceSubmittedFrame]

    public init(
        index: Int,
        elapsedNs: UInt64,
        kind: TraceEntryKind,
        isExcludedApp: Bool = false,
        swallowedOriginal: Bool = false,
        deviceKeyChanged: Bool? = nil,
        display: TraceDisplayContext? = nil,
        updatedConfig: TraceSanitizedConfig? = nil,
        input: TraceRawInputPayload? = nil,
        scheduledPixelsY: Int32 = 0,
        scheduledPixelsX: Int32 = 0,
        droppedPixelsY: Int32 = 0,
        droppedPixelsX: Int32 = 0,
        submittedFrames: [TraceSubmittedFrame] = []
    ) {
        self.index = index
        self.elapsedNs = elapsedNs
        self.kind = kind
        self.isExcludedApp = isExcludedApp
        self.swallowedOriginal = swallowedOriginal
        self.deviceKeyChanged = deviceKeyChanged
        self.display = display
        self.updatedConfig = updatedConfig
        self.input = input
        self.scheduledPixelsY = scheduledPixelsY
        self.scheduledPixelsX = scheduledPixelsX
        self.droppedPixelsY = droppedPixelsY
        self.droppedPixelsX = droppedPixelsX
        self.submittedFrames = submittedFrames
    }
}

public struct ScrollTraceRecording: Codable, Equatable, Sendable {
    public static let formatIdentifier = "wheelglide.scroll-trace"
    public static let currentSchemaVersion = 1
    public static let maxSlotCapacity = 512

    public var format: String
    public var schemaVersion: Int
    public var engineVersion: String
    public var epochOffsetNs: UInt64
    public var durationLimitNs: UInt64
    public var stoppedAtNs: UInt64
    public var stopReason: TraceStopReason
    public var startedFromIdleState: Bool
    public var initialWirePhase: WirePhaseState?
    public var initialWarmSeed: ScrollEngineStateMachine.IdleWarmStateSeed?
    public var initialConfig: TraceSanitizedConfig
    public var initialDisplay: TraceDisplayContext
    public var deviceHint: TraceDeviceHint?
    public var entries: [TraceEntry]

    public init(
        format: String = ScrollTraceRecording.formatIdentifier,
        schemaVersion: Int = ScrollTraceRecording.currentSchemaVersion,
        engineVersion: String = "1.1.0",
        epochOffsetNs: UInt64 = 0,
        durationLimitNs: UInt64,
        stoppedAtNs: UInt64,
        stopReason: TraceStopReason,
        startedFromIdleState: Bool = true,
        initialWirePhase: WirePhaseState? = nil,
        initialWarmSeed: ScrollEngineStateMachine.IdleWarmStateSeed? = nil,
        initialConfig: TraceSanitizedConfig,
        initialDisplay: TraceDisplayContext,
        deviceHint: TraceDeviceHint? = nil,
        entries: [TraceEntry]
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.engineVersion = engineVersion
        self.epochOffsetNs = epochOffsetNs
        self.durationLimitNs = durationLimitNs
        self.stoppedAtNs = stoppedAtNs
        self.stopReason = stopReason
        self.startedFromIdleState = startedFromIdleState
        self.initialWirePhase = initialWirePhase
        self.initialWarmSeed = initialWarmSeed
        self.initialConfig = initialConfig
        self.initialDisplay = initialDisplay
        self.deviceHint = deviceHint
        self.entries = entries
    }

    public func encodePrettyJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return text
    }
}

// MARK: - 修饰键紧凑位图编解码辅助

public enum TraceModifierBits {
    public static let alphaShiftBit: UInt8 = 1 << 0
    public static let shiftBit: UInt8 = 1 << 1
    public static let controlBit: UInt8 = 1 << 2
    public static let optionBit: UInt8 = 1 << 3
    public static let commandBit: UInt8 = 1 << 4

    @inline(__always)
    public static func pack(_ rawFlags: UInt64) -> UInt8 {
        let flags = CGEventFlags(rawValue: rawFlags)
        var mask: UInt8 = 0
        if flags.contains(.maskAlphaShift) { mask |= alphaShiftBit }
        if flags.contains(.maskShift) { mask |= shiftBit }
        if flags.contains(.maskControl) { mask |= controlBit }
        if flags.contains(.maskAlternate) { mask |= optionBit }
        if flags.contains(.maskCommand) { mask |= commandBit }
        return mask
    }

    @inline(__always)
    public static func unpack(_ mask: UInt8) -> UInt64 {
        var flags: CGEventFlags = []
        if (mask & alphaShiftBit) != 0 { flags.insert(.maskAlphaShift) }
        if (mask & shiftBit) != 0 { flags.insert(.maskShift) }
        if (mask & controlBit) != 0 { flags.insert(.maskControl) }
        if (mask & optionBit) != 0 { flags.insert(.maskAlternate) }
        if (mask & commandBit) != 0 { flags.insert(.maskCommand) }
        return flags.rawValue
    }
}

// MARK: - 预分配双缓冲定长 512 槽零堆分配零拷贝 POD 采集器（tapRunLoop 锁内 O(1) 页指针交换）

struct RawTracePacketPOD: Equatable, Sendable {
    var kindRaw: UInt8 = 0 // 0=pixel, 1=line, 2=zoomIn, 3=zoomOut, 4=shortcut
    var modifiersMask: UInt8 = 0
    var scrollPhaseRaw: UInt32 = 0
    var momentumPhaseRaw: UInt32 = 0
    var pixelY: Int32 = 0
    var pixelX: Int32 = 0
    var lineY: Int32 = 0
    var lineX: Int32 = 0

    static func from(_ output: SyntheticEventOutput) -> RawTracePacketPOD {
        switch output {
        case let .pixelScroll(py, px, sp, mp, _, flags):
            return RawTracePacketPOD(
                kindRaw: 0,
                modifiersMask: TraceModifierBits.pack(flags),
                scrollPhaseRaw: sp,
                momentumPhaseRaw: mp,
                pixelY: py,
                pixelX: px,
                lineY: 0,
                lineX: 0
            )
        case let .lineScroll(py, px, ly, lx, _, flags):
            return RawTracePacketPOD(
                kindRaw: 1,
                modifiersMask: TraceModifierBits.pack(flags),
                scrollPhaseRaw: 0,
                momentumPhaseRaw: 0,
                pixelY: py,
                pixelX: px,
                lineY: ly,
                lineX: lx
            )
        case let .keyShortcut(keyCode, flags):
            let kind: UInt8
            if keyCode == VirtualKeyCode.ansiEqualPlus {
                kind = 2
            } else if keyCode == VirtualKeyCode.ansiMinus {
                kind = 3
            } else {
                kind = 4
            }
            return RawTracePacketPOD(
                kindRaw: kind,
                modifiersMask: TraceModifierBits.pack(flags)
            )
        }
    }

    func toSubmittedFrame() -> TraceSubmittedFrame {
        let kind: TraceOutputPacketKind = switch kindRaw {
        case 0: .pixel
        case 1: .line
        case 2: .zoomIn
        case 3: .zoomOut
        default: .shortcut
        }
        return TraceSubmittedFrame(
            kind: kind,
            pixelY: pixelY,
            pixelX: pixelX,
            lineY: lineY,
            lineX: lineX,
            scrollPhaseRaw: scrollPhaseRaw,
            momentumPhaseRaw: momentumPhaseRaw,
            modifiersMask: modifiersMask
        )
    }
}

struct RawTraceConfigPOD: Equatable, Sendable {
    var modeRaw: UInt8 = 2
    var speedRaw: UInt8 = 1
    var flagsMask: UInt16 = 0
    var stepMultiplier: Double = 1.0
    var excludedCount: Int32 = 0

    static func from(_ cfg: WheelGlideConfig) -> RawTraceConfigPOD {
        let modeVal: UInt8 = switch cfg.mode {
        case .linear: 0
        case .smoothRegular: 1
        case .smoothHigh: 2
        }
        let speedVal: UInt8 = switch cfg.speedPreset {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
        var bits: UInt16 = 0
        if cfg.isEnabled { bits |= (1 << 0) }
        if cfg.invertMouseScroll { bits |= (1 << 1) }
        if cfg.invertHorizontalScroll { bits |= (1 << 2) }
        if cfg.preciseLowSpeed { bits |= (1 << 3) }
        if cfg.fastScrollFlywheel { bits |= (1 << 4) }
        if cfg.instantReverseStop { bits |= (1 << 5) }
        if cfg.freeSpinAdaptiveDamping { bits |= (1 << 6) }
        if cfg.shiftToHorizontal { bits |= (1 << 7) }
        if cfg.optionToPrecise { bits |= (1 << 8) }
        if cfg.controlToFastPage { bits |= (1 << 9) }
        if cfg.commandToZoom { bits |= (1 << 10) }

        return RawTraceConfigPOD(
            modeRaw: modeVal,
            speedRaw: speedVal,
            flagsMask: bits,
            stepMultiplier: cfg.stepSizeMultiplier,
            excludedCount: Int32(clamping: cfg.excludedBundleIDs.count)
        )
    }

    func toSanitizedConfig() -> TraceSanitizedConfig {
        let mode: ScrollMode = switch modeRaw {
        case 0: .linear
        case 1: .smoothRegular
        default: .smoothHigh
        }
        let speed: ScrollSpeedPreset = switch speedRaw {
        case 0: .low
        case 2: .high
        default: .medium
        }
        let dummyExcluded = Array(repeating: "excluded.placeholder", count: max(0, Int(excludedCount)))
        let rebuilt = WheelGlideConfig(
            isEnabled: (flagsMask & (1 << 0)) != 0,
            invertMouseScroll: (flagsMask & (1 << 1)) != 0,
            mode: mode,
            speedPreset: speed,
            stepSizeMultiplier: stepMultiplier,
            preciseLowSpeed: (flagsMask & (1 << 3)) != 0,
            fastScrollFlywheel: (flagsMask & (1 << 4)) != 0,
            instantReverseStop: (flagsMask & (1 << 5)) != 0,
            shiftToHorizontal: (flagsMask & (1 << 7)) != 0,
            optionToPrecise: (flagsMask & (1 << 8)) != 0,
            controlToFastPage: (flagsMask & (1 << 9)) != 0,
            commandToZoom: (flagsMask & (1 << 10)) != 0,
            sideButtonsBackForward: false,
            excludedBundleIDs: dummyExcluded,
            invertHorizontalScroll: (flagsMask & (1 << 2)) != 0,
            freeSpinAdaptiveDamping: (flagsMask & (1 << 6)) != 0
        )
        var sanitized = TraceSanitizedConfig(from: rebuilt)
        sanitized.excludedAppCount = max(0, Int(excludedCount))
        return sanitized
    }
}

struct RawTraceSlotPOD: Equatable, Sendable {
    static let maxInlinePackets = 8

    var elapsedNs: UInt64 = 0
    var hardwareRelativeNs: Int64 = 0
    var kindRaw: UInt8 = 0 // 0=scrollInput, 1=continuousBypass, 2=timerFrame, 3=sealControl, 4=configChanged
    var hasHardwareTimestamp: UInt8 = 0
    var hasDisplayOverride: UInt8 = 0
    var deviceKeyChanged: UInt8 = 0
    var isExcludedApp: UInt8 = 0
    var swallowedOriginal: UInt8 = 0
    var isContinuous: UInt8 = 0
    var isTablet: UInt8 = 0
    var modifiersMask: UInt8 = 0
    var inputScrollPhase: Int64 = 0
    var inputMomentumPhase: Int64 = 0
    var pointDeltaY: Int64 = 0
    var pointDeltaX: Int64 = 0
    var lineDeltaY: Int64 = 0
    var lineDeltaX: Int64 = 0
    var fixedDeltaY: Double = 0.0
    var fixedDeltaX: Double = 0.0
    var viewportWidth: Double = 1920.0
    var viewportHeight: Double = 1080.0
    var refreshRateHz: Double = 120.0
    var scheduledPixelsY: Int32 = 0
    var scheduledPixelsX: Int32 = 0
    var droppedPixelsY: Int32 = 0
    var droppedPixelsX: Int32 = 0
    var configPayload = RawTraceConfigPOD()
    var packetCount: UInt8 = 0
    var p0 = RawTracePacketPOD()
    var p1 = RawTracePacketPOD()
    var p2 = RawTracePacketPOD()
    var p3 = RawTracePacketPOD()
    var p4 = RawTracePacketPOD()
    var p5 = RawTracePacketPOD()
    var p6 = RawTracePacketPOD()
    var p7 = RawTracePacketPOD()

    mutating func setOutputs(_ outputs: [SyntheticEventOutput]) {
        let limit = min(outputs.count, Self.maxInlinePackets)
        packetCount = UInt8(limit)
        if limit > 0 { p0 = .from(outputs[0]) }
        if limit > 1 { p1 = .from(outputs[1]) }
        if limit > 2 { p2 = .from(outputs[2]) }
        if limit > 3 { p3 = .from(outputs[3]) }
        if limit > 4 { p4 = .from(outputs[4]) }
        if limit > 5 { p5 = .from(outputs[5]) }
        if limit > 6 { p6 = .from(outputs[6]) }
        if limit > 7 { p7 = .from(outputs[7]) }
    }

    func toTraceEntry(at index: Int) -> TraceEntry {
        let kind: TraceEntryKind = switch kindRaw {
        case 0: .scrollInput
        case 1: .continuousBypass
        case 2: .timerFrame
        case 3: .sealControl
        default: .configChanged
        }

        let displayCtx: TraceDisplayContext? = hasDisplayOverride != 0
            ? TraceDisplayContext(
                viewportWidth: viewportWidth,
                viewportHeight: viewportHeight,
                refreshRateHz: refreshRateHz
            )
            : nil

        let inputPayload: TraceRawInputPayload?
        if kind == .scrollInput || kind == .continuousBypass {
            inputPayload = TraceRawInputPayload(
                hardwareRelativeNs: hasHardwareTimestamp != 0 ? hardwareRelativeNs : nil,
                isContinuous: isContinuous != 0,
                isTablet: isTablet != 0,
                scrollPhaseRaw: inputScrollPhase,
                momentumPhaseRaw: inputMomentumPhase,
                modifiersMask: modifiersMask,
                vertical: TraceAxisRawDelta(point: pointDeltaY, line: lineDeltaY, fixed: fixedDeltaY),
                horizontal: TraceAxisRawDelta(point: pointDeltaX, line: lineDeltaX, fixed: fixedDeltaX)
            )
        } else {
            inputPayload = nil
        }

        let updatedCfg: TraceSanitizedConfig? = (kind == .configChanged)
            ? configPayload.toSanitizedConfig()
            : nil

        var frames: [TraceSubmittedFrame] = []
        let n = Int(packetCount)
        if n > 0 {
            frames.reserveCapacity(n)
            if n > 0 { frames.append(p0.toSubmittedFrame()) }
            if n > 1 { frames.append(p1.toSubmittedFrame()) }
            if n > 2 { frames.append(p2.toSubmittedFrame()) }
            if n > 3 { frames.append(p3.toSubmittedFrame()) }
            if n > 4 { frames.append(p4.toSubmittedFrame()) }
            if n > 5 { frames.append(p5.toSubmittedFrame()) }
            if n > 6 { frames.append(p6.toSubmittedFrame()) }
            if n > 7 { frames.append(p7.toSubmittedFrame()) }
        }

        return TraceEntry(
            index: index,
            elapsedNs: elapsedNs,
            kind: kind,
            isExcludedApp: isExcludedApp != 0,
            swallowedOriginal: swallowedOriginal != 0,
            deviceKeyChanged: (kind == .configChanged && deviceKeyChanged != 0) ? true : nil,
            display: displayCtx,
            updatedConfig: updatedCfg,
            input: inputPayload,
            scheduledPixelsY: scheduledPixelsY,
            scheduledPixelsX: scheduledPixelsX,
            droppedPixelsY: droppedPixelsY,
            droppedPixelsX: droppedPixelsX,
            submittedFrames: frames
        )
    }
}

/// 512 槽预触页原始存储页（支持 O(1) 引用所有权移交，消除实时锁内 188KB 数组分配拷贝）
final class PreallocatedSlotPage: @unchecked Sendable {
    static let capacity = ScrollTraceRecording.maxSlotCapacity
    let storage: UnsafeMutablePointer<RawTraceSlotPOD>

    init() {
        let ptr = UnsafeMutablePointer<RawTraceSlotPOD>.allocate(capacity: Self.capacity)
        ptr.initialize(repeating: RawTraceSlotPOD(), count: Self.capacity)
        self.storage = ptr
    }

    deinit {
        storage.deinitialize(count: Self.capacity)
        storage.deallocate()
    }
}

/// 双缓冲预分配 512 槽采集器：普通写槽与封存快照在实时锁内均 100% 零堆分配、零大块内存拷贝
final class PreallocatedTraceBuffer: @unchecked Sendable {
    static let capacity = ScrollTraceRecording.maxSlotCapacity

    private var activePage: PreallocatedSlotPage?
    private var standbyPage: PreallocatedSlotPage?

    private(set) var isActive: Bool = false
    private(set) var generation: UInt64 = 0
    private(set) var startMonotonicNs: UInt64 = 0
    private(set) var epochOffsetNs: UInt64 = 0
    private(set) var durationLimitNs: UInt64 = 3_000_000_000
    private(set) var hardwareAnchorNs: UInt64 = 0
    private(set) var hasHardwareAnchor: Bool = false
    private(set) var startedFromIdleState: Bool = true
    private(set) var initialWirePhase: WirePhaseState = .idle
    private(set) var initialWarmSeed: ScrollEngineStateMachine.IdleWarmStateSeed?
    private(set) var initialConfig = TraceSanitizedConfig(from: WheelGlideConfig(invertMouseScroll: true))
    private(set) var initialDisplay = TraceDisplayContext(viewportWidth: 1920, viewportHeight: 1080, refreshRateHz: 120)
    private(set) var deviceHint: TraceDeviceHint?
    private(set) var writeCount: Int = 0

    init() {
        // 初始化时一次性预分配并触页两块 512 槽缓冲页（双缓冲乒乓切换）
        self.activePage = PreallocatedSlotPage()
        self.standbyPage = PreallocatedSlotPage()
    }

    /// 后台编码完成后归还已消费的槽位页供下次录制复用
    func recyclePage(_ page: PreallocatedSlotPage) {
        if activePage == nil {
            activePage = page
        } else if standbyPage == nil {
            standbyPage = page
        }
    }

    /// 在非实时的 `startTraceRecording` 控制入口确保双缓冲页齐备
    func ensurePagesPreparedOutsideHotPath() {
        if activePage == nil {
            activePage = PreallocatedSlotPage()
        }
        if standbyPage == nil {
            standbyPage = PreallocatedSlotPage()
        }
    }

    func begin(
        atMonotonicNs nowNs: UInt64,
        epochOffsetNs: UInt64 = 0,
        hardwareAnchorNs: UInt64 = 0,
        hasHardwareAnchor: Bool = false,
        durationLimitNs: UInt64,
        startedFromIdle: Bool,
        initialWirePhase: WirePhaseState = .idle,
        initialWarmSeed: ScrollEngineStateMachine.IdleWarmStateSeed? = nil,
        initialConfig: TraceSanitizedConfig,
        initialDisplay: TraceDisplayContext,
        deviceHint: TraceDeviceHint?
    ) -> UInt64 {
        ensurePagesPreparedOutsideHotPath()
        generation &+= 1
        isActive = true
        startMonotonicNs = nowNs
        self.epochOffsetNs = epochOffsetNs
        self.hardwareAnchorNs = hardwareAnchorNs
        self.hasHardwareAnchor = hasHardwareAnchor
        self.durationLimitNs = max(10_000_000, durationLimitNs)
        startedFromIdleState = startedFromIdle
        self.initialWirePhase = initialWirePhase
        self.initialWarmSeed = initialWarmSeed
        self.initialConfig = initialConfig
        self.initialDisplay = initialDisplay
        self.deviceHint = deviceHint
        writeCount = 0
        return generation
    }

    @inline(__always)
    func elapsedNs(at nowNs: UInt64) -> UInt64 {
        nowNs >= startMonotonicNs ? (nowNs - startMonotonicNs) : 0
    }

    @inline(__always)
    func isExpired(at nowNs: UInt64) -> Bool {
        guard isActive else { return false }
        return elapsedNs(at: nowNs) >= durationLimitNs
    }

    @inline(__always)
    func relativeHardwareNs(for rawHardwareNs: UInt64) -> (hasValue: UInt8, deltaNs: Int64) {
        guard rawHardwareNs > 0 else { return (0, 0) }
        if !hasHardwareAnchor {
            hardwareAnchorNs = rawHardwareNs
            hasHardwareAnchor = true
            return (1, 0)
        }
        if rawHardwareNs >= hardwareAnchorNs {
            let diff = rawHardwareNs - hardwareAnchorNs
            return (1, Int64(clamping: diff))
        } else {
            let diff = hardwareAnchorNs - rawHardwareNs
            return (1, -Int64(clamping: diff))
        }
    }

    /// 锁内零堆分配写入单槽；返回 `true` 表示写完此槽后已满 `512` 条需立即封存
    @inline(__always)
    func appendSlot(_ slot: RawTraceSlotPOD) -> Bool {
        guard isActive, let page = activePage, writeCount < Self.capacity else {
            return isActive
        }
        page.storage[writeCount] = slot
        writeCount += 1
        return writeCount >= Self.capacity
    }

    /// 锁内 O(1) 指针交换封存快照（0 次数组分配、0 字节槽位拷贝），移交后台 `.utility` 线程转换与编码
    func finishAndSnapshot(atMonotonicNs nowNs: UInt64, reason: TraceStopReason) -> FrozenTraceSnapshot? {
        guard isActive, let finishedPage = activePage else { return nil }
        isActive = false
        let usedCount = min(writeCount, Self.capacity)
        writeCount = 0

        // O(1) 切换备用预分配页
        activePage = standbyPage
        standbyPage = nil

        let stoppedElapsed = min(elapsedNs(at: nowNs), reason == .duration ? durationLimitNs : UInt64.max)
        return FrozenTraceSnapshot(
            generation: generation,
            epochOffsetNs: epochOffsetNs,
            durationLimitNs: durationLimitNs,
            stoppedAtNs: stoppedElapsed,
            stopReason: reason,
            startedFromIdleState: startedFromIdleState,
            initialWirePhase: initialWirePhase,
            initialWarmSeed: initialWarmSeed,
            initialConfig: initialConfig,
            initialDisplay: initialDisplay,
            deviceHint: deviceHint,
            page: finishedPage,
            usedSlotCount: usedCount
        )
    }
}

struct FrozenTraceSnapshot: Sendable {
    let generation: UInt64
    let epochOffsetNs: UInt64
    let durationLimitNs: UInt64
    let stoppedAtNs: UInt64
    let stopReason: TraceStopReason
    let startedFromIdleState: Bool
    let initialWirePhase: WirePhaseState
    let initialWarmSeed: ScrollEngineStateMachine.IdleWarmStateSeed?
    let initialConfig: TraceSanitizedConfig
    let initialDisplay: TraceDisplayContext
    let deviceHint: TraceDeviceHint?
    let page: PreallocatedSlotPage
    let usedSlotCount: Int

    /// 仅在后台 `.utility` 队列或离线测试线程调用：将冻结页解码为 `ScrollTraceRecording`
    func buildRecording() -> ScrollTraceRecording {
        let count = min(max(0, usedSlotCount), PreallocatedSlotPage.capacity)
        var entries: [TraceEntry] = []
        entries.reserveCapacity(count)
        for idx in 0..<count {
            entries.append(page.storage[idx].toTraceEntry(at: idx))
        }
        return ScrollTraceRecording(
            epochOffsetNs: epochOffsetNs,
            durationLimitNs: durationLimitNs,
            stoppedAtNs: stoppedAtNs,
            stopReason: stopReason,
            startedFromIdleState: startedFromIdleState,
            initialWirePhase: startedFromIdleState ? nil : initialWirePhase,
            initialWarmSeed: initialWarmSeed,
            initialConfig: initialConfig,
            initialDisplay: initialDisplay,
            deviceHint: deviceHint,
            entries: entries
        )
    }
}

// MARK: - 确定性轨迹回放器与强不变量验证引擎（ScrollTraceReplayer）

public enum ScrollTraceInvariantViolation: Equatable, Sendable {
    case invalidFormatOrBounds(detail: String)
    case phaseMutualExclusion(entryIndex: Int, frameIndex: Int)
    case lineScrollCarriesPhase(entryIndex: Int, frameIndex: Int)
    case zeroDeltaInActiveMotionPhase(entryIndex: Int, frameIndex: Int)
    case nonZeroDeltaInTerminalMarker(entryIndex: Int, frameIndex: Int)
    case invalidPhaseTransition(entryIndex: Int, frameIndex: Int, detail: String)
    case gestureEndedWithoutFollowupInBatch(entryIndex: Int)
    case entryAccountingMismatch(entryIndex: Int, detail: String)
    case unclosedTerminalWirePhase(WirePhaseState)
    case pixelConservationMismatch(axis: ScrollAxis, scheduled: Int, emitted: Int, dropped: Int)
}

public struct ScrollTraceFrameMismatch: Equatable, Sendable {
    public let entryIndex: Int
    public let expected: [TraceSubmittedFrame]
    public let actual: [TraceSubmittedFrame]

    public init(entryIndex: Int, expected: [TraceSubmittedFrame], actual: [TraceSubmittedFrame]) {
        self.entryIndex = entryIndex
        self.expected = expected
        self.actual = actual
    }
}

public struct ScrollTraceReplayReport: Equatable, Sendable {
    public let replayedEntryCount: Int
    public let drainedExtraFramesCount: Int
    public let finalWirePhase: WirePhaseState
    public let finalIsAnimating: Bool
    public let scheduledPixelsY: Int
    public let emittedPixelsY: Int
    public let droppedPixelsY: Int
    public let scheduledPixelsX: Int
    public let emittedPixelsX: Int
    public let droppedPixelsX: Int
    public let violations: [ScrollTraceInvariantViolation]
    public let frameMismatches: [ScrollTraceFrameMismatch]
    public let privacyViolations: [String]

    public var isValid: Bool {
        violations.isEmpty && frameMismatches.isEmpty && privacyViolations.isEmpty
    }
}

public enum ScrollTraceReplayer {
    public static let syntheticExcludedBundlePlaceholder = "trace.excluded.target"
    public static let syntheticNormalBundlePlaceholder = "trace.normal.target"

    /// 解析脱敏轨迹 JSON 字符串并执行完整结构边界检查、回放、隐私红线扫描与不变量校验
    public static func replayJSON(
        _ jsonString: String,
        drainRemainingFrames: Bool = true
    ) throws -> ScrollTraceReplayReport {
        let privacyIssues = scanPrivacyViolations(inJSON: jsonString)
        let decoder = JSONDecoder()
        decoder.userInfo[WheelGlideConfig.naturalScrollingUserInfoKey] = true
        let recording = try decoder.decode(ScrollTraceRecording.self, from: Data(jsonString.utf8))
        return replay(recording, drainRemainingFrames: drainRemainingFrames, additionalPrivacyViolations: privacyIssues)
    }

    /// 对 `ScrollTraceRecording` 执行确定性状态机重放，强校验：
    /// 1. 格式、容量与视口边界合法性；
    /// 2. 所有条目（含非冷态起点）`scrollPhase` 与 `momentumPhase` 100% 互斥及紧邻后继义务（I-1~I-3）；
    /// 3. 逐条批准预算、显式丢弃账、原包吞放处分与已提交帧一致性；
    /// 4. 终态 `wirePhase == .idle` 完整闭合（含 `1px` 微步）与双轴像素严格守恒（`scheduled == emitted + dropped`）。
    public static func replay(
        _ recording: ScrollTraceRecording,
        drainRemainingFrames: Bool = true,
        additionalPrivacyViolations: [String] = []
    ) -> ScrollTraceReplayReport {
        var violations: [ScrollTraceInvariantViolation] = []
        var mismatches: [ScrollTraceFrameMismatch] = []

        if recording.format != ScrollTraceRecording.formatIdentifier {
            violations.append(.invalidFormatOrBounds(detail: "unexpected format \(recording.format)"))
        }
        if recording.schemaVersion != ScrollTraceRecording.currentSchemaVersion {
            violations.append(.invalidFormatOrBounds(detail: "unsupported schemaVersion \(recording.schemaVersion)"))
        }
        if recording.entries.count > ScrollTraceRecording.maxSlotCapacity {
            violations.append(.invalidFormatOrBounds(detail: "entry count \(recording.entries.count) exceeds \(ScrollTraceRecording.maxSlotCapacity)"))
        }
        if !recording.initialDisplay.isValidBounds {
            violations.append(.invalidFormatOrBounds(detail: "invalid initialDisplay bounds"))
        }

        let startMonoSec = Double(recording.epochOffsetNs) * 1e-9
        var stateMachine = ScrollEngineStateMachine()
        if recording.startedFromIdleState {
            stateMachine.restoreIdleWarmSeed(
                recording.initialWarmSeed,
                atMonotonicSeconds: startMonoSec,
                atHardwareSeconds: 0.0
            )
        }

        var currentSanitizedCfg = recording.initialConfig
        var currentConfig = currentSanitizedCfg.toEngineConfig()
        var currentDisplay = recording.initialDisplay

        let initialWire = recording.startedFromIdleState ? .idle : (recording.initialWirePhase ?? .idle)
        var recordedChecker = WirePhaseSequenceValidator(initialWirePhase: initialWire)
        var checkerState = WirePhaseSequenceValidator(initialWirePhase: .idle)

        var totalScheduledY = 0
        var totalScheduledX = 0
        var totalEmittedY = 0
        var totalEmittedX = 0

        var recordedTotalScheduledY = 0
        var recordedTotalScheduledX = 0
        var recordedTotalEmittedY = 0
        var recordedTotalEmittedX = 0
        var recordedTotalDroppedY = 0
        var recordedTotalDroppedX = 0

        for entry in recording.entries {
            if let d = entry.display, !d.isValidBounds {
                violations.append(.invalidFormatOrBounds(detail: "invalid entry display bounds at \(entry.index)"))
            }

            // 1) 无条件校验录制条目自身的单包相位互斥、包形状与相位紧邻后继（无论 startedFromIdleState 真假！）
            let recBatchViolations = recordedChecker.validateBatch(entry.submittedFrames, entryIndex: entry.index)
            for v in recBatchViolations where !violations.contains(v) {
                violations.append(v)
            }

            recordedTotalScheduledY += Int(entry.scheduledPixelsY)
            recordedTotalScheduledX += Int(entry.scheduledPixelsX)
            recordedTotalDroppedY += Int(entry.droppedPixelsY)
            recordedTotalDroppedX += Int(entry.droppedPixelsX)
            for rf in entry.submittedFrames where rf.kind == .pixel || rf.kind == .line {
                recordedTotalEmittedY += Int(rf.pixelY)
                recordedTotalEmittedX += Int(rf.pixelX)
            }

            let timestampSec = Double(recording.epochOffsetNs &+ entry.elapsedNs) * 1e-9
            let frontBundle = entry.isExcludedApp
                ? syntheticExcludedBundlePlaceholder
                : syntheticNormalBundlePlaceholder

            let droppedBeforeY = stateMachine.totalDroppedSignedPixelsY
            let droppedBeforeX = stateMachine.totalDroppedSignedPixelsX
            var producedOutputs: [SyntheticEventOutput] = []
            var actualScheduledY: Int32 = 0
            var actualScheduledX: Int32 = 0
            var actualSwallowed: Bool = false

            switch entry.kind {
            case .configChanged:
                if let newSanitized = entry.updatedConfig {
                    let shouldSeal = TraceSanitizedConfig.shouldSealActiveMotion(
                        previous: currentSanitizedCfg,
                        updated: newSanitized,
                        deviceKeyChanged: entry.deviceKeyChanged ?? false,
                        isExcludedFrontmostApp: entry.isExcludedApp
                    )
                    currentSanitizedCfg = newSanitized
                    currentConfig = newSanitized.toEngineConfig()
                    if shouldSeal {
                        producedOutputs = stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: true)
                    }
                }

            case .sealControl:
                producedOutputs = stateMachine.cancelAndSealActiveAnimation(emitTwoFingerTap: true)

            case .timerFrame:
                if let overrideDisp = entry.display, overrideDisp.isValidBounds {
                    currentDisplay = overrideDisp
                }
                producedOutputs = stateMachine.stepFrame(
                    at: timestampSec,
                    frameRateHz: currentDisplay.refreshRateHz
                )

            case .scrollInput, .continuousBypass:
                // 修复跨屏 A -> B -> A 还原：未携带 display 覆盖的输入条目精确回落至 initialDisplay（屏幕 A）！
                let effectiveDisplay = (entry.display?.isValidBounds == true) ? entry.display! : recording.initialDisplay
                currentDisplay = effectiveDisplay

                if let rawPayload = entry.input {
                    let hwSec: Double?
                    if let hwRel = rawPayload.hardwareRelativeNs {
                        hwSec = Double(hwRel) * 1e-9
                    } else {
                        hwSec = nil
                    }
                    let rawInput = RawScrollEventInput(
                        isContinuous: rawPayload.isContinuous ? 1 : 0,
                        scrollPhase: rawPayload.scrollPhaseRaw,
                        momentumPhase: rawPayload.momentumPhaseRaw,
                        tabletDeviceID: rawPayload.isTablet ? 1 : 0,
                        pointDeltaAxis1: rawPayload.vertical.point,
                        pointDeltaAxis2: rawPayload.horizontal.point,
                        lineDeltaAxis1: rawPayload.vertical.line,
                        lineDeltaAxis2: rawPayload.horizontal.line,
                        fixedPtDeltaAxis1: rawPayload.vertical.fixed,
                        fixedPtDeltaAxis2: rawPayload.horizontal.fixed,
                        flagsRawValue: TraceModifierBits.unpack(rawPayload.modifiersMask),
                        timestampSeconds: timestampSec,
                        hardwareTimestampSeconds: hwSec
                    )
                    let outcome = stateMachine.handleScrollEvent(
                        rawInput,
                        config: currentConfig,
                        frontmostBundleID: frontBundle,
                        frameRateHz: currentDisplay.refreshRateHz,
                        viewportHeight: currentDisplay.viewportHeight,
                        viewportWidth: currentDisplay.viewportWidth
                    )
                    producedOutputs = outcome.immediateOutputs
                    actualScheduledY = outcome.scheduledTargetPixelsY
                    actualScheduledX = outcome.scheduledTargetPixelsX
                    actualSwallowed = outcome.shouldSwallowOriginal
                    totalScheduledY += Int(outcome.scheduledTargetPixelsY)
                    totalScheduledX += Int(outcome.scheduledTargetPixelsX)
                }
            }

            let actualDroppedY = Int32(clamping: stateMachine.totalDroppedSignedPixelsY - droppedBeforeY)
            let actualDroppedX = Int32(clamping: stateMachine.totalDroppedSignedPixelsX - droppedBeforeX)

            let actualFrames = producedOutputs.map { RawTracePacketPOD.from($0).toSubmittedFrame() }
            for frame in actualFrames where frame.kind == .pixel || frame.kind == .line {
                totalEmittedY += Int(frame.pixelY)
                totalEmittedX += Int(frame.pixelX)
            }

            if recording.startedFromIdleState {
                if actualFrames != entry.submittedFrames {
                    mismatches.append(ScrollTraceFrameMismatch(
                        entryIndex: entry.index,
                        expected: entry.submittedFrames,
                        actual: actualFrames
                    ))
                }
                if actualScheduledY != entry.scheduledPixelsY || actualScheduledX != entry.scheduledPixelsX {
                    violations.append(.entryAccountingMismatch(
                        entryIndex: entry.index,
                        detail: "scheduled mismatch expected=(\(entry.scheduledPixelsY),\(entry.scheduledPixelsX)) actual=(\(actualScheduledY),\(actualScheduledX))"
                    ))
                }
                if actualDroppedY != entry.droppedPixelsY || actualDroppedX != entry.droppedPixelsX {
                    violations.append(.entryAccountingMismatch(
                        entryIndex: entry.index,
                        detail: "dropped mismatch expected=(\(entry.droppedPixelsY),\(entry.droppedPixelsX)) actual=(\(actualDroppedY),\(actualDroppedX))"
                    ))
                }
                if (entry.kind == .scrollInput || entry.kind == .continuousBypass) && actualSwallowed != entry.swallowedOriginal {
                    violations.append(.entryAccountingMismatch(
                        entryIndex: entry.index,
                        detail: "swallowedOriginal mismatch expected=\(entry.swallowedOriginal) actual=\(actualSwallowed)"
                    ))
                }

                let batchViolations = checkerState.validateBatch(actualFrames, entryIndex: entry.index)
                for v in batchViolations where !violations.contains(v) {
                    violations.append(v)
                }
            }
        }

        // 若录制在 3 秒或 512 槽上限截断时尚有尾流未发完，继续推进虚拟时钟排空尾流验证最终闭合与守恒
        var drainedBatches = 0
        if drainRemainingFrames && stateMachine.isAnimating {
            let lastEntryNs = recording.entries.last?.elapsedNs ?? recording.stoppedAtNs
            var virtualTime = Double(recording.epochOffsetNs &+ max(recording.stoppedAtNs, lastEntryNs)) * 1e-9
            let dt = 1.0 / ScrollEngineStateMachine.clampRefreshRate(currentDisplay.refreshRateHz)

            while stateMachine.isAnimating && drainedBatches < 1024 {
                virtualTime += dt
                drainedBatches += 1
                let drainOutputs = stateMachine.stepFrame(
                    at: virtualTime,
                    frameRateHz: currentDisplay.refreshRateHz
                )
                let drainFrames = drainOutputs.map { RawTracePacketPOD.from($0).toSubmittedFrame() }
                for frame in drainFrames where frame.kind == .pixel || frame.kind == .line {
                    totalEmittedY += Int(frame.pixelY)
                    totalEmittedX += Int(frame.pixelX)
                }
                if recording.startedFromIdleState && !drainFrames.isEmpty {
                    let batchViolations = checkerState.validateBatch(
                        drainFrames,
                        entryIndex: recording.entries.count + drainedBatches
                    )
                    for v in batchViolations where !violations.contains(v) {
                        violations.append(v)
                    }
                }
            }
        }

        let finalWire = recording.startedFromIdleState ? checkerState.wirePhase : stateMachine.wirePhase
        if drainRemainingFrames && (finalWire != .idle || stateMachine.wirePhase != .idle || stateMachine.isAnimating) {
            violations.append(.unclosedTerminalWirePhase(finalWire != .idle ? finalWire : stateMachine.wirePhase))
        }

        let totalDroppedY = stateMachine.totalDroppedSignedPixelsY
        let totalDroppedX = stateMachine.totalDroppedSignedPixelsX

        if recording.startedFromIdleState && drainRemainingFrames && !stateMachine.isAnimating {
            if totalScheduledY != (totalEmittedY + totalDroppedY) {
                violations.append(.pixelConservationMismatch(
                    axis: .vertical,
                    scheduled: totalScheduledY,
                    emitted: totalEmittedY,
                    dropped: totalDroppedY
                ))
            }
            if totalScheduledX != (totalEmittedX + totalDroppedX) {
                violations.append(.pixelConservationMismatch(
                    axis: .horizontal,
                    scheduled: totalScheduledX,
                    emitted: totalEmittedX,
                    dropped: totalDroppedX
                ))
            }
            // 若录制阶段本身已经自然排空结束（drainedBatches == 0），录制条目自身的账本也必须精确自洽
            if drainedBatches == 0 && recordedChecker.wirePhase == .idle {
                if recordedTotalScheduledY != (recordedTotalEmittedY + recordedTotalDroppedY) {
                    violations.append(.pixelConservationMismatch(
                        axis: .vertical,
                        scheduled: recordedTotalScheduledY,
                        emitted: recordedTotalEmittedY,
                        dropped: recordedTotalDroppedY
                    ))
                }
                if recordedTotalScheduledX != (recordedTotalEmittedX + recordedTotalDroppedX) {
                    violations.append(.pixelConservationMismatch(
                        axis: .horizontal,
                        scheduled: recordedTotalScheduledX,
                        emitted: recordedTotalEmittedX,
                        dropped: recordedTotalDroppedX
                    ))
                }
            }
        }

        return ScrollTraceReplayReport(
            replayedEntryCount: recording.entries.count,
            drainedExtraFramesCount: drainedBatches,
            finalWirePhase: stateMachine.wirePhase,
            finalIsAnimating: stateMachine.isAnimating,
            scheduledPixelsY: totalScheduledY,
            emittedPixelsY: totalEmittedY,
            droppedPixelsY: totalDroppedY,
            scheduledPixelsX: totalScheduledX,
            emittedPixelsX: totalEmittedX,
            droppedPixelsX: totalDroppedX,
            violations: violations,
            frameMismatches: mismatches,
            privacyViolations: additionalPrivacyViolations
        )
    }

    /// 独立校验录制文件中已记录的 `submittedFrames` 相位互斥、紧邻后继义务与终态 `.idle` 闭合
    public static func validateRecordedFrames(
        _ recording: ScrollTraceRecording,
        requireTerminalIdle: Bool = true
    ) -> [ScrollTraceInvariantViolation] {
        let initialWire = recording.startedFromIdleState ? .idle : (recording.initialWirePhase ?? .idle)
        var validator = WirePhaseSequenceValidator(initialWirePhase: initialWire)
        var violations: [ScrollTraceInvariantViolation] = []
        for entry in recording.entries {
            violations.append(contentsOf: validator.validateBatch(entry.submittedFrames, entryIndex: entry.index))
        }
        if requireTerminalIdle && validator.wirePhase != .idle {
            violations.append(.unclosedTerminalWirePhase(validator.wirePhase))
        }
        return violations
    }

    /// 扫描导出的轨迹 JSON，确认零路径、零用户名、零 Bundle ID、零序列号、零绝对坐标泄漏
    /// （注：按斜杠切分段核查，严防 x86_64 Release 下 LLVM 将拼接字符串折叠为 64 位小字符串立即数）
    public static func scanPrivacyViolations(inJSON json: String) -> [String] {
        var issues: [String] = []
        let slashSegments = json.split(separator: "/", omittingEmptySubsequences: false)
        var hasUserHomeSegment = false
        if slashSegments.count >= 3 {
            for idx in 1..<(slashSegments.count - 1) {
                let seg = slashSegments[idx]
                if seg == "Users" || seg == "home" {
                    hasUserHomeSegment = true
                    break
                }
            }
        }

        if hasUserHomeSegment || json.contains("~/") {
            issues.append("leaked_filesystem_path")
        }
        for forbiddenKey in [
            "frontmostBundleID",
            "excludedBundleIDs",
            "productName",
            "manufacturer",
            "serialNumber",
            "locationID",
            "cursorLocation",
            "executablePath",
            "bundlePath"
        ] where json.contains("\"\(forbiddenKey)\"") {
            issues.append("forbidden_key:\(forbiddenKey)")
        }
        let sanitizedForBundleCheck = json.replacingOccurrences(of: ScrollTraceRecording.formatIdentifier, with: "")
        for domainPrefix in ["\"com.apple.", "\"com.google.", "\"com.microsoft.", "\"io.github."] {
            if sanitizedForBundleCheck.contains(domainPrefix) {
                issues.append("leaked_bundle_identifier:\(domainPrefix)")
            }
        }
        return issues
    }
}

/// 逐批次线上相位协议状态验证机（含严格的紧邻后继义务校验）
private struct WirePhaseSequenceValidator {
    private(set) var wirePhase: WirePhaseState
    private var expectingCancelledAfterMayBegin: Bool = false

    init(initialWirePhase: WirePhaseState = .idle) {
        self.wirePhase = initialWirePhase
    }

    mutating func validateBatch(
        _ frames: [TraceSubmittedFrame],
        entryIndex: Int
    ) -> [ScrollTraceInvariantViolation] {
        var violations: [ScrollTraceInvariantViolation] = []
        var gestureJustEndedNeedsFollowup = false

        for (fIdx, frame) in frames.enumerated() {
            // 1) 若前一个包刚刚发出了 GesturePhase.ended，紧邻的下一个包只能是 MomentumPhase.begin 或 GesturePhase.mayBegin！
            if gestureJustEndedNeedsFollowup {
                let isValidMomentumFollowup = (frame.kind == .pixel
                    && frame.scrollPhaseRaw == 0
                    && frame.momentumPhaseRaw == MomentumPhase.begin.rawValue)
                let isValidTapFollowup = (frame.kind == .pixel
                    && frame.scrollPhaseRaw == GesturePhase.mayBegin.rawValue
                    && frame.momentumPhaseRaw == 0)
                if !isValidMomentumFollowup && !isValidTapFollowup {
                    violations.append(.gestureEndedWithoutFollowupInBatch(entryIndex: entryIndex))
                    gestureJustEndedNeedsFollowup = false
                }
            }

            if expectingCancelledAfterMayBegin {
                let isValidCancelled = (frame.kind == .pixel
                    && frame.scrollPhaseRaw == GesturePhase.cancelled.rawValue
                    && frame.momentumPhaseRaw == 0)
                if !isValidCancelled {
                    violations.append(.invalidPhaseTransition(
                        entryIndex: entryIndex,
                        frameIndex: fIdx,
                        detail: "mayBegin must be immediately followed by cancelled"
                    ))
                }
                expectingCancelledAfterMayBegin = false
            }

            switch frame.kind {
            case .zoomIn, .zoomOut, .shortcut:
                continue

            case .line:
                if frame.scrollPhaseRaw != 0 || frame.momentumPhaseRaw != 0 {
                    violations.append(.lineScrollCarriesPhase(entryIndex: entryIndex, frameIndex: fIdx))
                }

            case .pixel:
                let sp = frame.scrollPhaseRaw
                let mp = frame.momentumPhaseRaw

                // 强不变量：scrollPhase 与 momentumPhase 严禁同时非零
                if sp != 0 && mp != 0 {
                    violations.append(.phaseMutualExclusion(entryIndex: entryIndex, frameIndex: fIdx))
                    continue
                }

                if sp == 0 && mp == 0 {
                    if wirePhase != .idle {
                        violations.append(.invalidPhaseTransition(
                            entryIndex: entryIndex,
                            frameIndex: fIdx,
                            detail: "unphased packet emitted while wirePhase=\(wirePhase.rawValue)"
                        ))
                    }
                    continue
                }

                if sp != 0 {
                    switch sp {
                    case GesturePhase.began.rawValue:
                        if wirePhase != .idle {
                            violations.append(.invalidPhaseTransition(
                                entryIndex: entryIndex,
                                frameIndex: fIdx,
                                detail: "began emitted while wirePhase=\(wirePhase.rawValue)"
                            ))
                        }
                        if frame.pixelY == 0 && frame.pixelX == 0 {
                            violations.append(.zeroDeltaInActiveMotionPhase(entryIndex: entryIndex, frameIndex: fIdx))
                        }
                        wirePhase = .gesture

                    case GesturePhase.changed.rawValue:
                        if wirePhase != .gesture {
                            violations.append(.invalidPhaseTransition(
                                entryIndex: entryIndex,
                                frameIndex: fIdx,
                                detail: "changed emitted while wirePhase=\(wirePhase.rawValue)"
                            ))
                        }
                        if frame.pixelY == 0 && frame.pixelX == 0 {
                            violations.append(.zeroDeltaInActiveMotionPhase(entryIndex: entryIndex, frameIndex: fIdx))
                        }

                    case GesturePhase.ended.rawValue:
                        if wirePhase != .gesture {
                            violations.append(.invalidPhaseTransition(
                                entryIndex: entryIndex,
                                frameIndex: fIdx,
                                detail: "ended emitted while wirePhase=\(wirePhase.rawValue)"
                            ))
                        }
                        if frame.pixelY != 0 || frame.pixelX != 0 {
                            violations.append(.nonZeroDeltaInTerminalMarker(entryIndex: entryIndex, frameIndex: fIdx))
                        }
                        wirePhase = .idle
                        gestureJustEndedNeedsFollowup = true

                    case GesturePhase.mayBegin.rawValue:
                        if wirePhase != .idle {
                            violations.append(.invalidPhaseTransition(
                                entryIndex: entryIndex,
                                frameIndex: fIdx,
                                detail: "mayBegin emitted while wirePhase=\(wirePhase.rawValue)"
                            ))
                        }
                        if frame.pixelY != 0 || frame.pixelX != 0 {
                            violations.append(.nonZeroDeltaInTerminalMarker(entryIndex: entryIndex, frameIndex: fIdx))
                        }
                        gestureJustEndedNeedsFollowup = false
                        expectingCancelledAfterMayBegin = true

                    case GesturePhase.cancelled.rawValue:
                        if wirePhase != .idle {
                            violations.append(.invalidPhaseTransition(
                                entryIndex: entryIndex,
                                frameIndex: fIdx,
                                detail: "cancelled emitted while wirePhase=\(wirePhase.rawValue)"
                            ))
                        }
                        if frame.pixelY != 0 || frame.pixelX != 0 {
                            violations.append(.nonZeroDeltaInTerminalMarker(entryIndex: entryIndex, frameIndex: fIdx))
                        }

                    default:
                        violations.append(.invalidPhaseTransition(
                            entryIndex: entryIndex,
                            frameIndex: fIdx,
                            detail: "unknown scrollPhase \(sp)"
                        ))
                    }
                } else {
                    switch mp {
                    case MomentumPhase.begin.rawValue:
                        if wirePhase != .idle || !gestureJustEndedNeedsFollowup {
                            violations.append(.invalidPhaseTransition(
                                entryIndex: entryIndex,
                                frameIndex: fIdx,
                                detail: "momentum.begin must immediately follow gesture.ended"
                            ))
                        }
                        if frame.pixelY == 0 && frame.pixelX == 0 {
                            violations.append(.zeroDeltaInActiveMotionPhase(entryIndex: entryIndex, frameIndex: fIdx))
                        }
                        wirePhase = .momentum
                        gestureJustEndedNeedsFollowup = false

                    case MomentumPhase.continuing.rawValue:
                        if wirePhase != .momentum {
                            violations.append(.invalidPhaseTransition(
                                entryIndex: entryIndex,
                                frameIndex: fIdx,
                                detail: "momentum.continuing emitted while wirePhase=\(wirePhase.rawValue)"
                            ))
                        }
                        if frame.pixelY == 0 && frame.pixelX == 0 {
                            violations.append(.zeroDeltaInActiveMotionPhase(entryIndex: entryIndex, frameIndex: fIdx))
                        }

                    case MomentumPhase.end.rawValue:
                        if wirePhase != .momentum {
                            violations.append(.invalidPhaseTransition(
                                entryIndex: entryIndex,
                                frameIndex: fIdx,
                                detail: "momentum.end emitted while wirePhase=\(wirePhase.rawValue)"
                            ))
                        }
                        if frame.pixelY != 0 || frame.pixelX != 0 {
                            violations.append(.nonZeroDeltaInTerminalMarker(entryIndex: entryIndex, frameIndex: fIdx))
                        }
                        wirePhase = .idle

                    default:
                        violations.append(.invalidPhaseTransition(
                            entryIndex: entryIndex,
                            frameIndex: fIdx,
                            detail: "unknown momentumPhase \(mp)"
                        ))
                    }
                }
            }
        }

        if gestureJustEndedNeedsFollowup || expectingCancelledAfterMayBegin {
            violations.append(.gestureEndedWithoutFollowupInBatch(entryIndex: entryIndex))
            expectingCancelledAfterMayBegin = false
        }

        return violations
    }
}
