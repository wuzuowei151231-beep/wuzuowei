import SwiftUI
import UIKit
import Combine

// MARK: - 实验功能（移植自 MiniWatts）
//
// 传感器读取层与功率/温度/适配器/充电预估的计算逻辑移植自开源项目
// MiniWatts（https://github.com/ResistanceTo/MiniWatts），Apache License 2.0。
// 私有 API（IOKit / IOHIDEventSystemClient）全部用 dlopen/dlsym 在运行时解析，
// 不链接私有框架；仅适合自签名侧载，无法通过 App Store 审核。
// 已知限制（MiniWatts 上游记录）：iPhone 18 Pro 系列（iPhone19,x）在高功率
// 有线充电时，输入/电池电流传感器可能只读到约一半，页面会给出提示；
// 读不到的数据一律显示“—”，不编造数值。

// MARK: - IOKit 电池/适配器读取（移植自 MiniWatts IOKitBattery）

nonisolated final class ExpIOKitBattery {
    private typealias ServiceMatchingFn =
        @convention(c) (UnsafePointer<CChar>) -> Unmanaged<CFDictionary>?
    private typealias GetMatchingServiceFn =
        @convention(c) (mach_port_t, CFDictionary?) -> UInt32
    private typealias CreatePropertiesFn =
        @convention(c) (UInt32, UnsafeMutablePointer<Unmanaged<CFDictionary>?>?, CFAllocator?, UInt32) -> kern_return_t
    private typealias ObjectReleaseFn = @convention(c) (UInt32) -> kern_return_t
    private typealias CopyPowerSourcesInfoFn = @convention(c) () -> Unmanaged<CFTypeRef>?
    private typealias CopyPowerSourcesListFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias GetPowerSourceDescriptionFn =
        @convention(c) (CFTypeRef, CFTypeRef) -> Unmanaged<CFDictionary>?
    private typealias CopyAdapterDetailsFn = @convention(c) () -> Unmanaged<CFDictionary>?

    private let serviceMatching: ServiceMatchingFn
    private let getMatchingService: GetMatchingServiceFn
    private let createProperties: CreatePropertiesFn
    private let objectRelease: ObjectReleaseFn
    private let copyPowerSourcesInfo: CopyPowerSourcesInfoFn?
    private let copyPowerSourcesList: CopyPowerSourcesListFn?
    private let powerSourceDescription: GetPowerSourceDescriptionFn?
    private let copyAdapterDetails: CopyAdapterDetailsFn?

    init?() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let matching = sym("IOServiceMatching", ServiceMatchingFn.self),
              let getService = sym("IOServiceGetMatchingService", GetMatchingServiceFn.self),
              let properties = sym("IORegistryEntryCreateCFProperties", CreatePropertiesFn.self),
              let release = sym("IOObjectRelease", ObjectReleaseFn.self)
        else { return nil }
        serviceMatching = matching
        getMatchingService = getService
        createProperties = properties
        objectRelease = release
        copyPowerSourcesInfo = sym("IOPSCopyPowerSourcesInfo", CopyPowerSourcesInfoFn.self)
        copyPowerSourcesList = sym("IOPSCopyPowerSourcesList", CopyPowerSourcesListFn.self)
        powerSourceDescription = sym("IOPSGetPowerSourceDescription", GetPowerSourceDescriptionFn.self)
        copyAdapterDetails = sym("IOPSCopyExternalPowerAdapterDetails", CopyAdapterDetailsFn.self)
    }

    /// IOPMPowerSource 注册表属性（iOS 沙盒下通常只剩 BatteryInstalled /
    /// ExternalConnected 两个键）。
    func readRegistryProperties() -> [String: Any]? {
        guard let matching = serviceMatching("IOPMPowerSource") else { return nil }
        let service = getMatchingService(0 /* kIOMainPortDefault */, matching.takeUnretainedValue())
        guard service != 0 else { return nil }
        defer { _ = objectRelease(service) }
        var properties: Unmanaged<CFDictionary>?
        guard createProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dictionary = properties?.takeRetainedValue() else { return nil }
        return dictionary as? [String: Any]
    }

    /// powerd 的电源描述（电量百分比、充电标志等）。
    func readPowerSources() -> [[String: Any]] {
        guard let copyPowerSourcesInfo, let copyPowerSourcesList, let powerSourceDescription,
              let blob = copyPowerSourcesInfo()?.takeRetainedValue(),
              let list = copyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return [] }
        return list.compactMap { powerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] }
    }

    /// 已连接适配器的描述，含 USB-PD 广播档位菜单。
    func readAdapterDetails() -> [String: Any]? {
        copyAdapterDetails?()?.takeRetainedValue() as? [String: Any]
    }
}

// MARK: - HID 功率/温度传感器（移植自 MiniWatts HIDSensors）
//
// 沙盒进程只能创建一个 IOHIDEventSystemClient，第二个起全部返回 NaN，
// 所以全 App 只建一个实例复用。
//   0xff08 AppleVendorPowerSensor：usage 2 = 电流(A)，3 = 电压(V)
//   0xff00 AppleVendor：usage 5 = 温度(°C)
// 关键传感器：Charger VQ0u/IQ0u = USB-C 输入电压/电流，VQ1u/IQ1u = 无线输入，
// IQ0B = 进电池电流，VQ0l / PMU VP0u = 电池侧电压，gas gauge battery = 电池温度，
// Charger TQ0j/TQ0d = 充电芯片温度，PMU tdie = SoC 温度。
// iOS 27 会把每个 SMC key 通过两个服务重复发布，合并在快照层做。

nonisolated final class ExpHIDSensors {
    enum Kind: Int, Sendable {
        case current = 2
        case voltage = 3
        case temperature = 5
        case other = 0
    }

    struct Reading: Identifiable, Hashable, Sendable {
        let name: String
        let kind: Kind
        let value: Double
        var key: String = ""
        let index: Int
        var id: String { "\(index)#\(name)" }

        var formatted: String {
            switch kind {
            case .current: return String(format: "%.3f A", value)
            case .voltage: return String(format: "%.3f V", value)
            case .temperature: return String(format: "%.1f °C", value)
            case .other: return String(format: "%.3f", value)
            }
        }
    }

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary?) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double

    private static let powerEventType: Int64 = 25       // kIOHIDEventTypePower
    private static let temperatureEventType: Int64 = 15 // kIOHIDEventTypeTemperature
    static let powerUsagePage = 0xff08
    static let vendorUsagePage = 0xff00

    private struct Service {
        let ref: CFTypeRef
        let name: String
        let key: String
        let usagePage: Int
        let usage: Int
        let eventType: Int64
    }

    private let client: CFTypeRef
    private let setMatching: SetMatchingFn
    private let copyServices: CopyServicesFn
    private let copyProperty: CopyPropertyFn
    private let copyEvent: CopyEventFn
    private let getFloat: GetFloatFn
    private var services: [Service] = []

    init?() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let create = sym("IOHIDEventSystemClientCreate", CreateFn.self),
              let setMatching = sym("IOHIDEventSystemClientSetMatching", SetMatchingFn.self),
              let copyServices = sym("IOHIDEventSystemClientCopyServices", CopyServicesFn.self),
              let copyProperty = sym("IOHIDServiceClientCopyProperty", CopyPropertyFn.self),
              let copyEvent = sym("IOHIDServiceClientCopyEvent", CopyEventFn.self),
              let getFloat = sym("IOHIDEventGetFloatValue", GetFloatFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue()
        else { return nil }
        self.client = client
        self.setMatching = setMatching
        self.copyServices = copyServices
        self.copyProperty = copyProperty
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        rescan()
    }

    var isEmpty: Bool { services.isEmpty }
    var serviceCount: Int { services.count }

    /// 重新枚举传感器服务。充电器相关传感器要插上电才出现，定期重扫。
    func rescan() {
        var found: [Service] = []
        found += discover(matching: ["PrimaryUsagePage": Self.powerUsagePage],
                          eventType: Self.powerEventType)
        found += discover(matching: ["PrimaryUsagePage": Self.vendorUsagePage, "PrimaryUsage": 5],
                          eventType: Self.temperatureEventType)
        services = found
    }

    /// 全部传感器当前值；返回 NaN 的（没插电/轨断电）跳过，不显示为 0。
    func read() -> [Reading] {
        services.enumerated().compactMap { index, service in
            guard let event = copyEvent(service.ref, service.eventType, 0, 0)?.takeRetainedValue() else { return nil }
            let value = getFloat(event, Int32(service.eventType << 16))
            guard value.isFinite else { return nil }
            return Reading(name: service.name,
                           kind: Kind(rawValue: service.usage) ?? .other,
                           value: value,
                           key: service.key,
                           index: index)
        }
    }

    /// 手机温度传感器物理上可能的范围；之外的（如 -9199 °C）是哨兵值，丢弃。
    static let plausibleCelsius = -40.0...150.0

    /// LocationID 里打包的四字符 SMC key，非可打印 ASCII 时返回空串。
    static func smcKey(_ location: UInt32) -> String {
        let bytes = withUnsafeBytes(of: location.bigEndian) { Array($0) }
        guard location != 0, bytes.allSatisfy({ (0x20...0x7e).contains($0) }) else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func discover(matching: [String: Any]?, eventType: Int64) -> [Service] {
        setMatching(client, matching as CFDictionary?)
        let refs = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] ?? []
        return refs.map { ref in
            func number(_ key: String) -> Int {
                (copyProperty(ref, key as CFString)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            }
            let name = copyProperty(ref, "Product" as CFString)?.takeRetainedValue() as? String ?? "?"
            let location = (copyProperty(ref, "LocationID" as CFString)?.takeRetainedValue() as? NSNumber)?.uint32Value ?? 0
            return Service(ref: ref,
                           name: name,
                           key: Self.smcKey(location),
                           usagePage: number("PrimaryUsagePage"),
                           usage: number("PrimaryUsage"),
                           eventType: eventType)
        }
    }
}

// MARK: - 温度分区（移植自 MiniWatts SensorCatalog，按关键词归类）

nonisolated enum ExpThermalZone: String, CaseIterable, Identifiable {
    case battery, charger, wirelessCoil, soc, storage, radio, display, camera, surface, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .battery: return "电池"
        case .charger: return "充电芯片"
        case .wirelessCoil: return "无线线圈"
        case .soc: return "芯片"
        case .storage: return "存储"
        case .radio: return "射频"
        case .display: return "屏幕"
        case .camera: return "相机"
        case .surface: return "机身"
        case .other: return "其他传感器"
        }
    }
    var symbol: String {
        switch self {
        case .battery: return "battery.100"
        case .charger: return "bolt.square"
        case .wirelessCoil: return "wave.3.right.circle"
        case .soc: return "cpu"
        case .storage: return "internaldrive"
        case .radio: return "antenna.radiowaves.left.and.right"
        case .display: return "square.on.square"
        case .camera: return "camera"
        case .surface: return "iphone"
        case .other: return "sensor"
        }
    }
    var order: Int { ExpThermalZone.allCases.firstIndex(of: self) ?? 99 }
}

nonisolated enum ExpSensorCatalog {
    /// 按整词前缀归类（子串匹配会误判，如 surface 含 rf、cellular 含 cell）。
    static func zone(for name: String) -> ExpThermalZone {
        let words = Self.words(in: name)
        func has(_ keywords: String...) -> Bool {
            keywords.contains { keyword in words.contains { $0.hasPrefix(keyword) } }
        }
        if has("modem", "baseband", "wifi", "antenna", "cellular", "nfc", "uwb", "bt", "radio") { return .radio }
        if has("cam") { return .camera }
        if has("wlc", "coil", "magsafe", "wireless", "qi") { return .wirelessCoil }
        if has("charger", "chg", "tcpm", "usb", "vbus") { return .charger }
        if has("battery", "batt", "gauge", "gas", "cell", "pack") { return .battery }
        if has("nand", "ssd", "flash", "nvme") { return .storage }
        if has("display", "lcd", "oled", "backlight") { return .display }
        if has("tdie", "tcal", "soc", "cpu", "gpu", "ane", "pmu", "die",
               "pacc", "eacc", "isp", "mtr", "pmgr", "amc", "odts") { return .soc }
        if has("skin", "chassis", "enclosure", "front", "back", "rear", "case") { return .surface }
        return .other
    }

    static func words(in name: String) -> [String] {
        var words: [String] = []
        for token in name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let characters = Array(token)
            var parts: [String] = []
            var current = ""
            for (index, character) in characters.enumerated() {
                if character.isUppercase, !current.isEmpty, index > 0 {
                    let previous = characters[index - 1]
                    let next = index + 1 < characters.count ? characters[index + 1] : nil
                    if previous.isLowercase || (previous.isUppercase && next?.isLowercase == true) {
                        parts.append(current)
                        current = ""
                    }
                }
                current.append(character)
            }
            if !current.isEmpty { parts.append(current) }
            words.append(token.lowercased())
            if parts.count > 1 { words.append(contentsOf: parts.map { $0.lowercased() }) }
        }
        return words
    }
}

// MARK: - PD 档位 / 协商合同（移植自 MiniWatts PowerSnapshot）

nonisolated struct ExpPDProfile: Identifiable, Hashable {
    enum Kind: Hashable { case fixed, sprAVS, eprAVS }
    let index: Int
    let voltageMillivolts: Int
    let currentMilliamps: Int
    var kind: Kind = .fixed
    var id: Int { index }
    var isAdjustable: Bool { kind != .fixed }
    var volts: Double { Double(voltageMillivolts) / 1000 }
    var amps: Double { Double(currentMilliamps) / 1000 }
    var watts: Double { volts * amps }
    var label: String {
        switch kind {
        case .fixed: return String(format: "%.1f V × %.2f A", volts, amps)
        case .sprAVS: return String(format: "9–%.0f V × %.2f A", volts, amps)
        case .eprAVS: return String(format: "15–%.0f V × %.2f A", volts, amps)
        }
    }
    var kindText: String {
        switch kind {
        case .fixed: return "固定"
        case .sprAVS: return "SPR AVS 可调"
        case .eprAVS: return "EPR AVS 可调"
        }
    }
}

nonisolated struct ExpPDContract: Hashable {
    let voltageMillivolts: Int
    let currentMilliamps: Int
    var volts: Double { Double(voltageMillivolts) / 1000 }
    var amps: Double { Double(currentMilliamps) / 1000 }
    var watts: Double { volts * amps }
    var label: String { String(format: "%.1f V × %.2f A", volts, amps) }
}

nonisolated struct ExpZoneTemperatures: Identifiable, Hashable {
    let zone: ExpThermalZone
    let readings: [ExpHIDSensors.Reading]
    let representative: Double?
    var id: ExpThermalZone { zone }
}

// MARK: - 功率快照（移植自 MiniWatts PowerSnapshot，删远程配对/遥测分支）

nonisolated struct ExpPowerSnapshot {
    let date: Date
    let registry: [String: Any]
    let powerSource: [String: Any]?
    let adapterDetails: [String: Any]?
    /// HID 原始读数（未合并），原始数据页用。
    let sensors: [ExpHIDSensors.Reading]
    /// 同一 SMC key 的副本取平均后的读数，所有派生值都从这里算。
    let readings: [ExpHIDSensors.Reading]
    let temperatures: [ExpHIDSensors.Reading]
    let temperaturesByZone: [ExpZoneTemperatures]
    let hottestSensor: ExpHIDSensors.Reading?
    let batteryTemperatureReadings: [ExpHIDSensors.Reading]

    let usbInputVoltage: Double?
    let usbInputCurrent: Double?
    let wirelessInputVoltage: Double?
    let wirelessInputCurrent: Double?
    let batteryRailVoltage: Double?
    let batteryRailCurrent: Double?

    /// 适配器输入功率（端口或线圈处电压×电流）。
    /// 进电池功率明显大于它时说明输入传感器只看到一部分路径，此时为 nil，
    /// 原始乘积放在 partialInputWatts 里只作说明，不参与派生计算。
    let inputWatts: Double?
    let partialInputWatts: Double?
    /// 进电池功率（+）/ 放电功率（−）。
    let batteryWatts: Double?

    private let zoneHottest: [ExpThermalZone: ExpHIDSensors.Reading]

    init(date: Date = Date(),
         registry: [String: Any] = [:],
         powerSource: [String: Any]? = nil,
         adapterDetails: [String: Any]? = nil,
         sensors: [ExpHIDSensors.Reading] = []) {
        self.date = date
        self.registry = registry
        self.powerSource = powerSource
        self.adapterDetails = adapterDetails
        self.sensors = sensors
        let externalConnected = Self.externalConnected(registry: registry, powerSource: powerSource)
        let readings = Self.mergingCopies(sensors)
        self.readings = readings

        var byName: [String: ExpHIDSensors.Reading] = [:]
        var byKey: [String: ExpHIDSensors.Reading] = [:]
        var temperatures: [ExpHIDSensors.Reading] = []
        for reading in readings {
            if byName[reading.name] == nil { byName[reading.name] = reading }
            if !reading.key.isEmpty, byKey[reading.key] == nil { byKey[reading.key] = reading }
            guard reading.kind == .temperature else { continue }
            guard ExpHIDSensors.plausibleCelsius.contains(reading.value) else { continue }
            if Self.isRejectedTemperature(reading, allSensors: readings, externalConnected: externalConnected) { continue }
            temperatures.append(reading)
        }
        self.temperatures = temperatures

        func sensor(_ key: String, _ name: String) -> Double? {
            (byKey[key] ?? byName[name])?.value
        }
        func rail(_ kind: ExpHIDSensors.Kind, _ fragments: [String]) -> Double? {
            readings.first { reading in
                reading.kind == kind && fragments.contains { reading.name.localizedCaseInsensitiveContains($0) }
            }?.value
        }

        let usbVoltage = sensor("VQ0u", "Charger VQ0u") ?? rail(.voltage, ["VQ0u"])
        let usbCurrent = sensor("IQ0u", "Charger IQ0u") ?? rail(.current, ["IQ0u"])
        let coilVoltage = byKey["VQ1u"]?.value ?? rail(.voltage, ["Q1u"])
        let coilCurrent = byKey["IQ1u"]?.value ?? rail(.current, ["Q1u"])
        let cellCurrent = sensor("IQ0B", "Charger IQ0B") ?? rail(.current, ["IQ0B"])
        let cellVoltage = sensor("VQ0l", "Charger VQ0l")
            ?? sensor("VP0u", "PMU VP0u")
            ?? rail(.voltage, ["VQ0l", "VP0u"])

        usbInputVoltage = usbVoltage
        usbInputCurrent = usbCurrent
        wirelessInputVoltage = coilVoltage
        wirelessInputCurrent = coilCurrent
        batteryRailVoltage = cellVoltage
        batteryRailCurrent = cellCurrent

        let sensedInputWatts: Double?
        if let voltage = usbVoltage, let current = usbCurrent, voltage > 0.5 {
            sensedInputWatts = voltage * current
        } else if let voltage = coilVoltage, let current = coilCurrent, voltage > 0.5 {
            sensedInputWatts = voltage * current
        } else {
            sensedInputWatts = nil
        }

        let registryVoltage = Self.int("Voltage", in: registry).map { Double($0) / 1000 }
        let registryCurrent = Self.int("InstantAmperage", in: registry).map { Double($0) / 1000 }
        let railAnswers = cellCurrent.map { externalConnected || $0 != 0 || registryCurrent == nil } ?? false
        let cellWatts: Double?
        if railAnswers, let current = cellCurrent, let voltage = cellVoltage ?? registryVoltage {
            cellWatts = current * voltage
        } else if let current = registryCurrent, let voltage = registryVoltage ?? cellVoltage {
            cellWatts = voltage * current
        } else {
            cellWatts = nil
        }
        batteryWatts = cellWatts

        if let sensed = sensedInputWatts, let cell = cellWatts, Self.exceedsInput(cell: cell, input: sensed) {
            inputWatts = nil
            partialInputWatts = sensed
        } else {
            inputWatts = sensedInputWatts
            partialInputWatts = nil
        }

        var grouped: [ExpThermalZone: [ExpHIDSensors.Reading]] = [:]
        var hottestByZone: [ExpThermalZone: ExpHIDSensors.Reading] = [:]
        var hottestOverall: ExpHIDSensors.Reading?
        for reading in temperatures {
            let zone = ExpSensorCatalog.zone(for: reading.name)
            grouped[zone, default: []].append(reading)
            guard Self.isLiveTemperature(reading) else { continue }
            if reading.value > (hottestByZone[zone]?.value ?? -Double.greatestFiniteMagnitude) {
                hottestByZone[zone] = reading
            }
            if reading.value > (hottestOverall?.value ?? -Double.greatestFiniteMagnitude) {
                hottestOverall = reading
            }
        }
        zoneHottest = hottestByZone
        hottestSensor = hottestOverall
        let batteryReadings = (grouped[.battery] ?? [])
            .filter(Self.isLiveTemperature)
            .sorted { $0.value < $1.value }
        batteryTemperatureReadings = batteryReadings
        let batteryMedian = Self.median(batteryReadings.map { $0.value })
        temperaturesByZone = grouped
            .map { zone, zoneReadings in
                ExpZoneTemperatures(
                    zone: zone,
                    readings: zoneReadings.sorted { left, right in
                        let leftLive = Self.isLiveTemperature(left)
                        let rightLive = Self.isLiveTemperature(right)
                        if leftLive != rightLive { return leftLive }
                        return left.value > right.value
                    },
                    representative: zone == .battery ? batteryMedian : hottestByZone[zone]?.value
                )
            }
            .sorted { $0.zone.order < $1.zone.order }
    }

    // MARK: 充电状态

    var isCharging: Bool {
        if registry["IsCharging"] != nil { return bool("IsCharging", in: registry) }
        return bool("Is Charging", in: powerSource)
    }
    var externalConnected: Bool {
        Self.externalConnected(registry: registry, powerSource: powerSource)
    }
    var fullyCharged: Bool {
        if registry["FullyCharged"] != nil { return bool("FullyCharged", in: registry) }
        return bool("Is Charged", in: powerSource)
    }
    var percent: Int? { int("CurrentCapacity", in: registry) ?? int("Current Capacity", in: powerSource) }
    var timeRemainingMinutes: Int? {
        if let value = int("TimeRemaining", in: registry), value > 0, value != 65535 { return value }
        let key = isCharging ? "Time to Full Charge" : "Time to Empty"
        if let value = int(key, in: powerSource), value > 0 { return value }
        return nil
    }
    var registryVoltage: Double? { int("Voltage", in: registry).map { Double($0) / 1000 } }
    var registryCurrent: Double? { int("InstantAmperage", in: registry).map { Double($0) / 1000 } }
    var batteryVoltage: Double? { batteryRailVoltage ?? registryVoltage }
    var batteryCurrent: Double? { batteryRailCurrent ?? registryCurrent }
    var batteryTemperature: Double? { Self.median(batteryTemperatureReadings.map { $0.value }) }
    var chargerTemperature: Double? { zoneHottest[.charger]?.value }
    var socTemperature: Double? { zoneHottest[.soc]?.value }
    var isWirelessInput: Bool { (wirelessInputVoltage ?? 0) > 1 && (usbInputVoltage ?? 0) < 1 }

    /// 输入功率里真正进电池的占比（%），其余含手机自身负载+转换损耗。
    var chargePathEfficiency: Double? {
        guard let inputWatts, inputWatts > 0.5, let batteryWatts, batteryWatts > 0 else { return nil }
        return min(batteryWatts / inputWatts, 1) * 100
    }
    /// 输入与进电池之差（负载+损耗混合，不是纯发热）。
    var unaccountedPowerWatts: Double? {
        guard let inputWatts, let batteryWatts, inputWatts > batteryWatts else { return nil }
        return inputWatts - batteryWatts
    }

    // MARK: iPhone 18 Pro 高功率读数减半提示

    static let modelIdentifier: String = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated
        }
        var info = utsname()
        guard uname(&info) == 0 else { return "unknown" }
        return Mirror(reflecting: info.machine).children.reduce(into: "") { result, element in
            guard let byte = element.value as? Int8, byte != 0 else { return }
            result.append(Character(UnicodeScalar(UInt8(byte))))
        }
    }()

    /// iPhone 18 Pro 系列有线充电超过约 30W 时，传感器可能只读到约一半
    /// （MiniWatts 上游用串联功率计实测确认）。只是提醒，不是检测。
    var mayReadHalfInput: Bool {
        guard Self.modelIdentifier.hasPrefix("iPhone19,"), externalConnected, !adapterIsWireless,
              let watts = activeProfile?.watts ?? negotiatedContract?.watts else { return false }
        return watts > 30
    }

    // MARK: 适配器

    var adapter: [String: Any]? {
        (registry["AdapterDetails"] as? [String: Any])
            ?? (registry["AppleRawAdapterDetails"] as? [String: Any])
            ?? adapterDetails
    }
    var adapterName: String? {
        (adapter?["Name"] as? String) ?? (adapter?["Description"] as? String)
    }
    var adapterManufacturer: String? { adapter?["Manufacturer"] as? String }
    var adapterIsWireless: Bool { bool("IsWireless", in: adapter) || isWirelessInput }
    var adapterVoltageMillivolts: Int? {
        int("Voltage", in: adapter) ?? int("AdapterVoltage", in: adapter)
    }
    var adapterCurrentMilliamps: Int? { int("Current", in: adapter) }
    /// 适配器额定功率（铭牌），读不到时退回协商上限。
    var adapterRatedWatts: Double? {
        if let watts = int("Watts", in: adapter) { return Double(watts) }
        return negotiatedContract?.watts
    }
    var adapterUtilisation: Double? {
        guard let inputWatts, let rated = adapterRatedWatts, rated > 0 else { return nil }
        return min(inputWatts / rated, 1)
    }

    private var adapterMenu: [(index: Int, millivolts: Int, milliamps: Int)] {
        guard let menu = adapter?["UsbHvcMenu"] as? [[String: Any]] else { return [] }
        return menu.enumerated().compactMap { offset, entry in
            guard let voltage = int("MaxVoltage", in: entry),
                  let current = int("MaxCurrent", in: entry) else { return nil }
            return (int("Index", in: entry) ?? offset, voltage, current)
        }
        .sorted { $0.index < $1.index }
    }

    /// 适配器广播的全部档位。可调档位（AVS）在菜单里只给范围上限，
    /// 按 USB PD 规定的顺序推断：固定档在前且电压递增，
    /// 不递增的 15/20V 条目是 SPR AVS，20V 以上的重复条目是 EPR AVS。
    var adapterProfiles: [ExpPDProfile] {
        var highestFixed = 0
        var pastFixed = false
        var profiles: [ExpPDProfile] = []
        for entry in adapterMenu {
            if entry.millivolts == 0xFFFF || entry.milliamps == 0xFFFF {
                pastFixed = true
                continue
            }
            guard entry.millivolts > 0, entry.milliamps > 0 else { continue }
            let rises = entry.millivolts > highestFixed
            let kind: ExpPDProfile.Kind
            if entry.millivolts > 20_000 {
                kind = rises ? .fixed : .eprAVS
            } else if pastFixed || !rises, entry.millivolts == 15_000 || entry.millivolts == 20_000 {
                kind = .sprAVS
                pastFixed = true
            } else {
                kind = .fixed
            }
            if kind == .fixed { highestFixed = max(highestFixed, entry.millivolts) }
            profiles.append(ExpPDProfile(index: entry.index,
                                         voltageMillivolts: entry.millivolts,
                                         currentMilliamps: entry.milliamps,
                                         kind: kind))
        }
        return profiles.sorted {
            ($0.voltageMillivolts, $0.isAdjustable ? 1 : 0, $0.index)
                < ($1.voltageMillivolts, $1.isAdjustable ? 1 : 0, $1.index)
        }
    }

    /// 菜单里以 65535×65535 占位的条目（多半是 PPS 等可调档，iOS 不给范围）。
    var adapterUnreportedProfileIndices: [Int] {
        adapterMenu.filter { $0.millivolts == 0xFFFF || $0.milliamps == 0xFFFF }.map { $0.index }
    }
    var negotiatedProfileIndex: Int? { int("UsbHvcHvcIndex", in: adapter) }
    var activeProfile: ExpPDProfile? {
        guard let active = negotiatedProfileIndex else { return nil }
        return adapterProfiles.first { $0.index == active }
    }
    var isOnUnreportedProfile: Bool {
        guard let active = negotiatedProfileIndex else { return false }
        return adapterUnreportedProfileIndices.contains(active)
    }
    /// 当前协商的电压/电流上限（不是实时测量值）。
    var negotiatedContract: ExpPDContract? {
        if let voltage = adapterVoltageMillivolts, let current = adapterCurrentMilliamps,
           voltage > 0, current > 0 {
            return ExpPDContract(voltageMillivolts: voltage, currentMilliamps: current)
        }
        return activeProfile.map {
            ExpPDContract(voltageMillivolts: $0.voltageMillivolts, currentMilliamps: $0.currentMilliamps)
        }
    }
    var usesPowerDelivery: Bool? {
        guard externalConnected, !adapterIsWireless, let adapter else { return nil }
        let description = (adapter["Description"] as? String)?.lowercased() ?? ""
        if description.hasPrefix("pd") || adapterMenu.count > 1 { return true }
        return description.hasPrefix("usb") ? false : nil
    }

    // MARK: 线缆路径电阻（单样本估算）

    /// 协商电压 − 端口实测电压。固定档位下电源稳压到协商值，
    /// 差值即线缆+插头上的压降；可调档位/占位档位时不成立，返回 nil。
    var inputVoltageDropVolts: Double? {
        guard !isWirelessInput, !isOnUnreportedProfile, activeProfile?.isAdjustable != true,
              let measured = usbInputVoltage, measured > 0.5,
              let contract = adapterVoltageMillivolts, contract > 0 else { return nil }
        return Double(contract) / 1000 - measured
    }
    /// 压降 ÷ 输入电流。电流太小时压降淹没在噪声里，不给数。
    var inputPathMilliohms: Double? {
        guard partialInputWatts == nil, !mayReadHalfInput, let drop = inputVoltageDropVolts, drop > 0,
              let current = usbInputCurrent, current >= 0.15
        else { return nil }
        return drop / current * 1000
    }
    /// 实际取流占适配器提供电流的比例。
    var inputCurrentUtilisation: Double? {
        guard !isWirelessInput, partialInputWatts == nil, !mayReadHalfInput, let current = usbInputCurrent,
              let ceiling = adapterCurrentMilliamps, ceiling > 0 else { return nil }
        return current / (Double(ceiling) / 1000)
    }

    // MARK: 内部工具

    /// 同一 SMC key 的多份副本取平均（iOS 27 每 key 两份，是同一信号，
    /// 不能相加）。
    static func mergingCopies(_ sensors: [ExpHIDSensors.Reading]) -> [ExpHIDSensors.Reading] {
        struct Identity: Hashable { let key: String; let kind: ExpHIDSensors.Kind }
        var sums: [Identity: (total: Double, count: Int)] = [:]
        for reading in sensors where !reading.key.isEmpty {
            let identity = Identity(key: reading.key, kind: reading.kind)
            let sum = sums[identity] ?? (0, 0)
            sums[identity] = (sum.total + reading.value, sum.count + 1)
        }
        guard sums.values.contains(where: { $0.count > 1 }) else { return sensors }
        var emitted = Set<Identity>()
        return sensors.compactMap { reading in
            guard !reading.key.isEmpty else { return reading }
            let identity = Identity(key: reading.key, kind: reading.kind)
            guard emitted.insert(identity).inserted, let sum = sums[identity] else { return nil }
            guard sum.count > 1 else { return reading }
            return ExpHIDSensors.Reading(name: reading.name,
                                         kind: reading.kind,
                                         value: sum.total / Double(sum.count),
                                         key: reading.key,
                                         index: reading.index)
        }
    }

    /// PMU tcal 是校准常数不是实时温度，排除在最高温排名外。
    private static func isLiveTemperature(_ reading: ExpHIDSensors.Reading) -> Bool {
        !reading.name.localizedCaseInsensitiveContains("tcal")
    }

    /// 进电池功率明显大于输入 = 输入传感器只看到一部分路径。
    private static func exceedsInput(cell: Double, input: Double) -> Bool {
        cell > input * 1.2 && cell - input > 1.5
    }

    /// 哨兵温度值过滤：恰好 0.0（未上电传感器）、tdev 极低温、
    /// 充电芯片 die 高得离谱且无对应结温佐证。
    private static func isRejectedTemperature(_ reading: ExpHIDSensors.Reading,
                                              allSensors: [ExpHIDSensors.Reading],
                                              externalConnected: Bool) -> Bool {
        if reading.value == 0 { return true }
        let name = reading.name.lowercased()
        if name.contains("tdev"), reading.value < -10 { return true }
        guard let rail = chargeDieRail(in: name), reading.value > 85 else { return false }
        let junction = allSensors.first {
            $0.kind == .temperature
                && $0.name.localizedCaseInsensitiveContains("tq\(rail)j")
                && ExpHIDSensors.plausibleCelsius.contains($0.value)
        }?.value
        guard externalConnected, let junction, junction >= 60 else { return true }
        return false
    }

    private static func chargeDieRail(in lowercasedName: String) -> Substring? {
        guard let prefix = lowercasedName.range(of: "tq") else { return nil }
        let tail = lowercasedName[prefix.upperBound...]
        let digits = tail.prefix(while: { $0.isNumber })
        let rest = tail.dropFirst(digits.count)
        guard !digits.isEmpty, rest.first == "d", !(rest.dropFirst().first?.isLetter ?? false) else { return nil }
        return digits
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    private static func externalConnected(registry: [String: Any], powerSource: [String: Any]?) -> Bool {
        if registry["ExternalConnected"] != nil { return bool("ExternalConnected", in: registry) }
        if let state = powerSource?["Power Source State"] as? String { return state == "AC Power" }
        return bool("Raw External Connected", in: powerSource)
    }

    /// IOKit 把负数以无符号回绕形式报回来（如 -658mA 变成极大正数）。
    static func signed(_ number: NSNumber) -> Int {
        let value = number.int64Value
        if value > Int64(Int32.max) || value < Int64(Int32.min) {
            return Int(Int32(truncatingIfNeeded: value))
        }
        return Int(value)
    }

    private static func int(_ key: String, in dictionary: [String: Any]?) -> Int? {
        guard let dictionary, let number = dictionary[key] as? NSNumber else { return nil }
        return signed(number)
    }
    private func int(_ key: String, in dictionary: [String: Any]?) -> Int? {
        Self.int(key, in: dictionary)
    }
    private static func bool(_ key: String, in dictionary: [String: Any]?) -> Bool {
        guard let dictionary else { return false }
        if let value = dictionary[key] as? Bool { return value }
        if let number = dictionary[key] as? NSNumber { return number.boolValue }
        return false
    }
    private func bool(_ key: String, in dictionary: [String: Any]?) -> Bool {
        Self.bool(key, in: dictionary)
    }
}

// MARK: - 充电预估（移植自 MiniWatts ChargeForecast）
//
// 按电量实际上升速度推算到 80%/100% 的时间。80% 以下近似恒流，
// 以上按典型锂电涓流曲线给每 1% 加权（80–90: 2 倍，90–95: 3 倍，95+: 4.5 倍），
// 所以 80% 之后是模型估算，会随实测速率自我修正。
// 至少需要两次电量变化才有结果。

nonisolated struct ExpChargeForecast: Hashable, Sendable {
    let percent: Int
    let reachedAt: Date
    let step: Int
    let secondsPerUnit: Double
    let measuredRise: Int
    let measuredSpan: TimeInterval

    static let taperStart = 80

    static func weight(_ percent: Int) -> Double {
        switch percent {
        case ..<taperStart: return 1
        case ..<90: return 2
        case ..<95: return 3
        default: return 4.5
        }
    }

    private static func units(from start: Int, to end: Int) -> Double {
        guard end > start else { return 0 }
        return (start..<end).reduce(0) { $0 + weight($1) }
    }

    init?(levelChanges: [(date: Date, percent: Int)]) {
        guard levelChanges.count >= 2, let first = levelChanges.first, let last = levelChanges.last else { return nil }
        let span = last.date.timeIntervalSince(first.date)
        let rise = last.percent - first.percent
        guard span > 0, rise > 0 else { return nil }
        percent = last.percent
        reachedAt = last.date
        secondsPerUnit = span / Self.units(from: first.percent, to: last.percent)
        step = Self.step(in: levelChanges.map { $0.percent })
        measuredRise = rise
        measuredSpan = span
    }

    private static func step(in levels: [Int]) -> Int {
        zip(levels, levels.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }.min() ?? 1
    }

    func secondsRemaining(to target: Int, from currentPercent: Int, at now: Date) -> TimeInterval {
        guard target > currentPercent else { return 0 }
        let whole = secondsPerUnit * Self.units(from: currentPercent, to: target)
        guard currentPercent == percent else { return whole }
        let beyondStep = secondsPerUnit * Self.units(from: min(currentPercent + step, target), to: target)
        let elapsed = max(now.timeIntervalSince(reachedAt), 0)
        return max(whole - elapsed, beyondStep)
    }
}

// MARK: - 充电历史（App 打开期间记录，本地持久化）

struct ExpChargeSession: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Date
    var end: Date
    var startPercent: Int?
    var endPercent: Int?
    var peakInputWatts: Double?
    /// 按输入功率积分的电量（Wh）；输入读不到时为 0 并在界面注明。
    var energyWh: Double = 0
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

// MARK: - 监控器：每秒刷新一次

@MainActor
final class ExpPowerMonitor: ObservableObject {
    @Published private(set) var snapshot: ExpPowerSnapshot?
    @Published private(set) var forecast: ExpChargeForecast?
    @Published private(set) var sessions: [ExpChargeSession] = []
    @Published private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @Published private(set) var lowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled

    private let ioKit = ExpIOKitBattery()
    private let hid = ExpHIDSensors()
    private var timer: Timer?
    private var tickCount = 0
    private var levelChanges: [(date: Date, percent: Int)] = []
    private var lastPercent: Int?
    private var currentSession: ExpChargeSession?
    private var lastTickDate: Date?

    private static let sessionsKey = "exp_charge_sessions"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.sessionsKey),
           let decoded = try? JSONDecoder().decode([ExpChargeSession].self, from: data) {
            sessions = decoded
        }
    }

    func start() {
        guard timer == nil else { return }
        tick()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        finishSession(at: Date())
    }

    func clearSessions() {
        sessions = []
        saveSessions()
    }

    private func tick() {
        tickCount += 1
        // 充电器传感器插电后才出现；每 5 秒重扫一次（枚举很便宜）。
        if tickCount % 5 == 0 { hid?.rescan() }
        let now = Date()
        let registry = ioKit?.readRegistryProperties() ?? [:]
        let powerSource = ioKit?.readPowerSources().first
        let adapter = ioKit?.readAdapterDetails()
        let sensors = hid?.read() ?? []
        let snap = ExpPowerSnapshot(date: now, registry: registry, powerSource: powerSource,
                                    adapterDetails: adapter, sensors: sensors)
        snapshot = snap
        thermalState = ProcessInfo.processInfo.thermalState
        lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        updateForecast(snap, now: now)
        updateSession(snap, now: now)
        lastTickDate = now
    }

    private func updateForecast(_ snap: ExpPowerSnapshot, now: Date) {
        guard snap.externalConnected, snap.isCharging, let percent = snap.percent else {
            if !snap.externalConnected {
                levelChanges = []
                lastPercent = nil
                forecast = nil
            }
            return
        }
        if let last = lastPercent, percent != last {
            if percent > last {
                levelChanges.append((date: now, percent: percent))
                if levelChanges.count > 30 { levelChanges.removeFirst(levelChanges.count - 30) }
            } else {
                levelChanges = []
            }
        }
        lastPercent = percent
        forecast = ExpChargeForecast(levelChanges: levelChanges)
    }

    private func updateSession(_ snap: ExpPowerSnapshot, now: Date) {
        let active = snap.externalConnected && (snap.isCharging || (snap.inputWatts ?? 0) > 0.5)
        if active {
            if currentSession == nil {
                currentSession = ExpChargeSession(start: now, end: now,
                                                  startPercent: snap.percent,
                                                  endPercent: snap.percent,
                                                  peakInputWatts: snap.inputWatts)
            }
            if var session = currentSession {
                session.end = now
                session.endPercent = snap.percent ?? session.endPercent
                if let watts = snap.inputWatts {
                    session.peakInputWatts = max(session.peakInputWatts ?? 0, watts)
                    if let last = lastTickDate {
                        let dt = now.timeIntervalSince(last)
                        if dt > 0, dt < 10 { session.energyWh += watts * dt / 3600 }
                    }
                }
                currentSession = session
            }
        } else if currentSession != nil {
            finishSession(at: now)
        }
    }

    private func finishSession(at date: Date) {
        guard var session = currentSession else { return }
        session.end = date
        currentSession = nil
        // 太短的（误插拔）不记。
        guard session.duration >= 30 else { return }
        sessions.insert(session, at: 0)
        if sessions.count > 50 { sessions = Array(sessions.prefix(50)) }
        saveSessions()
    }

    private func saveSessions() {
        if let data = try? JSONEncoder().encode(sessions) {
            UserDefaults.standard.set(data, forKey: Self.sessionsKey)
        }
    }

    /// 当前正在进行的会话（界面展示用）。
    var liveSession: ExpChargeSession? { currentSession }

    /// 原始数据文本（可复制/分享）。
    func rawDataText() -> String {
        guard let snap = snapshot else { return "暂无数据" }
        var lines: [String] = []
        lines.append("安克 Prime 实验功能 · 原始数据")
        lines.append("时间: \(snap.date.formatted(.dateTime.year().month().day().hour().minute().second()))")
        lines.append("机型: \(ExpPowerSnapshot.modelIdentifier)")
        lines.append("电量: \(snap.percent.map { "\($0)%" } ?? "—")  外部电源: \(snap.externalConnected ? "已连接" : "未连接")  充电中: \(snap.isCharging ? "是" : "否")")
        lines.append("")
        lines.append("[HID 传感器 \(snap.sensors.count) 个]")
        for reading in snap.sensors {
            let key = reading.key.isEmpty ? "" : " [\(reading.key)]"
            lines.append("\(reading.name)\(key) = \(reading.formatted)")
        }
        lines.append("")
        lines.append("[适配器]")
        if let adapter = snap.adapter {
            for key in adapter.keys.sorted() {
                if key == "UsbHvcMenu" { continue }
                lines.append("\(key) = \(String(describing: adapter[key] ?? ""))")
            }
            for profile in snap.adapterProfiles {
                lines.append("档位#\(profile.index) \(profile.label) \(String(format: "%.1f W", profile.watts)) \(profile.kindText)\(profile.index == snap.negotiatedProfileIndex ? " ← 当前" : "")")
            }
        } else {
            lines.append("—")
        }
        lines.append("")
        lines.append("[注册表]")
        for key in snap.registry.keys.sorted() {
            lines.append("\(key) = \(String(describing: snap.registry[key] ?? ""))")
        }
        lines.append("")
        lines.append("[powerd 电源]")
        if let source = snap.powerSource {
            for key in source.keys.sorted() {
                lines.append("\(key) = \(String(describing: source[key] ?? ""))")
            }
        } else {
            lines.append("—")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 界面

private func expWatts(_ value: Double?) -> String {
    guard let value else { return "—" }
    return String(format: abs(value) < 10 ? "%.2f W" : "%.1f W", value)
}
private func expVolts(_ value: Double?) -> String {
    guard let value else { return "—" }
    return String(format: "%.2f V", value)
}
private func expAmps(_ value: Double?) -> String {
    guard let value else { return "—" }
    return String(format: "%.2f A", value)
}
private func expTemp(_ value: Double?) -> String {
    guard let value else { return "—" }
    return String(format: "%.1f °C", value)
}
private func expDuration(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "—" }
    let total = Int(seconds.rounded())
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    if hours > 0 { return "\(hours) 小时 \(minutes) 分" }
    if minutes > 0 { return "\(minutes) 分 \(secs) 秒" }
    return "\(secs) 秒"
}

private struct ExpRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack {
            Text(title).foregroundStyle(.primary)
            Spacer()
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.subheadline)
        .padding(.vertical, 3)
    }
}

struct ExperimentalView: View {
    @StateObject private var monitor = ExpPowerMonitor()
    @State private var copied = false
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let snap = monitor.snapshot {
                        powerCard(snap)
                        forecastCard(snap)
                        adapterCard(snap)
                        thermalCard(snap)
                        historyCard
                        rawCard(snap)
                    } else {
                        Text("正在读取传感器…").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                    Text("数据来自手机自身电源传感器（移植自开源项目 MiniWatts，Apache-2.0）。读不到的项显示“—”。")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .navigationTitle("实验功能")
            .pageBackground()
        }
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    // MARK: 功率

    private func powerCard(_ snap: ExpPowerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "功率")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(snap.inputWatts.map { String(format: abs($0) < 10 ? "%.2f" : "%.1f", $0) } ?? "—")
                    .font(.system(size: 40, weight: .bold).monospacedDigit())
                    .foregroundStyle(Theme.cyan)
                Text("W 充电器输入").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Text(statusText(snap)).font(.subheadline.bold())
                    .foregroundStyle(snap.isCharging ? Color(red: 0.20, green: 0.78, blue: 0.35) : .secondary)
            }
            if snap.partialInputWatts != nil {
                Text("输入传感器只看到一部分充电路径（进电池功率大于输入读数），输入功率暂不可信，原始乘积 \(expWatts(snap.partialInputWatts))。")
                    .font(.caption).foregroundStyle(.orange)
            } else if snap.mayReadHalfInput {
                Text("提示：iPhone 18 Pro 系列高功率充电时传感器可能只读到约一半，实际输入可能约为显示值的两倍。")
                    .font(.caption).foregroundStyle(.orange)
            }
            Divider()
            ExpRow(title: "进电池功率", value: expWatts(snap.batteryWatts))
            ExpRow(title: "负载 + 损耗", value: expWatts(snap.unaccountedPowerWatts))
            ExpRow(title: "充电路径效率", value: snap.chargePathEfficiency.map { String(format: "%.0f %%", $0) } ?? "—")
            Divider()
            ExpRow(title: "USB-C 输入", value: "\(expVolts(snap.usbInputVoltage)) · \(expAmps(snap.usbInputCurrent))")
            if snap.wirelessInputVoltage != nil {
                ExpRow(title: "无线输入", value: "\(expVolts(snap.wirelessInputVoltage)) · \(expAmps(snap.wirelessInputCurrent))")
            }
            ExpRow(title: "电池电压 / 电流", value: "\(expVolts(snap.batteryVoltage)) · \(expAmps(snap.batteryCurrent))")
            ExpRow(title: "电量", value: snap.percent.map { "\($0) %" } ?? "—")
            if let minutes = snap.timeRemainingMinutes {
                ExpRow(title: snap.isCharging ? "系统预估充满" : "系统预估续航",
                       value: expDuration(TimeInterval(minutes) * 60))
            }
        }
        .officialCard()
    }

    private func statusText(_ snap: ExpPowerSnapshot) -> String {
        if snap.fullyCharged { return "已充满" }
        if snap.isCharging { return "充电中" }
        if snap.externalConnected { return "已连接电源" }
        return "未连接电源"
    }

    // MARK: 充电预估

    private func forecastCard(_ snap: ExpPowerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "充电预估")
            if snap.externalConnected, snap.isCharging, let percent = snap.percent {
                if let forecast = monitor.forecast {
                    if percent < 80 {
                        ExpRow(title: "充到 80%",
                               value: "\(expDuration(forecast.secondsRemaining(to: 80, from: percent, at: Date()))) · 约 \(etaText(forecast.secondsRemaining(to: 80, from: percent, at: Date())))")
                    }
                    ExpRow(title: "充到 100%",
                           value: "\(expDuration(forecast.secondsRemaining(to: 100, from: percent, at: Date()))) · 约 \(etaText(forecast.secondsRemaining(to: 100, from: percent, at: Date())))")
                    Text("按实测上升速度推算（已观测 \(forecast.measuredRise)% / \(expDuration(forecast.measuredSpan))）；80% 之后按涓流曲线估算。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("正在观测电量上升速度，电量变化两次后给出预估，通常需要几分钟。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                Text("插上电源开始充电后，这里会预估充到 80% / 100% 的时间。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .officialCard()
    }

    private func etaText(_ seconds: TimeInterval) -> String {
        Date().addingTimeInterval(seconds).formatted(.dateTime.hour().minute())
    }

    // MARK: 适配器

    private func adapterCard(_ snap: ExpPowerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "适配器")
            if snap.externalConnected {
                if let name = snap.adapterName {
                    ExpRow(title: "名称", value: name)
                }
                if let manufacturer = snap.adapterManufacturer {
                    ExpRow(title: "厂商", value: manufacturer)
                }
                ExpRow(title: "类型", value: snap.adapterIsWireless ? "无线充电" : (snap.usesPowerDelivery == true ? "USB PD" : "USB"))
                ExpRow(title: "额定功率", value: expWatts(snap.adapterRatedWatts))
                ExpRow(title: "当前协商", value: snap.negotiatedContract.map { "\($0.label) · \(expWatts($0.watts))" } ?? "—")
                ExpRow(title: "功率利用率", value: snap.adapterUtilisation.map { String(format: "%.0f %%", $0 * 100) } ?? "—")
                ExpRow(title: "取流比例", value: snap.inputCurrentUtilisation.map { String(format: "%.0f %%", $0 * 100) } ?? "—")
                ExpRow(title: "线缆压降", value: snap.inputVoltageDropVolts.map { String(format: "%.2f V", $0) } ?? "—")
                ExpRow(title: "路径电阻估算", value: snap.inputPathMilliohms.map { String(format: "%.0f mΩ", $0) } ?? "—")
                if !snap.adapterProfiles.isEmpty || !snap.adapterUnreportedProfileIndices.isEmpty {
                    Divider()
                    Text("广播档位").font(.subheadline.bold())
                    ForEach(snap.adapterProfiles) { profile in
                        HStack {
                            Text(profile.label).monospacedDigit()
                            Text(profile.kindText).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(expWatts(profile.watts)).foregroundStyle(.secondary).monospacedDigit()
                            if profile.index == snap.negotiatedProfileIndex {
                                Text("当前").font(.caption.bold()).foregroundStyle(Theme.cyan)
                            }
                        }
                        .font(.subheadline)
                        .padding(.vertical, 2)
                    }
                    ForEach(snap.adapterUnreportedProfileIndices, id: \.self) { index in
                        HStack {
                            Text("可调档位（iOS 未报告范围）")
                            Spacer()
                            if index == snap.negotiatedProfileIndex {
                                Text("当前").font(.caption.bold()).foregroundStyle(Theme.cyan)
                            }
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                    }
                }
            } else {
                Text("未连接电源，插上充电器后显示 PD 协商与档位信息。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .officialCard()
    }

    // MARK: 温度

    private func thermalCard(_ snap: ExpPowerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "温度")
            ExpRow(title: "电池", value: expTemp(snap.batteryTemperature))
            ExpRow(title: "充电芯片", value: expTemp(snap.chargerTemperature))
            ExpRow(title: "芯片（最高）", value: expTemp(snap.socTemperature))
            if let hottest = snap.hottestSensor {
                ExpRow(title: "全机最高", value: "\(expTemp(hottest.value))（\(hottest.name)）")
            }
            ExpRow(title: "系统热状态", value: thermalStateText)
            if monitor.lowPowerMode {
                ExpRow(title: "低电量模式", value: "已开启")
            }
            if snap.temperaturesByZone.isEmpty {
                Text("暂未读到温度传感器。").font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(snap.temperaturesByZone) { zoneGroup in
                    Divider()
                    HStack {
                        Image(systemName: zoneGroup.zone.symbol).foregroundStyle(Theme.cyan)
                        Text(zoneGroup.zone.title).font(.subheadline.bold())
                        Spacer()
                        Text(expTemp(zoneGroup.representative)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    ForEach(zoneGroup.readings) { reading in
                        HStack {
                            Text(reading.key.isEmpty ? reading.name : "\(reading.name) [\(reading.key)]")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(expTemp(reading.value)).font(.caption).monospacedDigit()
                        }
                        .padding(.leading, 24).padding(.vertical, 1)
                    }
                }
            }
        }
        .officialCard()
    }

    private var thermalStateText: String {
        switch monitor.thermalState {
        case .nominal: return "正常"
        case .fair: return "偏热（系统可能微调性能/充电电流）"
        case .serious: return "过热（系统正在限制充电电流）"
        case .critical: return "严重过热（可能暂停充电）"
        @unknown default: return "未知"
        }
    }

    // MARK: 充电历史

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(text: "充电历史")
                if !monitor.sessions.isEmpty {
                    Button("清空") { showClearConfirm = true }
                        .font(.subheadline).foregroundStyle(.red)
                }
            }
            if let live = monitor.liveSession {
                ExpRow(title: "本次充电（进行中）",
                       value: "\(live.startPercent.map { "\($0)%" } ?? "—") → \(live.endPercent.map { "\($0)%" } ?? "—") · \(expDuration(live.duration))")
                ExpRow(title: "峰值输入 / 已充入",
                       value: "\(expWatts(live.peakInputWatts)) / \(String(format: "%.2f Wh", live.energyWh))")
                Divider()
            }
            if monitor.sessions.isEmpty {
                Text("还没有记录。保持本页打开充电，拔线后会自动记一条（30 秒以上的充电）。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(monitor.sessions) { session in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(session.start.formatted(.dateTime.month().day().hour().minute()))
                                .font(.subheadline.bold())
                            Spacer()
                            Text("\(session.startPercent.map { "\($0)%" } ?? "—") → \(session.endPercent.map { "\($0)%" } ?? "—")")
                                .font(.subheadline).monospacedDigit()
                        }
                        Text("时长 \(expDuration(session.duration)) · 峰值 \(expWatts(session.peakInputWatts)) · 充入 \(String(format: "%.2f Wh", session.energyWh))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .officialCard()
        .confirmationDialog("清空全部充电历史？", isPresented: $showClearConfirm) {
            Button("清空", role: .destructive) { monitor.clearSessions() }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: 原始数据

    private func rawCard(_ snap: ExpPowerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(text: "原始数据")
                Button(copied ? "已复制" : "复制全部") {
                    UIPasteboard.general.string = monitor.rawDataText()
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }
                .font(.subheadline).foregroundStyle(Theme.cyan)
            }
            Text("机型 \(ExpPowerSnapshot.modelIdentifier) · HID 传感器 \(snap.sensors.count) 个（合并后 \(snap.readings.count) 个）")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(snap.sensors) { reading in
                HStack {
                    Text(reading.key.isEmpty ? reading.name : "\(reading.name) [\(reading.key)]")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(reading.formatted).font(.caption).monospacedDigit()
                }
                .padding(.vertical, 1)
            }
            if snap.sensors.isEmpty {
                Text("暂未读到 HID 传感器。").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .officialCard()
    }
}
