import Foundation
import IOKit
import IOKit.hid

/// 外接鼠标 HID 设备枚举与过滤器（100% 隔离内置触控板与 Apple 多点触控设备）
public enum HIDDeviceDetector {
    public static let appleUSBVendorID: Int = 0x05AC       // 1452
    public static let appleBluetoothVendorID: Int = 0x004C // 76

    private static let allowedExternalTransports: Set<String> = [
        "usb",
        "bluetooth",
        "bluetooth low energy",
        "bluetoothlowenergy",
        "2.4ghz"
    ]

    /// 纯函数过滤规则（亦可供单元测试直接校验设备筛选逻辑）
    public static func shouldIncludeDevice(
        productName: String,
        transport: String,
        vendorID: Int,
        productID: Int,
        isBuiltIn: Bool,
        supportsGestureScrolling: Bool,
        hasScrollWheelCapability: Bool = true
    ) -> Bool {
        if isBuiltIn || supportsGestureScrolling || !hasScrollWheelCapability {
            return false
        }
        if vendorID == appleUSBVendorID || vendorID == appleBluetoothVendorID {
            return false
        }
        if vendorID == 0 && productID == 0 {
            return false
        }
        let lowerTransport = transport.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard allowedExternalTransports.contains(lowerTransport) else {
            return false
        }
        let lowerName = productName.lowercased()
        if lowerName.contains("trackpad")
            || lowerName.contains("magic mouse")
            || lowerName.contains("internal keyboard")
        {
            return false
        }
        // 滤除 QMK / VIA / 机械键盘暴露的纯键盘复合 GD/Mouse 空壳，避免误算为第 2 只外接鼠标
        if lowerName.contains("keyboard")
            && !lowerName.contains("mouse")
            && !lowerName.contains("trackball")
            && !lowerName.contains("receiver")
            && !lowerName.contains("combo")
        {
            return false
        }
        return true
    }

    /// 构造统一的 HID 匹配条件：覆盖主用途为 Mouse 及复合设备子用法包含 Mouse 的外接硬件（零 IOHIDDeviceOpen）
    public static var mouseDeviceMatchingDictionary: [String: Any] {
        [
            kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Mouse
        ]
    }

    /// 只读枚举当前已连接的所有外接滚轮鼠标（无需打开独占 HID 句柄、零 TCC 输入监控弹窗）
    public static func connectedExternalMice() -> [ConnectedMouseInfo] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, mouseDeviceMatchingDictionary as CFDictionary)

        guard let deviceSet = IOHIDManagerCopyDevices(manager) else {
            return []
        }
        let count = CFSetGetCount(deviceSet)
        guard count > 0 else {
            return []
        }

        var rawPointers = [UnsafeRawPointer?](repeating: nil, count: count)
        CFSetGetValues(deviceSet, &rawPointers)

        var mergedByHardwareKey: [String: ConnectedMouseInfo] = [:]

        for ptr in rawPointers {
            guard let ptr else { continue }
            let device = Unmanaged<IOHIDDevice>.fromOpaque(ptr).takeUnretainedValue()

            let productName = stringProperty(device, key: kIOHIDProductKey) ?? "External Mouse"
            let manufacturer = stringProperty(device, key: kIOHIDManufacturerKey) ?? "Unknown"
            let transport = stringProperty(device, key: kIOHIDTransportKey) ?? ""
            let vendorID = intProperty(device, key: kIOHIDVendorIDKey) ?? 0
            let productID = intProperty(device, key: kIOHIDProductIDKey) ?? 0
            let locationID = intProperty(device, key: kIOHIDLocationIDKey) ?? 0
            let builtIn = (intProperty(device, key: kIOHIDBuiltInKey) ?? 0) != 0

            let service = IOHIDDeviceGetService(device)
            let gestureScrolling = boolRegistryProperty(service: service, key: "SupportsGestureScrolling")
                || boolRegistryProperty(service: service, key: "MT Built-In")
            let hasScrollWheel = resolveHasScrollWheelCapability(
                device: device,
                service: service,
                vendorID: vendorID,
                productID: productID
            )

            guard shouldIncludeDevice(
                productName: productName,
                transport: transport,
                vendorID: vendorID,
                productID: productID,
                isBuiltIn: builtIn,
                supportsGestureScrolling: gestureScrolling,
                hasScrollWheelCapability: hasScrollWheel
            ) else {
                continue
            }

            let reportInterval = intProperty(device, key: kIOHIDReportIntervalKey)
                ?? intRegistryProperty(service: service, key: "ReportInterval")
            let validInterval = (reportInterval != nil && reportInterval! > 0) ? reportInterval : nil

            let buttonCount = resolveButtonCount(device: device, service: service)

            let dedupKey: String
            if locationID != 0 {
                dedupKey = String(format: "%04x:%04x:%08x", vendorID, productID, locationID)
            } else {
                dedupKey = String(format: "%04x:%04x:%@", vendorID, productID, productName)
            }

            let candidate = ConnectedMouseInfo(
                id: dedupKey,
                productName: productName,
                manufacturer: manufacturer,
                transport: transport,
                vendorID: vendorID,
                productID: productID,
                buttonCount: buttonCount,
                reportIntervalMicroseconds: validInterval
            )

            if let existing = mergedByHardwareKey[dedupKey] {
                let mergedButtons = max(existing.buttonCount, candidate.buttonCount)
                let mergedInterval: Int?
                if let a = existing.reportIntervalMicroseconds, let b = candidate.reportIntervalMicroseconds {
                    mergedInterval = min(a, b)
                } else {
                    mergedInterval = existing.reportIntervalMicroseconds ?? candidate.reportIntervalMicroseconds
                }
                mergedByHardwareKey[dedupKey] = ConnectedMouseInfo(
                    id: dedupKey,
                    productName: existing.productName,
                    manufacturer: existing.manufacturer,
                    transport: existing.transport,
                    vendorID: existing.vendorID,
                    productID: existing.productID,
                    buttonCount: mergedButtons,
                    reportIntervalMicroseconds: mergedInterval
                )
            } else {
                mergedByHardwareKey[dedupKey] = candidate
            }
        }

        return mergedByHardwareKey.values.sorted { lhs, rhs in
            if lhs.productName != rhs.productName {
                return lhs.productName < rhs.productName
            }
            return lhs.id < rhs.id
        }
    }

    // MARK: - IOHID / IORegistry 属性辅助读取

    private static func stringProperty(_ device: IOHIDDevice, key: String) -> String? {
        guard let val = IOHIDDeviceGetProperty(device, key as CFString) as? String else {
            return nil
        }
        let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func intProperty(_ device: IOHIDDevice, key: String) -> Int? {
        guard let val = IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber else {
            return nil
        }
        return val.intValue
    }

    private static func intRegistryProperty(service: io_service_t, key: String) -> Int? {
        guard service != MACH_PORT_NULL else { return nil }
        guard let prop = IORegistryEntrySearchCFProperty(
            service,
            kIOServicePlane,
            key as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively)
        ) else {
            return nil
        }
        return (prop as? NSNumber)?.intValue
    }

    private static func boolRegistryProperty(service: io_service_t, key: String) -> Bool {
        guard let intVal = intRegistryProperty(service: service, key: key) else {
            return false
        }
        return intVal != 0
    }

    private static func resolveButtonCount(device: IOHIDDevice, service: io_service_t) -> Int {
        let pointerButtonKey = kIOHIDPointerButtonCountKey as String
        if let driverCount = intProperty(device, key: pointerButtonKey), driverCount > 0 {
            return driverCount
        }
        if let regCount = intRegistryProperty(service: service, key: pointerButtonKey), regCount > 0 {
            return regCount
        }

        let buttonCriteria: [String: Any] = [
            kIOHIDElementUsagePageKey as String: kHIDPage_Button
        ]
        if let elements = IOHIDDeviceCopyMatchingElements(
            device,
            buttonCriteria as CFDictionary,
            IOOptionBits(kIOHIDOptionsTypeNone)
        ) {
            let elementCount = CFArrayGetCount(elements)
            var usages = Set<UInt32>()
            for idx in 0..<elementCount {
                guard let rawElem = CFArrayGetValueAtIndex(elements, idx) else { continue }
                let element = Unmanaged<IOHIDElement>.fromOpaque(rawElem).takeUnretainedValue()
                let usage = IOHIDElementGetUsage(element)
                if usage > 0 && usage <= 32 {
                    usages.insert(usage)
                }
            }
            if !usages.isEmpty {
                return usages.count
            }
        }
        return 3
    }

    /// 零 `IOHIDDeviceOpen` 只读核验 HID 设备是否具备垂直/水平滚轮能力（排除 QMK MacroPad 等仅带指针/鼠标键的无滚轮空壳）
    private static func resolveHasScrollWheelCapability(
        device: IOHIDDevice,
        service: io_service_t,
        vendorID: Int,
        productID: Int
    ) -> Bool {
        if let knownPids = MousePresetCatalog.knownWirelessReceiverPIDsByVendor[vendorID],
           knownPids.contains(productID)
        {
            return true
        }
        if intRegistryProperty(service: service, key: "HIDScrollResolutionY") != nil
            || intRegistryProperty(service: service, key: "HIDScrollResolutionX") != nil
            || intRegistryProperty(service: service, key: "ScrollResolution") != nil
        {
            return true
        }

        guard let allElements = IOHIDDeviceCopyMatchingElements(
            device,
            nil,
            IOOptionBits(kIOHIDOptionsTypeNone)
        ) else {
            return true
        }
        let count = CFArrayGetCount(allElements)
        guard count > 0 else {
            return true
        }

        for idx in 0..<count {
            guard let rawElem = CFArrayGetValueAtIndex(allElements, idx) else { continue }
            let element = Unmanaged<IOHIDElement>.fromOpaque(rawElem).takeUnretainedValue()
            let page = Int(IOHIDElementGetUsagePage(element))
            let usage = Int(IOHIDElementGetUsage(element))
            if page == kHIDPage_GenericDesktop && (usage == kHIDUsage_GD_Wheel || usage == kHIDUsage_GD_Z) {
                return true
            }
            if page == kHIDPage_Consumer && usage == kHIDUsage_Csmr_ACPan {
                return true
            }
        }
        return false
    }
}

// MARK: - HID 外接鼠标热插拔监听器（主线程隔离 + 多接口插拔合并防抖）

@MainActor
public final class HIDHotplugMonitor {
    private var manager: IOHIDManager?
    private var debounceWorkItem: DispatchWorkItem?
    private let onDevicesChanged: @MainActor () -> Void

    public init(onDevicesChanged: @escaping @MainActor () -> Void) {
        self.onDevicesChanged = onDevicesChanged
    }

    public func startOnMainRunLoop() {
        guard manager == nil else { return }
        let hidManager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(hidManager, HIDDeviceDetector.mouseDeviceMatchingDictionary as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOHIDDeviceCallback = { contextPtr, _, _, _ in
            guard let contextPtr else { return }
            MainActor.assumeIsolated {
                let monitor = Unmanaged<HIDHotplugMonitor>.fromOpaque(contextPtr).takeUnretainedValue()
                monitor.scheduleCoalescedRefresh()
            }
        }

        IOHIDManagerRegisterDeviceMatchingCallback(hidManager, callback, context)
        IOHIDManagerRegisterDeviceRemovalCallback(hidManager, callback, context)
        IOHIDManagerScheduleWithRunLoop(hidManager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        self.manager = hidManager
    }

    public func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        guard let hidManager = manager else { return }
        IOHIDManagerRegisterDeviceMatchingCallback(hidManager, nil, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(hidManager, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(hidManager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        self.manager = nil
    }

    private func scheduleCoalescedRefresh() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.onDevicesChanged()
            }
        }
        debounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }
}
