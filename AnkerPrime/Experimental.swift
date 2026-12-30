import SwiftUI
import UIKit
import Charts
import Combine

// MARK: - 实验功能：MiniWatts「发热」页 1:1 复刻
//
// 本页完整移植自开源项目 MiniWatts（https://github.com/ResistanceTo/MiniWatts）
// 的 Thermal 页：系统发热状态、热力图、最高温 3 分钟趋势、传感器分区列表，
// 以及其网格纸背景、配色与中文文案（取自上游 Localizable.xcstrings 的 zh-Hans）。
// Apache License 2.0。私有 API（IOKit / IOHIDEventSystemClient）全部用
// dlopen/dlsym 在运行时解析，不链接私有框架；仅适合自签名侧载，
// 无法通过 App Store 审核。
// 与上游的已知差异：温度单位固定跟随系统地区设置（无设置页切换）；
// 监控只在本页打开期间采样（上游全 App 常驻），趋势图从进页面开始积累。

// MARK: - IOKit 注册表 / powerd 读取（移植自 MiniWatts IOKitBattery，仅发热所需）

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

    private let serviceMatching: ServiceMatchingFn
    private let getMatchingService: GetMatchingServiceFn
    private let createProperties: CreatePropertiesFn
    private let objectRelease: ObjectReleaseFn
    private let copyPowerSourcesInfo: CopyPowerSourcesInfoFn?
    private let copyPowerSourcesList: CopyPowerSourcesListFn?
    private let powerSourceDescription: GetPowerSourceDescriptionFn?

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
    }

    /// IOPMPowerSource 注册表属性（iOS 沙盒下通常只剩 BatteryInstalled /
    /// ExternalConnected 两个键；模拟器上还有 Temperature 等）。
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

    /// powerd 的电源描述（外部电源连接状态等）。
    func readPowerSources() -> [[String: Any]] {
        guard let copyPowerSourcesInfo, let copyPowerSourcesList, let powerSourceDescription,
              let blob = copyPowerSourcesInfo()?.takeRetainedValue(),
              let list = copyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return [] }
        return list.compactMap { powerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] }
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

// MARK: - 机身形态（移植自 MiniWatts DeviceForm）

nonisolated enum ExpDeviceForm: Sendable {
    case phone
    case tablet
    case duo   // iPhone Duo — 折叠屏，展开后接近方形

    /// 机型标识，如 "iPhone19,7"；模拟器里取被模拟的机型。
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

    static let current: ExpDeviceForm = {
        let m = modelIdentifier
        if m.hasPrefix("iPad") { return .tablet }
        if m == "iPhone19,4" { return .duo }
        return .phone
    }()
}

// MARK: - 温度分区（移植自 MiniWatts SensorCatalog）

nonisolated enum ExpThermalZone: String, CaseIterable, Identifiable {
    case battery
    case charger
    case wirelessCoil
    case soc
    case storage
    case radio
    case display
    case camera
    case surface
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .battery: return "电池"
        case .charger: return "充电芯片"
        case .wirelessCoil: return "无线充电线圈"
        case .soc: return "SoC 芯片"
        case .storage: return "存储"
        case .radio: return "射频模块"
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
        case .surface: return ExpDeviceForm.current == .tablet ? "ipad" : "iphone"
        case .other: return "sensor"
        }
    }

    /// 热力图示意位置（单位坐标，0,0 左上）：iOS 只报传感器名字和数值、
    /// 没有坐标，所以各区按近年 iPhone 的常见布局固定绘制；iPad 按
    /// iPad Pro 11 英寸布局（主板居中、两块电芯分居两侧）。
    func position(on form: ExpDeviceForm) -> CGPoint {
        switch form {
        case .phone, .duo:
            switch self {
            case .camera: return CGPoint(x: 0.28, y: 0.11)
            case .radio: return CGPoint(x: 0.63, y: 0.12)
            case .soc: return CGPoint(x: 0.37, y: 0.24)
            case .display: return CGPoint(x: 0.70, y: 0.31)
            case .storage: return CGPoint(x: 0.31, y: 0.35)
            case .wirelessCoil: return CGPoint(x: 0.52, y: 0.50)
            case .battery: return CGPoint(x: 0.44, y: 0.65)
            case .surface: return CGPoint(x: 0.73, y: 0.71)
            case .charger: return CGPoint(x: 0.50, y: 0.87)
            case .other: return CGPoint(x: 0.26, y: 0.83)
            }
        case .tablet:
            switch self {
            case .camera: return CGPoint(x: 0.18, y: 0.08)
            case .radio: return CGPoint(x: 0.66, y: 0.08)
            case .soc: return CGPoint(x: 0.50, y: 0.27)
            case .display: return CGPoint(x: 0.82, y: 0.22)
            case .storage: return CGPoint(x: 0.50, y: 0.45)
            case .wirelessCoil: return CGPoint(x: 0.50, y: 0.62)
            case .battery: return CGPoint(x: 0.21, y: 0.56)
            case .surface: return CGPoint(x: 0.80, y: 0.78)
            case .charger: return CGPoint(x: 0.50, y: 0.89)
            case .other: return CGPoint(x: 0.20, y: 0.86)
            }
        }
    }

    /// 发光位置：与标记同处，唯 iPad 电池是两块电芯、两侧都发光。
    func glowPositions(on form: ExpDeviceForm) -> [CGPoint] {
        let pin = position(on: form)
        guard form == .tablet, self == .battery else { return [pin] }
        return [pin, CGPoint(x: 1 - pin.x, y: pin.y)]
    }

    /// 显示顺序，最受关注的在前。
    var order: Int { ExpThermalZone.allCases.firstIndex(of: self) ?? 99 }
}

nonisolated enum ExpSensorCatalog {
    /// 认得的温度传感器的中文名；认不得的保留硬件原名。
    private static let labels: [String: String] = [
        "gas gauge battery": "电芯",
        "Charger TQ0j": "充电芯片结温",
        "Charger TQ0d": "充电芯片核心温度",
    ]

    static func label(for name: String) -> String? {
        labels[name]
    }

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

// MARK: - 温度单位（移植自 MiniWatts TemperatureDisplayUnit，跟随系统地区设置）

nonisolated enum ExpTemperatureUnit: Sendable {
    case celsius
    case fahrenheit

    var symbol: String { self == .celsius ? "°C" : "°F" }

    func value(fromCelsius celsius: Double) -> Double {
        self == .celsius ? celsius : celsius * 9 / 5 + 32
    }

    /// 只有数字："36.4"
    func number(_ celsius: Double, decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f", value(fromCelsius: celsius))
    }

    /// 数字带单位："36.4 °C"
    func reading(_ celsius: Double, decimals: Int = 1) -> String {
        "\(number(celsius, decimals: decimals)) \(symbol)"
    }

    /// 地区要求的单位（含设置里温度单位的覆盖）。没有 API 直接给，
    /// 用 weather 用法的格式样式探：100 °C 在华氏地区写成 212。
    static let regional: ExpTemperatureUnit = {
        let digits = FloatingPointFormatStyle<Double>.number
            .precision(.fractionLength(0))
            .locale(Locale(identifier: "en_US_POSIX"))
        let text = Measurement(value: 100, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: digits)
                .locale(.current))
        return text.contains("212") ? .fahrenheit : .celsius
    }()
}

nonisolated enum ExpFormatting {
    /// "1h 04m"、"4m 12s"、"38s"（移植自 MiniWatts Formatting.duration）
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%dh %02dm", hours, minutes) }
        if minutes > 0 { return String(format: "%dm %02ds", minutes, secs) }
        return "\(secs)s"
    }
}

// MARK: - 发热快照（移植自 MiniWatts PowerSnapshot 的温度部分）

nonisolated struct ExpZoneTemperatures: Identifiable, Hashable {
    let zone: ExpThermalZone
    let readings: [ExpHIDSensors.Reading]
    let representative: Double?
    var id: ExpThermalZone { zone }
}

nonisolated struct ExpThermalSnapshot {
    let date: Date
    let externalConnected: Bool
    /// 全部温度读数（已合并副本、已过滤哨兵值）。
    let temperatures: [ExpHIDSensors.Reading]
    let temperaturesByZone: [ExpZoneTemperatures]
    let hottestSensor: ExpHIDSensors.Reading?
    /// 被排除在推算温度之外的读数说明（上游原文，英文）。
    let temperatureWarnings: [String]
    let batteryTemperatureReadings: [ExpHIDSensors.Reading]
    /// 注册表温度（模拟器/未过滤环境才有），百分之一度。
    let registryTemperature: Double?

    private let zoneHottest: [ExpThermalZone: ExpHIDSensors.Reading]

    init(date: Date = Date(),
         registry: [String: Any] = [:],
         powerSource: [String: Any]? = nil,
         sensors: [ExpHIDSensors.Reading] = []) {
        self.date = date
        let externalConnected = Self.externalConnected(registry: registry, powerSource: powerSource)
        self.externalConnected = externalConnected
        let readings = Self.mergingCopies(sensors)

        var temperatures: [ExpHIDSensors.Reading] = []
        var temperatureWarnings: [String] = []
        for reading in readings {
            guard reading.kind == .temperature else { continue }
            guard ExpHIDSensors.plausibleCelsius.contains(reading.value) else {
                temperatureWarnings.append(Self.temperatureWarning(for: reading, reason: "outside the plausible Celsius range"))
                continue
            }
            if let reason = Self.derivedTemperatureRejectionReason(for: reading,
                                                                    allSensors: readings,
                                                                    externalConnected: externalConnected) {
                temperatureWarnings.append(Self.temperatureWarning(for: reading, reason: reason))
                continue
            }
            temperatures.append(reading)
        }
        self.temperatures = temperatures
        self.temperatureWarnings = temperatureWarnings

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

        registryTemperature = Self.int("Temperature", in: registry)
            .map { Double($0) / 100 }
            .flatMap { ExpHIDSensors.plausibleCelsius.contains($0) ? $0 : nil }
    }

    var batteryTemperature: Double? {
        registryTemperature ?? Self.median(batteryTemperatureReadings.map { $0.value })
    }
    var chargerTemperature: Double? { zoneHottest[.charger]?.value }

    /// 某区最热的实时传感器（给读数标注来源用）。
    func hottestSensor(in zone: ExpThermalZone) -> ExpHIDSensors.Reading? { zoneHottest[zone] }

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

    /// 充电芯片 die 传感器名字里的轨号："Charger TQ0d" 里的 "0"。
    private static func chargeDieRail(in lowercasedName: String) -> Substring? {
        guard let prefix = lowercasedName.range(of: "tq") else { return nil }
        let tail = lowercasedName[prefix.upperBound...]
        let digits = tail.prefix(while: { $0.isNumber })
        let rest = tail.dropFirst(digits.count)
        guard !digits.isEmpty, rest.first == "d", !(rest.dropFirst().first?.isLetter ?? false) else { return nil }
        return digits
    }

    /// 哨兵温度值过滤（移植自上游 derivedTemperatureRejectionReason）：
    /// 恰好 0.0（未上电传感器）、tdev 极低温、充电芯片 die 高得离谱
    /// 且无对应结温佐证。被排除的读数在页面上以警告形式列出。
    private static func derivedTemperatureRejectionReason(
        for reading: ExpHIDSensors.Reading,
        allSensors: [ExpHIDSensors.Reading],
        externalConnected: Bool
    ) -> String? {
        if reading.value == 0 {
            return "exactly 0.0 °C, which is what an unpowered sensor reports"
        }
        let name = reading.name.lowercased()
        if name.contains("tdev"), reading.value < -10 {
            return "below the plausible temperature of a powered die"
        }
        guard let rail = Self.chargeDieRail(in: name), reading.value > 85 else { return nil }
        let junction = allSensors.first {
            $0.kind == .temperature
                && $0.name.localizedCaseInsensitiveContains("tq\(rail)j")
                && ExpHIDSensors.plausibleCelsius.contains($0.value)
        }?.value
        guard externalConnected, let junction, junction >= 60 else {
            return "high charge-IC die value without a matching live junction reading"
        }
        return nil
    }

    private static func temperatureWarning(for reading: ExpHIDSensors.Reading, reason: String) -> String {
        "[\(reading.index)] \(reading.name) = \(reading.formatted) — excluded from derived temperatures: \(reason)"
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

}

// MARK: - 系统发热状态文案（移植自 MiniWatts ThermalMonitor，中文取自上游本地化）

extension ProcessInfo.ThermalState {
    var expTitle: String {
        switch self {
        case .nominal: return "正常"
        case .fair: return "轻度发热"
        case .serious: return "严重发热"
        case .critical: return "严重过热"
        @unknown default: return "未知"
        }
    }

    var expChargingEffect: String {
        switch self {
        case .nominal: return "系统没有升高的热压力。"
        case .fair: return "设备正在升温，iOS 可能降低性能或充电电流。"
        case .serious: return "系统热压力较高，iOS 可能限制充电电流和处理器频率。"
        case .critical: return "系统热压力达到临界值，iOS 可能暂停充电，直到设备冷却。"
        @unknown default: return "无法识别的系统发热状态。"
        }
    }

    var expSymbol: String {
        switch self {
        case .nominal: return "checkmark.circle"
        case .fair: return "thermometer.medium"
        case .serious: return "thermometer.high"
        case .critical: return "exclamationmark.triangle.fill"
        @unknown default: return "questionmark.circle"
        }
    }

    /// 系统已在主动限制功率。
    var expIsThrottling: Bool {
        self == .serious || self == .critical
    }

    /// 0…1，严重程度进度条用。
    var expSeverity: Double {
        switch self {
        case .nominal: return 0.15
        case .fair: return 0.45
        case .serious: return 0.75
        case .critical: return 1.0
        @unknown default: return 0
        }
    }
}

// MARK: - 监控器：每秒刷新一次（移植自 MiniWatts PowerMonitor 的发热部分）

nonisolated struct ExpLiveSample: Identifiable, Hashable {
    let date: Date
    let hottestTemperature: Double?
    var id: Date { date }
}

@MainActor
final class ExpThermalMonitor: ObservableObject {
    /// 全 App 只建一个：沙盒进程只能创建一个 IOHIDEventSystemClient，
    /// 且热状态持续时间/趋势采样在切走 Tab 后回来还能延续。
    static let shared = ExpThermalMonitor()

    @Published private(set) var snapshot = ExpThermalSnapshot()
    @Published private(set) var live: [ExpLiveSample] = []
    @Published private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    /// 进入当前热状态的时刻，界面显示已持续多久。
    @Published private(set) var thermalStateSince: Date = .now

    let unit = ExpTemperatureUnit.regional

    private let ioKit = ExpIOKitBattery()
    private let hid = ExpHIDSensors()
    private var timer: Timer?
    private var tickCount = 0

    /// 最近 3 分钟（每秒一个样本）。
    private static let liveWindow = 180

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
    }

    private func tick() {
        tickCount += 1
        // 充电器相关传感器插电后才出现；每 5 秒重扫一次（枚举很便宜）。
        if tickCount % 5 == 0 { hid?.rescan() }
        let now = Date()
        let snap = ExpThermalSnapshot(date: now,
                                      registry: ioKit?.readRegistryProperties() ?? [:],
                                      powerSource: ioKit?.readPowerSources().first,
                                      sensors: hid?.read() ?? [])
        snapshot = snap
        live.append(ExpLiveSample(date: snap.date,
                                  hottestTemperature: snap.hottestSensor?.value))
        if live.count > Self.liveWindow {
            live.removeFirst(live.count - Self.liveWindow)
        }
        let current = ProcessInfo.processInfo.thermalState
        if current != thermalState {
            thermalState = current
            thermalStateSince = now
        }
    }
}

// MARK: - 配色与排版（移植自 MiniWatts Theme）

nonisolated extension Color {
    static func expMW(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { traits in
            UIColor(expHex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    static let expCanvas = Color.expMW(0xEEF1F6, 0x06070A)
    static let expCanvasTop = Color.expMW(0xF7F9FC, 0x0C1018)
    static let expCard = Color.expMW(0xFFFFFF, 0x14171F)
    static let expCardStroke = Color.expMW(0x0A0A0A, 0xFFFFFF).opacity(0.08)
    static let expGrid = Color.expMW(0x2B3A55, 0x6C8CC7).opacity(0.10)

    static let expAccent = Color.expMW(0x0086B3, 0x35DFFF)
    static let expBattery = Color.expMW(0x0E9B57, 0x3FE08C)
    static let expLoss = Color.expMW(0xB86A00, 0xFFB443)
    static let expDanger = Color.expMW(0xC5342B, 0xFF6058)
    static let expMuted = Color.expMW(0x60687A, 0x8C93A6)

    // 温度色标五档做成常量：每次现造动态 UIColor 会让 SwiftUI 的相等
    // 判断失效，背景辉光动画每秒重启（上游注释说明的坑）。
    private static let expTemperatureSteps = (
        cold: Color.expMW(0x2C7BE5, 0x4DA3FF),
        cool: Color.expMW(0x0E9B57, 0x3FE08C),
        warm: Color.expMW(0xB08900, 0xF2D14B),
        hot: Color.expMW(0xB86A00, 0xFFA340),
        veryHot: Color.expMW(0xC5342B, 0xFF6058)
    )

    /// 温度色标：28 °C 以下蓝色，44 °C 以上红色。
    static func expTemperature(_ celsius: Double) -> Color {
        switch celsius {
        case ..<28: return expTemperatureSteps.cold
        case ..<34: return expTemperatureSteps.cool
        case ..<39: return expTemperatureSteps.warm
        case ..<44: return expTemperatureSteps.hot
        default: return expTemperatureSteps.veryHot
        }
    }
}

nonisolated extension UIColor {
    convenience init(expHex hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

nonisolated enum ExpMWTheme {
    static let cardRadius: CGFloat = 18
    static let cardPadding: CGFloat = 16

    static func gradient(_ color: Color) -> LinearGradient {
        LinearGradient(colors: [color.opacity(0.55), color],
                       startPoint: .topLeading,
                       endPoint: .bottomTrailing)
    }
}

extension View {
    /// 卡片标题的小号大写标签。
    func expCaption() -> some View {
        font(.system(size: 11, weight: .semibold, design: .rounded))
            .textCase(.uppercase)
            .tracking(0.9)
            .foregroundStyle(Color.expMuted)
    }

    /// 大号等宽数字读数，每秒刷新不抖动、不滚动。
    func expReadout(size: CGFloat, weight: Font.Weight = .semibold) -> some View {
        font(.system(size: size, weight: weight, design: .rounded))
            .monospacedDigit()
            .contentTransition(.identity)
    }

    func expMono(size: CGFloat = 13, weight: Font.Weight = .regular) -> some View {
        font(.system(size: size, weight: weight, design: .monospaced))
    }
}

// MARK: - 背景与卡片（移植自 MiniWatts Backdrop / Panel 等）

/// 页面背景：冷色渐变 + 淡测量网格 + 一团柔光。
struct ExpBackdrop: View {
    var glow: Color = .expAccent

    private let spacing: CGFloat = 28

    var body: some View {
        ZStack {
            LinearGradient(colors: [.expCanvasTop, .expCanvas],
                           startPoint: .top,
                           endPoint: .bottom)

            Canvas { context, size in
                var path = Path()
                var x: CGFloat = 0
                while x <= size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += spacing
                }
                var y: CGFloat = 0
                while y <= size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += spacing
                }
                context.stroke(path, with: .color(.expGrid), lineWidth: 0.5)
            }
            .drawingGroup()

            RadialGradient(colors: [glow.opacity(0.22), .clear],
                           center: .init(x: 0.5, y: 0.18),
                           startRadius: 0,
                           endRadius: 420)
                .blendMode(.plusLighter)
                .animation(.easeInOut(duration: 0.8), value: glow)
        }
        .ignoresSafeArea()
    }
}

/// 带标题的卡片，本页所有内容都在里面。
struct ExpPanel<Content: View>: View {
    var title: String?
    var systemImage: String?
    var trailing: Text?
    @ViewBuilder var content: () -> Content

    init(_ title: String? = nil,
         systemImage: String? = nil,
         trailing: Text? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || trailing != nil {
                HStack(spacing: 6) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.expMuted)
                    }
                    if let title {
                        Text(title).expCaption()
                    }
                    Spacer(minLength: 8)
                    if let trailing {
                        trailing
                            .expMono(size: 11)
                            .foregroundStyle(Color.expMuted)
                    }
                }
            }
            content()
        }
        .padding(ExpMWTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ExpMWTheme.cardRadius, style: .continuous)
                .fill(Color.expCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ExpMWTheme.cardRadius, style: .continuous)
                .strokeBorder(Color.expCardStroke, lineWidth: 1)
        )
    }
}

/// 标题、数字、单位——卡片里的基本读数块。
struct ExpMetric: View {
    let caption: String
    let value: String
    var unit: String?
    var tint: Color = .primary
    var footnote: Text?
    var size: CGFloat = 24

    private var isPlaceholder: Bool { value == "—" }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(caption).expCaption()
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .expReadout(size: isPlaceholder ? size * 0.7 : size)
                    .foregroundStyle(isPlaceholder ? Color.expMuted.opacity(0.55) : tint)
                if let unit {
                    Text(unit)
                        .font(.system(size: size * 0.48, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.expMuted)
                }
            }
            if let footnote {
                footnote
                    .font(.caption2)
                    .foregroundStyle(Color.expMuted)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 带标签的横向温度条（传感器分组列表用）。
struct ExpBarRow: View {
    let title: Text
    let detail: String
    /// 0…1
    let fraction: Double
    let tint: Color
    var subtitle: Text?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    title
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if let subtitle {
                        subtitle
                            .expMono(size: 10)
                            .foregroundStyle(Color.expMuted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(detail)
                    .expReadout(size: 14, weight: .semibold)
                    .foregroundStyle(tint)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.expMuted.opacity(0.15))
                    Capsule()
                        .fill(ExpMWTheme.gradient(tint))
                        .frame(width: max(3, geometry.size.width * min(max(fraction, 0), 1)))
                }
            }
            .frame(height: 5)
        }
    }
}

/// 探针确实没数据时的说明行。
struct ExpEmptyNote: View {
    let text: String
    var systemImage: String = "info.circle"

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.expMuted)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Color.expMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 热力图（移植自 MiniWatts DeviceHeatMap）

struct ExpDeviceHeatMap: View {
    /// 每区一个读数，摄氏度。
    let readings: [(zone: ExpThermalZone, celsius: Double)]
    var form: ExpDeviceForm = .current
    var unit: ExpTemperatureUnit = .celsius
    var height: CGFloat = 250

    private var width: CGFloat {
        switch form {
        case .phone: return height * 0.49
        case .tablet: return height * 0.71
        case .duo: return height * 0.92
        }
    }
    private var cornerRadius: CGFloat {
        switch form {
        case .phone: return width * 0.16
        case .tablet: return width * 0.075
        case .duo: return width * 0.10
        }
    }
    private var glowDiameter: CGFloat {
        switch form {
        case .phone: return width * 0.85
        case .tablet: return width * 0.6
        case .duo: return width * 0.6
        }
    }

    var body: some View {
        ZStack {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

            shape
                .fill(Color.expMuted.opacity(0.08))
                .overlay(shape.strokeBorder(Color.expCardStroke, lineWidth: 1))

            if form == .tablet {
                RoundedRectangle(cornerRadius: cornerRadius * 0.6, style: .continuous)
                    .strokeBorder(Color.expCardStroke.opacity(0.8), lineWidth: 0.5)
                    .padding(width * 0.045)
            }

            // 热晕，裁在机身轮廓内。
            ZStack {
                ForEach(readings, id: \.zone) { reading in
                    ForEach(Array(reading.zone.glowPositions(on: form).enumerated()), id: \.offset) { _, point in
                        Circle()
                            .fill(
                                RadialGradient(colors: [Color.expTemperature(reading.celsius).opacity(0.85), .clear],
                                               center: .center,
                                               startRadius: 0,
                                               endRadius: glowDiameter / 2)
                            )
                            .frame(width: glowDiameter, height: glowDiameter)
                            .position(x: width * point.x, y: height * point.y)
                    }
                }
            }
            .frame(width: width, height: height)
            .blur(radius: 14)
            .blendMode(.plusLighter)
            .clipShape(shape)

            // 传感器标记。
            ZStack {
                ForEach(readings, id: \.zone) { reading in
                    let point = reading.zone.position(on: form)
                    VStack(spacing: 2) {
                        Image(systemName: reading.zone.symbol)
                            .font(.system(size: 9, weight: .bold))
                        Text(verbatim: unit.number(reading.celsius, decimals: 0) + "°")
                            .expMono(size: 9, weight: .semibold)
                    }
                    .foregroundStyle(Color.expTemperature(reading.celsius))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.expCard.opacity(0.82)))
                    .overlay(Capsule().strokeBorder(Color.expTemperature(reading.celsius).opacity(0.5), lineWidth: 0.5))
                    .position(x: width * point.x, y: height * point.y)
                }
            }
            .frame(width: width, height: height)

            landmarks
        }
        .frame(width: width, height: height)
        .clipped()
    }

    @ViewBuilder
    private var landmarks: some View {
        switch form {
        case .phone:
            // 灵动岛。
            Capsule()
                .fill(Color.expCanvas)
                .frame(width: width * 0.3, height: height * 0.035)
                .position(x: width / 2, y: height * 0.055)
        case .tablet:
            Circle()
                .fill(Color.expMuted.opacity(0.45))
                .frame(width: 4, height: 4)
                .position(x: width / 2, y: width * 0.0225)
            Capsule()
                .fill(Color.expMuted.opacity(0.45))
                .frame(width: width * 0.1, height: 3)
                .position(x: width / 2, y: height - width * 0.0225)
        case .duo:
            Rectangle()
                .fill(Color.expCardStroke.opacity(0.55))
                .frame(width: 1, height: height * 0.88)
                .position(x: width / 2, y: height / 2)
            Capsule()
                .fill(Color.expCanvas)
                .frame(width: width * 0.2, height: height * 0.028)
                .position(x: width / 2, y: height * 0.05)
        }
    }
}

/// 热力图的色标。
struct ExpTemperatureScale: View {
    var unit: ExpTemperatureUnit = .celsius

    var body: some View {
        HStack(spacing: 6) {
            ForEach([25.0, 31.0, 36.0, 41.0, 46.0], id: \.self) { celsius in
                HStack(spacing: 3) {
                    Circle()
                        .fill(Color.expTemperature(celsius))
                        .frame(width: 6, height: 6)
                    Text(verbatim: unit.number(celsius, decimals: 0) + (celsius >= 46 ? "+" : ""))
                        .expMono(size: 9)
                        .foregroundStyle(Color.expMuted)
                }
            }
            Text(verbatim: unit.symbol).expMono(size: 9).foregroundStyle(Color.expMuted)
        }
    }
}

// MARK: - 最高温趋势图（移植自 MiniWatts LiveTemperatureChart）

struct ExpLiveTemperatureChart: View {
    let samples: [ExpLiveSample]
    var unit: ExpTemperatureUnit = .celsius
    var height: CGFloat = 110

    private var points: [ExpLiveSample] {
        samples.filter { ($0.hottestTemperature ?? .nan).isFinite }
    }

    private var domain: ClosedRange<Double> {
        let values = points.compactMap { $0.hottestTemperature }.map { unit.value(fromCelsius: $0) }
        guard let low = values.min(), let high = values.max(), low.isFinite, high.isFinite else {
            return unit.value(fromCelsius: 20)...unit.value(fromCelsius: 50)
        }
        let padding = max((high - low) * 0.3, 1.5)
        return (low - padding)...(high + padding)
    }

    var body: some View {
        Chart(points) { sample in
            AreaMark(x: .value("Time", sample.date),
                     y: .value("Temperature", unit.value(fromCelsius: sample.hottestTemperature ?? 0)))
                .foregroundStyle(LinearGradient(colors: [Color.expLoss.opacity(0.35), Color.expLoss.opacity(0.02)],
                                                startPoint: .top,
                                                endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Time", sample.date),
                     y: .value("Temperature", unit.value(fromCelsius: sample.hottestTemperature ?? 0)))
                .foregroundStyle(Color.expLoss)
                .lineStyle(StrokeStyle(lineWidth: 2))
                .interpolationMethod(.monotone)
        }
        .chartYScale(domain: domain)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.expGrid)
                AxisValueLabel {
                    if let degrees = value.as(Double.self) {
                        Text(verbatim: String(format: "%.0f°", degrees)).expMono(size: 9).foregroundStyle(Color.expMuted)
                    }
                }
            }
        }
        .frame(height: height)
        .clipped()
    }
}

// MARK: - 发热页（移植自 MiniWatts ThermalView；SoC 分组按需求改为可收起）

struct ExperimentalView: View {
    @StateObject private var monitor = ExpThermalMonitor.shared
    /// SoC 与电池分组默认只展示最高温 2 个，其余收进「展示更多」（用户补充要求）。
    @State private var expandedZones: Set<ExpThermalZone> = []

    private var snapshot: ExpThermalSnapshot { monitor.snapshot }
    private var unit: ExpTemperatureUnit { monitor.unit }
    private let form = ExpDeviceForm.current

    /// 每区一个读数供热力图绘制：最热的实时读数，电池用中位数。
    private var zoneReadings: [(zone: ExpThermalZone, celsius: Double)] {
        snapshot.temperaturesByZone.compactMap { group in
            group.representative.map { (group.zone, $0) }
        }
    }

    private var glowColor: Color {
        snapshot.hottestSensor.map { Color.expTemperature($0.value) } ?? .expAccent
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ExpBackdrop(glow: glowColor)
                ScrollView {
                    LazyVStack(spacing: 14) {
                        statePanel
                        if snapshot.temperatures.isEmpty {
                            ExpPanel("传感器", systemImage: "sensor") {
                                ExpEmptyNote(text: snapshot.temperatureWarnings.isEmpty
                                             ? "未发现温度传感器。模拟器不提供温度传感器；在真机上，应用读取 HID 服务列表后即可显示。"
                                             : "温度传感器有响应，但所有数值都被排除在推算读数之外。详见下方的过滤说明。",
                                             systemImage: "exclamationmark.triangle")
                            }
                            if !snapshot.temperatureWarnings.isEmpty {
                                temperatureWarningsPanel
                            }
                        } else {
                            mapPanel
                            trendPanel
                            if !snapshot.temperatureWarnings.isEmpty {
                                temperatureWarningsPanel
                            }
                            ForEach(snapshot.temperaturesByZone) { group in
                                zonePanel(group)
                            }
                            modelNote
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("发热")
            .navigationBarTitleDisplayMode(.large)
        }
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    @ViewBuilder
    private var modelNote: some View {
        switch form {
        case .phone:
            ExpEmptyNote(text: "传感器的名称和换算方式因 iPhone 机型而异，这个版本是在 iPhone Air 上验证的。不可能的读数不参与推算出的温度；只是错、却还说得过去的读数拦不住——如果这里有哪个数字在你的机型上看着不对，很可能就是不对。",
                         systemImage: "exclamationmark.circle")
                .padding(.horizontal, 4)
        case .tablet:
            ExpEmptyNote(text: "传感器的名称和换算方式因机型而异，iPad 与 iPhone 的差别尤其大。这个版本是在 iPhone Air 上验证的，对 iPad 的了解只来自一台 iPad Pro 的传感器列表。不可能的读数不参与推算出的温度；只是错、却还说得过去的读数拦不住——如果这里有哪个数字在你的 iPad 上看着不对，很可能就是不对。",
                         systemImage: "exclamationmark.circle")
                .padding(.horizontal, 4)
        case .duo:
            ExpEmptyNote(text: "这个版本还没有在 iPhone Duo 上验证过。轮廓是折叠屏的形状，但传感器标记沿用近年 iPhone 的布局——Duo 真实的内部结构没有公开。不可能的读数不参与推算出的温度；只是错、却还说得过去的读数拦不住——如果这里有哪个数字看着不对，很可能就是不对。",
                         systemImage: "exclamationmark.circle")
                .padding(.horizontal, 4)
        }
    }

    // MARK: 系统发热状态

    private var statePanel: some View {
        ExpPanel("系统发热状态", systemImage: "cpu",
                 trailing: Text(verbatim: ExpFormatting.duration(Date.now.timeIntervalSince(monitor.thermalStateSince)))) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: monitor.thermalState.expSymbol)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(stateTint)
                        .frame(width: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(monitor.thermalState.expTitle)
                            .expReadout(size: 24)
                            .foregroundStyle(stateTint)
                        Text(monitor.thermalState.expChargingEffect)
                            .font(.caption)
                            .foregroundStyle(Color.expMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                severityMeter
                if snapshot.externalConnected, monitor.thermalState.expIsThrottling {
                    Text("当前充电功率低于适配器额定值是正常的：系统热压力可能正在限制电流。")
                        .font(.caption2)
                        .foregroundStyle(Color.expDanger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var stateTint: Color {
        switch monitor.thermalState {
        case .nominal: return .expBattery
        case .fair: return .expLoss
        default: return .expDanger
        }
    }

    private var severityMeter: some View {
        VStack(spacing: 5) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.expMuted.opacity(0.15))
                    Capsule()
                        .fill(LinearGradient(colors: [.expBattery, .expLoss, .expDanger],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: geometry.size.width * monitor.thermalState.expSeverity)
                }
            }
            .frame(height: 6)
            HStack {
                ForEach([ProcessInfo.ThermalState.nominal, .fair, .serious, .critical],
                        id: \.rawValue) { state in
                    Text(state.expTitle)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(state == monitor.thermalState ? stateTint : Color.expMuted)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.4), value: monitor.thermalState)
    }

    // MARK: 热力图

    private var mapPanel: some View {
        ExpPanel("热力图 · 示意图", systemImage: form == .tablet ? "ipad" : "iphone.gen3",
                 trailing: Text(verbatim: "\(snapshot.temperatures.count) 个传感器")) {
            VStack(spacing: 12) {
                ExpDeviceHeatMap(readings: zoneReadings,
                                 form: form,
                                 unit: unit,
                                 height: form == .phone ? 250 : 320)
                    .frame(maxWidth: .infinity)
                ExpTemperatureScale(unit: unit)
                if let hottest = snapshot.hottestSensor {
                    HStack(alignment: .top, spacing: 10) {
                        ExpMetric(caption: "最高温度",
                                  value: unit.number(hottest.value),
                                  unit: unit.symbol,
                                  tint: .expTemperature(hottest.value),
                                  footnote: sensorSource(hottest),
                                  size: 22)
                        ExpMetric(caption: "电池",
                                  value: snapshot.batteryTemperature.map { unit.number($0) } ?? "—",
                                  unit: unit.symbol,
                                  tint: snapshot.batteryTemperature.map { Color.expTemperature($0) } ?? .primary,
                                  footnote: batteryTemperatureSource,
                                  size: 22)
                        ExpMetric(caption: "充电芯片",
                                  value: snapshot.chargerTemperature.map { unit.number($0) } ?? "—",
                                  unit: unit.symbol,
                                  tint: snapshot.chargerTemperature.map { Color.expTemperature($0) } ?? .primary,
                                  footnote: snapshot.hottestSensor(in: .charger).map(sensorSource),
                                  size: 22)
                    }
                }
                mapCaption
                    .font(.caption2)
                    .foregroundStyle(Color.expMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var mapCaption: Text {
        switch form {
        case .phone:
            Text("温度数据为实际测量值，但位置并非如此。iOS 仅报告传感器名称和数值，完全不包含坐标信息，因此各发热区域均按近年 iPhone 的常见布局绘制在固定位置 —— 主板位于上方摄像头后部，电池位于中部，充电芯片位于接口旁。不同机型的实际内部布局存在差异。请将此图作为下方列表的图例参考，而非手机内部的真实地图。")
        case .tablet:
            Text("温度数据为实际测量值，但位置并非如此。iOS 仅报告传感器名称和数值，完全不包含坐标信息，因此各发热区域均按 iPad Pro 11 英寸的布局绘制在固定位置 —— 主板位于中间、夹在两块电芯之间，充电芯片位于 USB-C 接口旁。其他 iPad 的内部结构不同。请将此图作为传感器列表的图例参考，而非 iPad 内部的真实地图。")
        case .duo:
            Text("温度数据为实际测量值，但位置并非如此。iOS 仅报告传感器名称和数值，完全不包含坐标信息。轮廓是 Duo 折叠屏的形状，但标记沿用近年 iPhone 的布局 —— Duo 真实的内部布局没有公开。请将此图作为下方列表的图例参考，而非手机内部的真实地图。")
        }
    }

    private var trendPanel: some View {
        ExpPanel("最高温传感器（最近 3 分钟）", systemImage: "chart.line.uptrend.xyaxis") {
            ExpLiveTemperatureChart(samples: monitor.live, unit: unit)
        }
    }

    private var temperatureWarningsPanel: some View {
        ExpPanel("未计入推算温度的读数", systemImage: "exclamationmark.triangle") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(snapshot.temperatureWarnings, id: \.self) { warning in
                    Text(verbatim: warning)
                        .expMono(size: 11)
                        .foregroundStyle(Color.expMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 电池温度的来源标注：注册表，或多个电池传感器的中位数。
    private var batteryTemperatureSource: Text? {
        if snapshot.registryTemperature != nil { return Text(verbatim: "IOPMPowerSource") }
        if snapshot.batteryTemperatureReadings.count > 1 {
            return Text(verbatim: "median of \(snapshot.batteryTemperatureReadings.count) battery sensors")
        }
        return snapshot.hottestSensor(in: .battery).map(sensorSource)
    }

    // MARK: 传感器分组

    private func sensorSource(_ reading: ExpHIDSensors.Reading) -> Text {
        Text(verbatim: reading.key.isEmpty
             ? "\(reading.name) · #\(reading.index)"
             : "\(reading.name) · \(reading.key) · #\(reading.index)")
    }

    private func sensorLabels(_ reading: ExpHIDSensors.Reading) -> (title: Text, subtitle: Text?) {
        let source = sensorSource(reading)
        guard let label = ExpSensorCatalog.label(for: reading.name) else {
            return (Text(verbatim: reading.name), source)
        }
        return (Text(label), source)
    }

    private func zoneRows(_ group: ExpZoneTemperatures,
                          limit: Int? = nil) -> some View {
        // readings 已按实时温度降序（校准常数排在实时读数之后），
        // 取前 limit 个即最高温的几个。
        let rows = limit.map { Array(group.readings.prefix($0)) } ?? group.readings
        return VStack(spacing: 10) {
            ForEach(rows) { reading in
                let labels = sensorLabels(reading)
                ExpBarRow(title: labels.title,
                          detail: unit.reading(reading.value),
                          fraction: (reading.value - 20) / 30,
                          tint: .expTemperature(reading.value),
                          subtitle: labels.subtitle)
            }
        }
    }

    @ViewBuilder
    private func zonePanel(_ group: ExpZoneTemperatures) -> some View {
        if group.zone == .soc || group.zone == .battery {
            // SoC 与电池分组：默认只展示最高温 2 个，其余收进「展示更多」，
            // 点开展示全部，可再收起。
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: group.zone.symbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.expMuted)
                    Text(group.zone.title).expCaption()
                    Spacer(minLength: 8)
                    if let representative = group.representative {
                        Text(verbatim: unit.reading(representative))
                            .expMono(size: 11)
                            .foregroundStyle(Color.expMuted)
                    }
                }
                zoneRows(group, limit: expandedZones.contains(group.zone) ? nil : 2)
                if group.readings.count > 2 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            if expandedZones.contains(group.zone) { expandedZones.remove(group.zone) }
                            else { expandedZones.insert(group.zone) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(expandedZones.contains(group.zone) ? "收起" : "展示更多（还有 \(group.readings.count - 2) 个）")
                                .font(.system(size: 12, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .rotationEffect(.degrees(expandedZones.contains(group.zone) ? 180 : 0))
                        }
                        .foregroundStyle(Color.expAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(ExpMWTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ExpMWTheme.cardRadius, style: .continuous)
                    .fill(Color.expCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ExpMWTheme.cardRadius, style: .continuous)
                    .strokeBorder(Color.expCardStroke, lineWidth: 1)
            )
        } else {
            ExpPanel(group.zone.title, systemImage: group.zone.symbol,
                     trailing: group.representative.map { Text(verbatim: unit.reading($0)) }) {
                zoneRows(group)
            }
        }
    }
}
