import Foundation
import ActivityKit
import CoreBluetooth
import CryptoKit
import Combine
import UIKit

struct PowerSample: Identifiable {
    let id = UUID()
    let date: Date
    let total: Double
    let ports: [Double]
    var volts: [Double] = [0, 0, 0]
    var amps: [Double] = [0, 0, 0]
}

struct PortState: Identifiable {
    let id: Int
    var watts: Double = 0; var volts: Double = 0; var amps: Double = 0
    var enabled: Bool = true; var cableCode: UInt8 = 3; var chargeCode: UInt8 = 0
    var countdownSec: Int = 0
    /// 是否插了线缆：线缆码非「无线缆」，或已有电压/功率输出
    var plugged: Bool { cableCode != 3 || volts > 0.5 || watts > 0.05 }
    var cableText: String { ["3A·60W Max","5A·100W Max","EPR·240W Max","未检测到数据线"][min(Int(cableCode),3)] }
    /// AC/AD/AE byte11 充电协议码（对照 Charker ChargingProfile）：6=小米澎湃秒充
    var chargeText: String {
        switch chargeCode {
        case 0: return volts > 5.5 ? "USB PD" : (plugged ? "5V 基础" : "—")
        case 1: return "Apple PD"
        case 2: return "Samsung Fast"
        case 3: return "Samsung Super Fast"
        case 5: return "华为 SCP"
        case 6: return "小米澎湃秒充"
        default: return String(format: "协议 0x%02X", chargeCode)
        }
    }
}

@MainActor
final class BLEManager: NSObject, ObservableObject {
    @Published var status = "未连接"
    @Published var devices: [CBPeripheral] = []
    @Published var connected = false
    @Published var authenticated = false
    @Published var ports: [PortState] = (1...3).map { PortState(id: $0) }
    @Published var totalWatts: Double = 0
    /// 实时功率曲线采样（约 2 秒一帧，保留最近 90 点）
    @Published var powerHistory: [PowerSample] = []
    @Published var modeAA: Int? = nil
    @Published var deviceCustomWatts: [Int]? = nil
    /// 模式页选中项：0 智能 / 1 双笔电 / 2 C1端口优先 / 3 自定义；nil 未知
    @Published var selectedMode: Int? = nil
    @Published var modePending = false
    @Published var modeStatus = ""
    private var pendingModeExpectAA: [Int] = []
    private var pollTick = 0
    @Published var brightness: Double = 100
    @Published var protocolMasks: [UInt16] = [0x7F, 0x7F, 0x7F]
    /// 协议管理草稿：开关只改草稿，点保存才真下发 0x021D
    @Published var draftProtocolMasks: [UInt16] = [0x7F, 0x7F, 0x7F]
    @Published var protocolStatus = ""
    @Published var screensaverStatus = ""
    @Published var screensaverUploading = false
    private var lastSelectAt = Date.distantPast
    @Published var screensaverEnabled = false
    /// 屏保开关下发后的期望状态与保护截止时间：轮询 E1 在此期间不刷回开关
    private var screensaverExpect: Bool? = nil
    private var screensaverGuardUntil: Date = .distantPast
    /// 充电器序列号（广播名 ASHDJW…），云端屏保图库按 sn 查询
    @Published var currentScreensaverId: Int = UserDefaults.standard.integer(forKey: "selected_screensaver_id")
    @Published var chargerSerial: String = UserDefaults.standard.string(forKey: "charger_serial") ?? ""
    private var screensaverPictureId: Int { UserDefaults.standard.integer(forKey: "screensaver_id") }
    private var screensaverHash: UInt32 { UInt32(UserDefaults.standard.integer(forKey: "screensaver_hash")) }
    static let protocolNames = ["UFCS", "SCP", "PD 12V", "5-11V PPS", "5-16V PPS", "4.5-21V PPS", "小米澎湃秒充"]
    @Published var log: [String] = []
    @Published var userId: String = UserDefaults.standard.string(forKey: "user_id") ?? ""

    private var central: CBCentralManager?
    @Published var scanning = false
    private var handshakeStarted = false
    private var pendingReconnect = false
    private var pendingScan = false
    @Published var connecting = false
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var notifyReady = false
    private var pendingServices = 0
    private var suppressDisconnectStatus = false
    private var crypto = SessionCrypto.initial
    private var privateKey: P256.KeyAgreement.PrivateKey?
    private var handshakeStep = 0
    // 0x0003 能力响应里设备给的协商参数，0x0005 必须原样回填
    private var negotiatedMTU: UInt16 = 0x0129
    private var authMethod: UInt8 = 0x44
    private var encryptionMethod: UInt8 = 0x02
    private var pollTimer: Timer?
    private var lastTelemetryAt = Date.distantPast
    private var pollSuspendedUntil: Date = .distantPast
    private var ackStatus: [UInt16: UInt8] = [:]
    private var ackTime: [UInt16: Date] = [:]
    private var modeGeneration = 0
    private var loggedStateTags = false
    private var selectGeneration = 0
    private var pendingSelect: (id: Int, hash: UInt32, url: String?, retried: Bool)? = nil
    private var connectTimer: Timer?

    override init() {
        super.init()
        // queue: nil = 主队列，delegate 回调都在主线程
        central = CBCentralManager(delegate: self, queue: nil)
        // 灵动岛只能在前台创建：后台蓝牙自动连上时 request 会失败，
        // 回到前台立刻补一次，免得一直上不了岛。
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self, self.connected else { return }
            self.updateLiveActivity(total: self.totalWatts)
        }
        if userId.isEmpty { userId = KeychainStore.load("user_id") ?? "" }
    }

    /// 登录成功后用真实身份重新握手（原版行为）
    func applyLogin(userId newId: String) {
        userId = newId
        UserDefaults.standard.set(newId, forKey: "user_id")
        if connected || connecting {
            pendingReconnect = true
            disconnect()
        }
    }
    func applyLogout() {
        userId = ""
        UserDefaults.standard.removeObject(forKey: "user_id")
        authenticated = false
        // 退出登录要真正断开蓝牙：不断开的话充电器还占着连接、不再广播，
        // 之后点扫描什么都扫不到。
        if connected || connecting { disconnect() }
    }

    private static let logTime: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
    func logLine(_ s: String) { log.insert("[\(Self.logTime.string(from: Date()))] \(s)", at: 0); if log.count > 300 { log.removeLast() } }

    func scan() {
        guard let central else { status = "蓝牙未就绪"; return }
        // 还连着/正在连时充电器不广播，直接扫必然扫不到：
        // 先断开，断开回调里再真正开始扫描。
        if connected || connecting {
            pendingScan = true
            status = "正在断开后重新扫描…"; logLine("扫描前先断开当前连接")
            disconnect()
            return
        }
        switch central.state {
        case .poweredOn:
            devices = []; scanning = true; status = "扫描中…"; logLine("开始扫描")
            central.scanForPeripherals(withServices: [CBUUID(string: AnkerProtocol.advUUID),
                                                      CBUUID(string: AnkerProtocol.serviceUUID)], options: nil)
        case .unauthorized:
            status = "缺少蓝牙权限，请在系统设置中开启"; logLine("扫描失败：缺少蓝牙权限")
        case .poweredOff:
            status = "蓝牙已关闭"; logLine("扫描失败：蓝牙已关闭")
        default:
            // 蓝牙状态还没就绪（unknown/resetting）：记住这次扫描，
            // 状态变 poweredOn 时自动补扫，不能点了没反应。
            pendingScan = true
            status = "蓝牙未就绪，稍候自动扫描…"; logLine("蓝牙未就绪，等待状态就绪后扫描")
        }
    }
    func stopScan() { central?.stopScan(); scanning = false }
    func connect(_ p: CBPeripheral) {
        guard let central, central.state == .poweredOn else { status = "蓝牙未开启"; return }
        guard !connecting, p.state == .disconnected else { return }
        resetConnectionState()
        suppressDisconnectStatus = false
        connecting = true
        peripheral = p; p.delegate = self; status = "正在连接充电器…"; logLine("开始连接 \(p.name ?? "充电器")")
        UserDefaults.standard.set(p.identifier.uuidString, forKey: "last_peripheral")
        if let n = p.name, n.hasPrefix("ASHD") { chargerSerial = n; UserDefaults.standard.set(n, forKey: "charger_serial") }
        stopScan(); central.connect(p)
        startConnectTimeout()
    }
    func connectLast() {
        guard let central, central.state == .poweredOn,
              let idStr = UserDefaults.standard.string(forKey: "last_peripheral"),
              let uuid = UUID(uuidString: idStr),
              let p = central.retrievePeripherals(withIdentifiers: [uuid]).first else {
            // 系统缓存里找不到上次设备时，自动扫描，扫到同一台立刻连
            if UserDefaults.standard.string(forKey: "last_peripheral") != nil {
                status = "正在查找上次的充电器…"; scan()
            } else {
                status = "没有可自连的充电器（尚未连接过），请扫描后连接"
            }
            return
        }
        connect(p)
    }
    var userDisconnected = false
    func disconnect() {
        userDisconnected = true
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        else { resetConnectionState() }
    }

    /// 连接/配对/握手任一步失败都走这里：清干净状态、断开、给出可重试的提示，
    /// 避免失败后 connecting 卡死、残留 writeChar 继续写已断开的设备。
    private func failConnection(_ message: String) {
        logLine("连接失败：\(message)")
        suppressDisconnectStatus = true
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        resetConnectionState()
        status = "连接失败：\(message)"
    }
    private func resetConnectionState() {
        connecting = false; connected = false; authenticated = false
        handshakeStarted = false; writeChar = nil; notifyChar = nil
        notifyReady = false; pendingServices = 0
        rxBuffer = Data(); privateKey = nil
        pollTimer?.invalidate(); pollTimer = nil
        connectTimer?.invalidate(); connectTimer = nil
        // 断开即清零：端口、曲线、屏保状态不残留旧数据
        ports = (1...3).map { PortState(id: $0) }
        powerHistory = []
        screensaverStatus = ""; screensaverUploading = false
        endLiveActivity()
    }
    private func startConnectTimeout() {
        connectTimer?.invalidate()
        connectTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.connected else { return }
                self.failConnection("超时，配对或握手未完成。请确认充电器已开机、退出官方 Anker App 后重试")
            }
        }
    }
    /// 配对/加密类错误（充电器拒绝匹配、未配对就读写加密特征等）
    private func isPairingError(_ error: Error?) -> Bool {
        guard let error else { return false }
        if let e = error as? CBATTError {
            return [.insufficientAuthentication, .insufficientEncryption,
                    .insufficientEncryptionKeySize, .insufficientAuthorization].contains(e.code)
        }
        if let e = error as? CBError {
            return [.peerRemovedPairingInformation, .encryptionTimedOut].contains(e.code)
        }
        return false
    }

    // MARK: sending
    func send(command: UInt16, tlvPayload: Data, encrypted: Bool = true) {
        guard let p = peripheral, p.state == .connected, let ch = writeChar,
              ch.properties.contains(.write) || ch.properties.contains(.writeWithoutResponse)
        else { return }
        var payload = tlvPayload; var cmd = command
        if encrypted {
            guard let ct = try? crypto.encrypt(tlvPayload) else { logLine("加密失败"); return }
            payload = ct; cmd |= 0x4000
        }
        let frame = AnkerProtocol.frame(command: cmd, payload: payload)
        if command != 0x0221 { // 上传分片不记日志，避免刷掉关键记录
            logLine(command == 0x0027 ? "→ 0x0027 账号认证（内容已隐藏）" : "→ \(String(format: "0x%04X", cmd)) \(frame.hexString)")
        }
        let type: CBCharacteristicWriteType = ch.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        // Split by MTU if needed
        let mtu = max(p.maximumWriteValueLength(for: type), 20)
        var offset = 0
        while offset < frame.count {
            let end = min(offset + mtu, frame.count)
            p.writeValue(frame.subdata(in: offset..<end), for: ch, type: type)
            offset = end
        }
    }

    // MARK: modern handshake (commands from APK Ls01/Lig1 + public reverse notes)
    private func startHandshake() {
        guard !handshakeStarted else { return } // 多个 service 回调只握手一次
        handshakeStarted = true
        crypto = .initial; handshakeStep = 0; authenticated = false
        negotiatedMTU = 0x0129; authMethod = 0x44; encryptionMethod = 0x02
        status = "加密会话握手中…"; logLine("握手开始 0x0001")
        // 0x0001 只带 A1 时间戳（对照 Charker 真机抓包阶梯）
        send(command: 0x0001, tlvPayload: AnkerProtocol.tlvTimestamp())
    }
    private func handshakeNext(after command: UInt16, tlvs: [UInt8: Data], statusByte: UInt8?) {
        // 响应首字节是状态码，0x00 才算成功。之前 0x0005 回 01（拒绝）
        // 被当成功继续走，0x0021 就只回一个 00、没有设备公钥。
        if let st = statusByte, st != 0, st < 0x80, command != 0x0027 {
            failConnection(String(format: "设备拒绝握手 0x%04X，状态 0x%02X，请重试", command, st)); return
        }
        switch command {
        case 0x0001:
            // 0x0003 capability: A1 ts, A3=0x20, A4=00 F0
            send(command: 0x0003, tlvPayload: AnkerProtocol.tlvTimestamp()
                 + AnkerProtocol.tlvU8(0xA3, 0x20) + AnkerProtocol.tlv(0xA4, Data([0x00, 0xF0])))
        case 0x0003:
            // A2=MTU LE16, A3=authMethod, A5=encryptionMethod，记下供 0x0005 回填
            if let a2 = tlvs[0xA2], a2.count >= 2 {
                let b = [UInt8](a2); negotiatedMTU = UInt16(b[0]) | UInt16(b[1]) << 8
            }
            if let a3 = tlvs[0xA3]?.first { authMethod = a3 }
            if let a5 = tlvs[0xA5]?.first { encryptionMethod = a5 }
            logLine(String(format: "能力协商 MTU=%d auth=0x%02X enc=0x%02X", Int(negotiatedMTU), authMethod, encryptionMethod))
            send(command: 0x0029, tlvPayload: AnkerProtocol.tlvTimestamp())
        case 0x0029:
            // 0x0005 set capability: A4/A5/A6 必须回填 0x0003 设备给的
            // MTU/auth/enc（真机 auth=0x44 enc=0x02）；写死 01/01 会被
            // 设备以状态 01 拒绝，后续 0x0021 不给公钥。
            let mtuData = Data([UInt8(negotiatedMTU & 0xFF), UInt8(negotiatedMTU >> 8)])
            send(command: 0x0005, tlvPayload: AnkerProtocol.tlvTimestamp()
                 + AnkerProtocol.tlvU8(0xA3, 0x20) + AnkerProtocol.tlv(0xA4, mtuData)
                 + AnkerProtocol.tlvU8(0xA5, authMethod) + AnkerProtocol.tlvU8(0xA6, encryptionMethod))
        case 0x0005:
            // 0x0021 ECDH public key X||Y (64B)
            let priv = P256.KeyAgreement.PrivateKey(); privateKey = priv
            let pub = priv.publicKey.rawRepresentation // 64B X||Y for CryptoKit raw
            send(command: 0x0021, tlvPayload: AnkerProtocol.tlv(0xA1, pub))
        case 0x0021:
            // Device returns its 64B public key in A1; derive session key/nonce
            guard let devPub = tlvs[0xA1], devPub.count == 64, let priv = privateKey,
                  let pub = try? P256.KeyAgreement.PublicKey(rawRepresentation: devPub),
                  let secret = try? priv.sharedSecretFromKeyAgreement(with: pub) else {
                failConnection("握手失败，设备公钥缺失，请重试"); return
            }
            let raw = secret.withUnsafeBytes { Data($0) }
            guard raw.count >= 28 else { failConnection("握手失败，共享密钥长度异常，请重试"); return }
            crypto = SessionCrypto(key: raw.prefix(16), nonce: raw.subdata(in: 16..<28))
            logLine("ECDH 完成，会话密钥已切换")
            // 0x0022 get AES key: A1 ts, A3=80 8F FF FF, A5=timezone text
            send(command: 0x0022, tlvPayload: AnkerProtocol.tlvTimestamp()
                 + AnkerProtocol.tlv(0xA3, Data([0x80, 0x8F, 0xFF, 0xFF]))
                 + AnkerProtocol.tlv(0xA5, Data(Self.timeZoneRule.utf8)))
        case 0x0022:
            // 0x0027 user auth: A1 ts, A2=账号 user_id（未登录用持久 client UUID）。
            // 对照 Charker 真机实现不带 A3；硬化固件只认绑定账号的 user_id。
            let uid = userId.count == 40 ? userId : Self.clientID
            send(command: 0x0027, tlvPayload: AnkerProtocol.tlvTimestamp()
                 + AnkerProtocol.tlv(0xA2, Data(uid.utf8)))
        case 0x0027:
            logLine("认证响应已收到，状态=\(statusByte.map { String(format: "0x%02X", $0) } ?? "无")，登录状态：\(userId.count == 40 ? "已登录" : "匿名只读")")
            authenticated = userId.count == 40 && (statusByte ?? 0) == 0
            status = authenticated ? "已连接，实时数据正常。" : "已连接但未通过账号身份认证：仅显示只读数据，充电器约 60 秒会断开。"
            connected = true; connecting = false
            connectTimer?.invalidate(); connectTimer = nil
            // 会话开启三连（对照 Charker HandshakeEngine/ChargerSession）：
            // 顺序必须是 readAll(0x0200) → bindSuccess(0x020A) →
            // realtimeTrigger(0x020B)，且每帧间隔 400ms，连发会冲垮设备。
            // 之前顺序反了又无间隔，0x020A 无响应、0x020B 回状态 04，
            // 充电头屏幕因此显示连接失败（但轮询功率照常）。
            Task { @MainActor in
                self.send(command: 0x0200, tlvPayload: AnkerProtocol.actionPayload(Data()))
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard self.connected else { return }
                self.sendBindProbe()
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard self.connected else { return }
                self.send(command: 0x020B, tlvPayload: AnkerProtocol.actionPayload(
                    AnkerProtocol.tlv(0xA2, Data([0x04, 0x01, 0x00, 0x03, 0x15, 0x01, 0x01, 0x00, 0x00, 0x00]))))
                self.startPolling()
            }
        default: break
        }
    }
    private static var clientID: String {
        if let id = UserDefaults.standard.string(forKey: "client_id") { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: "client_id"); return id
    }
    /// 0x0022 A5 要 POSIX 形式时区规则（如 CST-8），不是 Asia/Shanghai
    private static var timeZoneRule: String {
        let hours = TimeZone.current.secondsFromGMT() / 3600
        return "CST\(hours >= 0 ? "-" : "+")\(abs(hours))"
    }
    /// 0x020A bindSuccess：A2=typed bytes 国家码，A3=typed bytes 账号 id
    /// （仅登录时带，身份不对比不带更糟），A5=typed u8 1。对照 Charker
    /// CommandEncoder.realtimeProbe；官方 App 轮询期也周期重发它保活绑定。
    private func sendBindProbe() {
        var probe = AnkerProtocol.tlv(0xA2, Data([0x04]) + Data("CN".utf8))
        if userId.count == 40 { probe += AnkerProtocol.tlv(0xA3, Data([0x04]) + Data(userId.utf8)) }
        probe += AnkerProtocol.tlv(0xA5, Data([0x01, 0x01]))
        send(command: 0x020A, tlvPayload: AnkerProtocol.actionPayload(probe))
    }
    private func startPolling() {
        pollTimer?.invalidate()
        pollTick = 0
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.connected, Date() >= self.pollSuspendedUntil else { return }
                self.pollTick += 1
                // 看门狗：超过 3.5 秒没收到功率帧，旧数字立即归零，不锁定
                if Date().timeIntervalSince(self.lastTelemetryAt) > 2.5, self.totalWatts > 0 {
                    for i in self.ports.indices { self.ports[i].watts = 0; self.ports[i].amps = 0 }
                    self.totalWatts = 0
                    self.updateLiveActivity(total: 0)
                }
                // 没帧时也推进灵动岛归零/下岛计时，不让旧瓦数锁在岛上
                if self.totalWatts < 0.5 { self.updateLiveActivity(total: 0) }
                self.send(command: 0x0200, tlvPayload: AnkerProtocol.actionPayload(Data()))
                // 每 6 秒重发 bindSuccess，维持充电头屏幕的已连接状态
                if self.pollTick % 3 == 0 { self.sendBindProbe() }
            }
        }
    }

    func refresh() { if connected { send(command: 0x0200, tlvPayload: AnkerProtocol.actionPayload(Data())) } }

    // MARK: controls (command IDs from APK)
    func setPort(_ index: Int, on: Bool) { // 0x0207
        let extra = AnkerProtocol.tlv(0xA2, Data([0x01, UInt8(index)]))
                  + AnkerProtocol.tlv(0xA3, Data([0x01, on ? 1 : 0]))
        send(command: 0x0207, tlvPayload: AnkerProtocol.actionPayload(extra))
    }
    func setCountdown(_ index: Int, seconds: UInt32) { // 0x0209
        var s = seconds.littleEndian
        let extra = AnkerProtocol.tlv(0xA2, Data([0x01, UInt8(index)]))
                  + AnkerProtocol.tlv(0xA3, Data([0x04]) + Data(bytes: &s, count: 4))
        ports[index].countdownSec = Int(seconds)
        send(command: 0x0209, tlvPayload: AnkerProtocol.actionPayload(extra))
    }
    func setBrightness(_ percent: Int) { // 0x0204, 25...100
        let v = UInt8(min(max(percent, 25), 100))
        send(command: 0x0204, tlvPayload: AnkerProtocol.actionPayload(AnkerProtocol.tlv(0xA2, Data([0x01, v]))))
    }
    func setScreenOff(_ level: Int) { // 0x0203: 0=30s 1=1m 2=5m 3=30m 4=12h
        send(command: 0x0203, tlvPayload: AnkerProtocol.actionPayload(AnkerProtocol.tlv(0xA2, Data([0x01, UInt8(level)]))))
    }
    func setDirection(_ level: Int) { // 0x020B 0上1左2下3右
        send(command: 0x020B, tlvPayload: AnkerProtocol.actionPayload(AnkerProtocol.tlv(0xA2, Data([0x01, UInt8(level)]))))
    }
    func setGyro(_ on: Bool) { // 0x020D
        send(command: 0x020D, tlvPayload: AnkerProtocol.actionPayload(AnkerProtocol.tlv(0xA2, Data([0x01, on ? 1 : 0]))))
    }
    func setMode(_ mode: Int) { // 0x0206 A2 typed u8: 0智能(AI) 1标准 2自定义
        send(command: 0x0206, tlvPayload: AnkerProtocol.actionPayload(AnkerProtocol.tlv(0xA2, Data([0x01, UInt8(mode)]))))
    }
    func setFixedAllocation(_ v: Int) { // 0x0205 A2 typed u8: 0=C1端口优先 1=双笔电（对照 Charker/官方3.24，与旧注释相反）
        send(command: 0x0205, tlvPayload: AnkerProtocol.actionPayload(AnkerProtocol.tlv(0xA2, Data([0x01, UInt8(v)]))))
    }
    /// 等某命令 ACK（首字节状态），超时返回 nil。写命令期间暂停轮询，
    /// 避免 0x0200/保活帧和写帧抢通道导致 ACK 丢失、模式切不动。
    func clearAck(_ cmd: UInt16) { ackTime[cmd] = nil; ackStatus[cmd] = nil }
    private func waitAck(_ cmd: UInt16, timeout: TimeInterval = 2.5) async -> UInt8? {
        let start = Date()
        pollSuspendedUntil = Date().addingTimeInterval(timeout + 1)
        while Date().timeIntervalSince(start) < timeout {
            if let t = ackTime[cmd], t >= start.addingTimeInterval(-0.05) {
                pollSuspendedUntil = Date().addingTimeInterval(0.6)
                return ackStatus[cmd]
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            if !connected { break }
        }
        pollSuspendedUntil = Date().addingTimeInterval(0.6)
        return nil
    }
    func applyCustomSplit(profile: Int, autoExit: Bool, watts: [Int]) { // 0x0206 A2=2 A3=typed bytes[profile,autoExit,C1,C2,C3]
        let clean = watts.map { min(max($0, 0), 140) }
        guard clean.count == 3, clean.reduce(0, +) <= 160 else {
            modeStatus = "自定义功率不合法：每口 0–140W，合计不超过 160W"; return
        }
        guard connected else { modeStatus = "未连接充电器，先在设置页连接"; return }
        selectedMode = 3; modePending = true
        modeGeneration += 1; let gen = modeGeneration
        pendingModeExpectAA = [2, 4]
        modeStatus = "正在下发自定义模式 C1 \(clean[0])W / C2 \(clean[1])W / C3 \(clean[2])W…"
        logLine("模式下发 自定义 \(clean)")
        Task { @MainActor in
            var ack: UInt8? = nil
            for attempt in 0..<3 {
                let a3 = Data([UInt8(profile), autoExit ? 1 : 0] + clean.map { UInt8($0) })
                let extra = AnkerProtocol.tlv(0xA2, Data([0x01, 0x02])) + AnkerProtocol.tlv(0xA3, Data([0x04]) + a3)
                self.clearAck(0x0206); self.send(command: 0x0206, tlvPayload: AnkerProtocol.actionPayload(extra))
                ack = await self.waitAck(0x0206)
                if ack != nil { break }
                if attempt == 0 { self.logLine("模式 ACK 超时，重发一次") }
            }
            guard gen == self.modeGeneration else { return }
            self.modePending = false
            if let ack, ack != 0 {
                self.modeStatus = String(format: "设备拒绝自定义模式（状态 0x%02X）", Int(ack))
            } else if ack == nil {
                self.modeStatus = "自定义模式未收到设备确认，请看充电头屏幕/重连后再试"
            } else {
                self.modeStatus = "自定义模式已生效"
                self.refresh()
            }
        }
    }
    /// 模式页点选：智能直接 0x0206=0；双笔电/C1端口优先先 0x0206=1
    /// 切标准、等 ACK，再 0x0205 下发固定分配、等 ACK。任一步超时重发一次，
    /// 最后一定清掉 pending 并给出明确结果，不再卡在「切换不了」。
    func selectMode(_ selection: Int) {
        guard connected else { modeStatus = "未连接充电器，先在设置页连接"; return }
        selectedMode = selection; modePending = true
        modeGeneration += 1; let gen = modeGeneration
        let name = selection == 0 ? "AI模式" : (selection == 1 ? "双笔电模式" : "C1端口优先")
        modeStatus = "正在切换到\(name)…"
        logLine("模式下发 \(name)")
        Task { @MainActor in
            // 第一步 0x0206
            let modeValue = selection == 0 ? 0 : 1
            var ack: UInt8? = nil
            for attempt in 0..<3 {
                self.clearAck(0x0206); self.setMode(modeValue)
                ack = await self.waitAck(0x0206)
                if ack != nil { break }
                if attempt == 0 { self.logLine("0x0206 ACK 超时，重发一次") }
            }
            guard gen == self.modeGeneration else { return }
            if let ack, ack != 0 {
                self.modePending = false
                self.modeStatus = String(format: "设备拒绝模式写入（0x0206 状态 0x%02X）", Int(ack)); return
            }
            if ack == nil {
                self.modePending = false
                self.modeStatus = "模式切换未收到设备确认，请确认已登录且充电头屏幕显示已连接"; return
            }
            // 第二步固定分配（标准模式子项）
            if selection == 1 || selection == 2 {
                let fixed = selection == 1 ? 1 : 0
                var ack2: UInt8? = nil
                for attempt in 0..<3 {
                    self.clearAck(0x0205); self.setFixedAllocation(fixed)
                    ack2 = await self.waitAck(0x0205)
                    if ack2 != nil { break }
                    if attempt == 0 { self.logLine("0x0205 ACK 超时，重发一次") }
                }
                guard gen == self.modeGeneration else { return }
                if let ack2, ack2 != 0 {
                    self.modePending = false
                    self.modeStatus = String(format: "已切标准模式，但设备拒绝固定分配（0x0205 状态 0x%02X）", Int(ack2)); return
                }
                if ack2 == nil {
                    self.modePending = false
                    self.modeStatus = "已切标准模式，固定分配未收到确认（重连后看选中项）"; return
                }
            }
            self.modePending = false
            self.modeStatus = "已切换到\(name)"
            self.refresh()
        }
    }
    static func modeDisplayName(aa: Int?) -> String {
        switch aa {
        case 0: return "智能"
        case 1: return "标准"
        case 2, 4: return "自定义"
        case .some: return "未知"
        case nil: return "无"
        }
    }
    // MARK: 协议开关 0x021D（对照原版 AnkerPrime：单帧带三口 mask）
    /// A2 = typed bytes [04 + C1/C2/C3 各 LE16 mask]，FE 为裸时间戳。
    /// 旧版按「单口 A2=端口 A3=mask」猜格式，设备回 0x04 拒绝。
    func setProtocolMasks(_ masks: [UInt16]) {
        protocolMasks = masks
        var bytes = Data([0x04])
        for m in masks { bytes.append(UInt8(m & 0xFF)); bytes.append(UInt8(m >> 8)) }
        logLine("协议开关 masks=\(masks.map { String(format: "0x%04X", $0) })")
        send(command: 0x021D, tlvPayload: AnkerProtocol.actionPayload(AnkerProtocol.tlv(0xA2, bytes)))
    }
    func toggleProtocol(port: Int, bit: Int, on: Bool) {
        var m = draftProtocolMasks[port]
        if on { m |= (1 << bit) } else { m &= ~(1 << bit) }
        draftProtocolMasks[port] = m
        protocolStatus = "C\(port + 1) 已修改，未保存"
    }
    /// 保存：三口 mask 一帧下发并等 ACK（云端保存由账号层并行做）
    func saveProtocol(port: Int) {
        guard connected else { protocolStatus = "未连接充电器，先在设置页连接"; return }
        protocolStatus = "正在下发协议设置…"
        let masks = draftProtocolMasks
        Task { @MainActor in
            var ack: UInt8? = nil
            for attempt in 0..<3 {
                self.clearAck(0x021D); self.setProtocolMasks(masks)
                ack = await self.waitAck(0x021D)
                if ack != nil { break }
                if attempt == 0 { self.logLine("0x021D ACK 超时，重发一次") }
            }
            if let ack, ack == 0 { self.protocolStatus = "已保存，协议设置已生效" }
            else if let ack { self.protocolStatus = String(format: "设备拒绝协议写入（状态 0x%02X）", Int(ack)) }
            else { self.protocolStatus = "协议设置未收到设备确认" }
        }
    }
    func saveProtocolToAllPorts(port: Int) {
        let mask = draftProtocolMasks[port]
        draftProtocolMasks = [mask, mask, mask]
        saveProtocol(port: port)
    }

    // MARK: 屏保 0x021F 选择 / 0x0220 开始 / 0x0221 分片（布局据 Charker 开源实现）
    // cover 命令 FE 是 typed u32（FE 05 03 …），与普通命令不同
    private func coverPayload(_ extra: Data) -> Data {
        var t = UInt32(Date().timeIntervalSince1970).littleEndian
        return AnkerProtocol.tlv(0xA1, Data([0x21])) + extra
             + AnkerProtocol.tlv(0xFE, Data([0x03]) + Data(bytes: &t, count: 4))
    }
    private func u32LE(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
    /// 屏保开启/关闭开关（对照原版 AnkerPrime 反编译）：
    /// 0x021F + A2 typed u8（1开/0关）+ FE typed 时间戳。
    /// 旧版发 0x021E 是猜的，设备不回 ACK，所以一直「正在关闭」
    /// 且开关被 E1 轮询刷回打开。选图才是 A3=3/A4=id/A5=hash。
    func setScreensaverEnabled(_ on: Bool) {
        guard connected else {
            screensaverStatus = "未连接充电器，先在设置页连接"; return
        }
        screensaverEnabled = on
        screensaverExpect = on
        screensaverGuardUntil = Date().addingTimeInterval(10)
        screensaverStatus = on ? "正在开启屏保…" : "正在关闭屏保…"
        logLine("屏保开关 \(on ? "开启" : "关闭") 0x021F A2=\(on ? 1 : 0)")
        Task { @MainActor in
            var ack: UInt8? = nil
            for attempt in 0..<3 {
                self.clearAck(0x021F); self.send(command: 0x021F, tlvPayload: self.coverPayload(
                    AnkerProtocol.tlv(0xA2, Data([0x01, on ? 1 : 0]))))
                ack = await self.waitAck(0x021F)
                if ack != nil { break }
                if attempt == 0 { self.logLine("屏保开关 ACK 超时，重发一次") }
            }
            if let ack, ack == 0 {
                self.screensaverEnabled = on
                self.screensaverStatus = on ? "屏保已开启" : "屏保已关闭"
                self.screensaverGuardUntil = Date().addingTimeInterval(6)
                self.refresh()
            } else if let ack {
                self.screensaverStatus = String(format: "设备拒绝屏保开关（状态 0x%02X）", Int(ack))
                self.screensaverExpect = nil
                self.refresh()
            } else {
                self.screensaverStatus = "屏保开关未收到设备确认，请看充电头屏幕实际状态"
                self.screensaverExpect = nil
                self.refresh()
            }
        }
    }
    func selectScreensaver(pictureId: Int, hash: UInt32, imageURL: String? = nil, retried: Bool = false, keepLocal: Bool = false) {
        if screensaverUploading && !retried {
            screensaverStatus = "正在推送壁纸，等传完再切换"
            return
        }
        // 选图防连点：两次切换至少间隔 1.5 秒
        if !retried && Date().timeIntervalSince(lastSelectAt) < 1.5 {
            screensaverStatus = "切换太快，稍等一下再点"
            return
        }
        lastSelectAt = Date()
        screensaverEnabled = true
        screensaverExpect = true
        screensaverGuardUntil = Date().addingTimeInterval(12)
        pendingSelect = (pictureId, hash, imageURL, retried)
        currentScreensaverId = pictureId
        if keepLocal {
            UserDefaults.standard.removeObject(forKey: "selected_screensaver_id")
        } else {
            UserDefaults.standard.set(pictureId, forKey: "selected_screensaver_id")
            UserDefaults.standard.removeObject(forKey: "selected_local_screensaver")
        }
        UserDefaults.standard.set(pictureId, forKey: "screensaver_id")
        UserDefaults.standard.set(Int(hash), forKey: "screensaver_hash")
        screensaverStatus = "正在切换屏保图片…"
        logLine("屏保选图 id=\(pictureId) hash=\(String(format: "0x%08X", hash))")
        let extra = AnkerProtocol.tlv(0xA3, Data([0x01, 0x03]))
                  + AnkerProtocol.tlv(0xA4, Data([0x04]) + u32LE(UInt32(pictureId)))
                  + AnkerProtocol.tlv(0xA5, Data([0x04]) + u32LE(hash))
                  + AnkerProtocol.tlv(0xFD, Data([0x00]) + Data("SmallChargingUrl".utf8))
        clearAck(0x021F)
        send(command: 0x021F, tlvPayload: coverPayload(extra))
        selectGeneration += 1
        let gen = selectGeneration
        Task { @MainActor in
            if await self.waitAck(0x021F, timeout: 3) == nil, gen == self.selectGeneration {
                self.logLine("屏保选图 ACK 超时，重发一次")
                self.clearAck(0x021F)
                self.send(command: 0x021F, tlvPayload: self.coverPayload(extra))
                if await self.waitAck(0x021F, timeout: 3) == nil, gen == self.selectGeneration {
                    self.screensaverStatus = "切换未收到设备确认，请确认充电头屏幕显示已连接后重试"
                    self.pendingSelect = nil
                }
            }
        }
    }
    /// 选图 ACK=0x11：像素不在充电器内（只存 4 张）。下载云端原图、
    /// 裁 240 方图后用同一 id 重新推送像素，再选一次。
    private func repushCloudScreensaver(id: Int, hash: UInt32, url: String) {
        screensaverStatus = "这张图不在充电器内，正在重新推送…"
        logLine("屏保选图 ACK 0x11，下载云端图重推 id=\(id)")
        Task { @MainActor in
            guard let u = URL(string: url),
                  let (data, _) = try? await URLSession.shared.data(from: u) else {
                self.screensaverStatus = "云端图片下载失败，无法重新推送"
                return
            }
            // 云端原图原样推送 + 云端 hash，不重压缩（重压缩后末片校验被拒 0x12）
            self.logLine("云端原图 bytes=\(data.count) hash=\(String(format: "0x%08X", hash)) crc=\(String(format: "0x%08X", AnkerProtocol.crc32(data)))")
            self.uploadScreensaver(jpeg: data, pictureId: id, hash: hash,
                                   selectFirst: false, reselectAfter: true)
        }
    }
    static func screensaverJPEG(_ img: UIImage) -> Data? {
        let size = CGSize(width: 240, height: 240)
        let renderer = UIGraphicsImageRenderer(size: size)
        let out = renderer.image { _ in
            let scale = max(size.width / img.size.width, size.height / img.size.height)
            let w = img.size.width * scale, h = img.size.height * scale
            img.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
        var q: CGFloat = 0.6
        var data = out.jpegData(compressionQuality: q)
        while let d = data, d.count > 45000, q > 0.25 {
            q -= 0.12
            data = out.jpegData(compressionQuality: q)
        }
        return data
    }
    func uploadScreensaver(jpeg: Data, pictureId: Int? = nil, hash: UInt32? = nil,
                           selectFirst: Bool = true, reselectAfter: Bool = false) {
        guard connected else { screensaverStatus = "未连接充电器"; return }
        guard !screensaverUploading else { screensaverStatus = "正在推送壁纸，等传完再切换"; return }
        screensaverUploading = true
        pollSuspendedUntil = Date().addingTimeInterval(120)
        let isLocalUpload = pictureId == nil
        let pictureId = pictureId ?? (Int(Date().timeIntervalSince1970) % 60000 + 1)
        let hash = hash ?? AnkerProtocol.crc32(jpeg)
        let chunkSize = 156
        let chunks = (jpeg.count + chunkSize - 1) / chunkSize
        screensaverStatus = "上传中…共 \(chunks) 片"
        logLine("屏保上传 id=\(pictureId) bytes=\(jpeg.count) chunks=\(chunks)")
        _ = selectFirst
        let start = AnkerProtocol.tlv(0xA2, Data([0x01, 0x01]))
                  + AnkerProtocol.tlv(0xA3, Data([0x04]) + u32LE(UInt32(pictureId)))
                  + AnkerProtocol.tlv(0xA4, Data([0x04]) + u32LE(hash))
                  + AnkerProtocol.tlv(0xA5, Data([0x03]) + u32LE(UInt32(jpeg.count)))
                  + AnkerProtocol.tlv(0xA6, Data([0x01, 10]))
                  + AnkerProtocol.tlv(0xA7, Data([0x02, UInt8(chunkSize & 0xFF), UInt8(chunkSize >> 8)]))
                  + AnkerProtocol.tlv(0xA8, Data([0x02, UInt8(chunks & 0xFF), UInt8(chunks >> 8)]))
        clearAck(0x0220)
        send(command: 0x0220, tlvPayload: coverPayload(start))
        Task { @MainActor in
            _ = await self.waitAck(0x0220, timeout: 2)
            try? await Task.sleep(nanoseconds: 300_000_000)
            for i in 0..<chunks {
                guard self.connected else {
                    self.screensaverUploading = false
                    self.pollSuspendedUntil = .distantPast
                    self.screensaverStatus = "上传中断：蓝牙已断开，重新连接后再试"
                    self.logLine("屏保上传中断：蓝牙断开于第 \(i)/\(chunks) 片")
                    return
                }
                let slice = jpeg.subdata(in: (i * chunkSize)..<min((i + 1) * chunkSize, jpeg.count))
                let extra = AnkerProtocol.tlv(0xA2, Data([0x02, UInt8(i & 0xFF), UInt8(i >> 8)]))
                          + AnkerProtocol.tlv(0xA3, Data([0x04]) + slice)
                self.send(command: 0x0221, tlvPayload: self.coverPayload(extra))
                if (i + 1) % 25 == 0 || i == chunks - 1 {
                    self.screensaverStatus = "上传中…\(i + 1)/\(chunks)"
                }
                // 降速发送：6ms 连续轰会冲垮充电器导致蓝牙监督超时掉线（日志实证）
                try? await Task.sleep(nanoseconds: 40_000_000)
                if (i + 1) % 10 == 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
            }
            self.screensaverUploading = false
            self.pollSuspendedUntil = .distantPast
            self.screensaverEnabled = true
            self.logLine("屏保上传发送完毕")
            _ = reselectAfter
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self.screensaverStatus = "上传完成，正在切换到这张图…"
            self.selectScreensaver(pictureId: pictureId, hash: hash, retried: true, keepLocal: isLocalUpload)
        }
    }

    // MARK: 灵动岛
    private var liveActivity: Activity<ChargerActivityAttributes>? = nil
    /// 功率归零且没插线缆的起始时间：持续 8 秒就下岛（拔掉充电器后清理）
    private var islandZeroSince: Date? = nil
    private func updateLiveActivity(total: Double) {
        guard UserDefaults.standard.bool(forKey: "live_activity_enabled") else {
            ExpThermalMonitor.shared.islandHold = false
            if liveActivity != nil { endLiveActivity() }
            return
        }
        // 拔掉手机线/线缆后功率归零：先把岛上数字刷成 0，持续 2 秒直接下岛，
        // 不留旧温度和旧功率挂在岛上。注意线还插在充电器上时 plugged 仍为 true
        // （能检测到线缆），不能只看 plugged；改看各口是否还有协商电压：
        // 手机插着充满时电压在 9V 以上，线空插时只有 0~5V 待机电压。
        if total < 0.5, ports.allSatisfy({ $0.watts < 0.05 && $0.volts < 5.5 }) {
            if islandZeroSince == nil { islandZeroSince = Date() }
            if let since = islandZeroSince, Date().timeIntervalSince(since) > 2 {
                islandZeroSince = nil
                ExpThermalMonitor.shared.islandHold = false
                endLiveActivity()
                return
            }
        } else {
            islandZeroSince = nil
        }
        // 灵动岛显示电池温度：保持温度采样运行
        ExpThermalMonitor.shared.islandHold = true
        ExpThermalMonitor.shared.start()
        let hottest = ExpThermalMonitor.shared.snapshot.batteryTemperature ?? -1
        let d = UserDefaults.standard
        let state = ChargerActivityAttributes.ContentState(totalWatts: total, portWatts: ports.map(\.watts), temperature: hottest, showTemperature: d.object(forKey: "island_show_temp") == nil || d.bool(forKey: "island_show_temp"), showWatts: d.object(forKey: "island_show_watts") == nil || d.bool(forKey: "island_show_watts"), r: d.object(forKey: "theme_accent_r") == nil ? -1 : d.double(forKey: "theme_accent_r"), g: d.double(forKey: "theme_accent_g"), b: d.double(forKey: "theme_accent_b"), wbr: d.object(forKey: "widget_bg_r") == nil ? -1 : d.double(forKey: "widget_bg_r"), wbg: d.double(forKey: "widget_bg_g"), wbb: d.double(forKey: "widget_bg_b"))
        if liveActivity == nil { liveActivity = Activity<ChargerActivityAttributes>.activities.first }
        // 旧活动已被系统结束/用户划掉时，update 是空转，永远上不了岛：
        // 发现不是 active 就扔掉，重新 request 一个。
        if let current = liveActivity, current.activityState == .ended || current.activityState == .dismissed {
            liveActivity = nil
        }
        if let liveActivity {
            Task { await liveActivity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(6))) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            do {
                liveActivity = try Activity.request(attributes: ChargerActivityAttributes(name: "Anker Prime"),
                                                    content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(6)))
                islandLog("灵动岛已创建")
            } catch {
                islandLog("灵动岛创建失败：\(error.localizedDescription)")
            }
        } else {
            islandLog("系统实时活动未开启（设置 → Anker Prime → 实时活动）")
        }
    }
    /// 灵动岛日志去重：状态帧每秒都来，同一句话只记一次。
    private var lastIslandLog = ""
    private func islandLog(_ message: String) {
        guard message != lastIslandLog else { return }
        lastIslandLog = message
        logLine(message)
    }
    /// 设置页「灵动岛」里显示的当前状态，方便排查为什么上不了岛。
    var islandStatusText: String {
        if !UserDefaults.standard.bool(forKey: "live_activity_enabled") { return "开关已关闭" }
        if !ActivityAuthorizationInfo().areActivitiesEnabled { return "系统实时活动未开启" }
        if let activity = Activity<ChargerActivityAttributes>.activities.first {
            switch activity.activityState {
            case .active: return "已上岛"
            case .stale: return "已上岛（数据过期）"
            case .ended: return "活动已结束"
            case .dismissed: return "已被划掉"
            @unknown default: return "未知状态"
            }
        }
        return connected ? "未上岛，点下面重新上岛" : "未连接充电器"
    }
    /// 手动重新上岛：先结束所有旧活动，再按当前功率重新创建。
    func restartLiveActivity() {
        for activity in Activity<ChargerActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        liveActivity = nil
        lastIslandLog = ""
        if connected { updateLiveActivity(total: totalWatts) }
    }
    private func endLiveActivity() {
        // 本地引用可能已丢（App 重启），把系统里残留的活动一并结束。
        for activity in Activity<ChargerActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        liveActivity = nil
    }

    // MARK: receiving
    private var rxBuffer = Data()
    private func handleNotify(_ data: Data) {
        rxBuffer.append(data)
        if rxBuffer.count > 8192 { rxBuffer = Data(rxBuffer.suffix(1024)) }
        // Frames may arrive split/coalesced; extract by FF09 + length.
        // 注意：Data.removeFirst 后 startIndex 不再是 0，再用 rxBuffer[0] 会越界闪退，
        // 所以每次消费后都用 Data(...) 重建、把下标归零。
        while rxBuffer.count >= 4 {
            let b = [UInt8](rxBuffer.prefix(4))
            guard b[0] == 0xFF, b[1] == 0x09 else { rxBuffer = Data(rxBuffer.dropFirst()); continue }
            let total = Int(b[2]) | Int(b[3]) << 8
            guard total >= 10, total <= 2048 else { rxBuffer = Data(rxBuffer.dropFirst(2)); continue }
            guard rxBuffer.count >= total else { break }
            let frameData = rxBuffer.prefix(total); rxBuffer = Data(rxBuffer.dropFirst(total))
            guard let frame = AnkerProtocol.parse(Data(frameData)) else { continue }
            var payload = frame.payload; var cmd = frame.command
            if cmd & 0x4000 != 0 {
                guard let pt = try? crypto.decrypt(payload) else { logLine("解密失败 cmd=\(String(format:"0x%04X",cmd))"); continue }
                payload = pt; cmd &= ~0x4000
            }
            cmd &= ~0x0800 // ACK/response bit
            ackStatus[cmd] = payload.first ?? 0xFF
            ackTime[cmd] = Date()
            let tlvs = AnkerProtocol.parseTLVs(payload)
            logLine("← \(String(format: "0x%04X", cmd)) \(payload.hexString)")
            if [0x0001,0x0003,0x0029,0x0005,0x0021,0x0022,0x0027].contains(cmd) && !connected {
                handshakeNext(after: cmd, tlvs: tlvs, statusByte: payload.first)
            }
            if cmd == 0x0205 || cmd == 0x0206 {
                // 写命令 ACK 首字节是状态码，0=接受
                let st = payload.first ?? 0xFF
                logLine(String(format: "模式 ACK 0x%04X 状态=0x%02X", Int(cmd), Int(st)))
                _ = st // 结果由 selectMode 等待 ACK 后统一报
            }
            if cmd == 0x021D {
                let st = payload.first ?? 0xFF
                logLine(String(format: "协议 ACK 0x021D 状态=0x%02X", Int(st)))
                _ = st // 结果由 saveProtocol 等待 ACK 后统一报
            }
            if cmd == 0x021F {
                let st = payload.first ?? 0xFF
                logLine(String(format: "屏保 ACK 0x021F 状态=0x%02X", Int(st)))
                if st == 0x11, let pending = pendingSelect, !pending.retried, let url = pending.url {
                    repushCloudScreensaver(id: pending.id, hash: pending.hash, url: url)
                } else if st == 0 {
                    if screensaverStatus.hasPrefix("正在切换") {
                        screensaverStatus = "屏保图片已切换"
                        currentScreensaverId = pendingSelect?.id ?? currentScreensaverId
                    }
                } else if st == 0x11 {
                    screensaverStatus = "这张图不在充电器内，正在重新推送…"
                } else if screensaverStatus.hasPrefix("正在切换") {
                    screensaverStatus = String(format: "设备拒绝切换屏保图片（状态 0x%02X）", Int(st))
                }
                // 开关的 ACK 结果由 setScreensaverEnabled 等待后统一报
            }
            if cmd == 0x020A || cmd == 0x020B {
                logLine(String(format: "会话 ACK 0x%04X 状态=0x%02X", Int(cmd), Int(payload.first ?? 0xFF)))
            }
            parseTelemetry(cmd: cmd, tlvs: tlvs)
        }
    }
    private func unwrapBytes(_ v: Data?) -> [UInt8]? {
        guard let v else { return nil }
        var b = [UInt8](v)
        if b.first == 0x04 { b.removeFirst() } // typed bytes 前缀
        return b
    }
    private func settingByte(_ v: Data?) -> UInt8? {
        guard let v, !v.isEmpty else { return nil }
        let b = [UInt8](v)
        if b.count == 1 { return b[0] }
        if b[0] == 0x01, b.count >= 2 { return b[1] } // typed u8
        if b[0] == 0x04, b.count == 2 { return b[1] }
        return nil
    }
    private func parseTelemetry(cmd: UInt16, tlvs: [UInt8: Data]) {
        // 每口实时结构体 A5/A6/A7（typed bytes）: [状态, mV LE16, mA LE16, cW LE16]
        // 布局据 Charker 开源实现 decodePort；功率优先 V×A（cW 在澎湃秒充时是协商额定值）
        if tlvs[0xA5] != nil { lastTelemetryAt = Date() }
        for (i, tag) in [UInt8(0xA5), 0xA6, 0xA7].enumerated() {
            // 状态帧里没带的口视为无输出，立即归零（拔线后设备常直接不报该口）
            guard let b = unwrapBytes(tlvs[tag]), b.count >= 7 else {
                if tlvs[0xA5] != nil { ports[i].watts = 0; ports[i].amps = 0 }
                continue
            }
            let volts = Double(UInt16(b[1]) | UInt16(b[2]) << 8) / 1000
            let amps = Double(UInt16(b[3]) | UInt16(b[4]) << 8) / 1000
            let centiW = Double(UInt16(b[5]) | UInt16(b[6]) << 8) / 100
            guard volts <= 60, amps <= 12 else { continue }
            ports[i].enabled = b[0] != 0
            ports[i].volts = volts; ports[i].amps = amps
            ports[i].watts = (volts > 0 && amps > 0) ? volts * amps : centiW
        }
        // 端口控制结构体 AC/AD/AE: byte10 线缆, byte11 充电协议
        for (i, tag) in [UInt8(0xAC), 0xAD, 0xAE].enumerated() {
            guard let b = unwrapBytes(tlvs[tag]), b.count >= 12 else { continue }
            ports[i].cableCode = b[10]; ports[i].chargeCode = b[11]
        }
        if let m = settingByte(tlvs[0xAA]) {
            modeAA = Int(m)
            // 非下发期间选中项跟随设备：0智能 2/4自定义；1标准时保留
            // 双笔电/C1端口优先的本地选择（固定分配无回读字段）
            if !modePending {
                switch Int(m) {
                case 0: selectedMode = 0
                case 2, 4: selectedMode = 3
                case 1: if selectedMode != 1 && selectedMode != 2 { selectedMode = nil }
                default: break
                }
            }
        }
        if let a9 = settingByte(tlvs[0xA9]), a9 <= 100 { brightness = Double(a9) }
        // 自定义功率回读候选结构体 [profile, autoExit, C1, C2, C3]
        for tag in [UInt8(0xAB), 0xB0, 0xB1, 0xB2, 0xA3] {
            if let b = unwrapBytes(tlvs[tag]), b.count >= 5,
               b[2] <= 140, b[3] <= 140, b[4] <= 140, Int(b[2]) + Int(b[3]) + Int(b[4]) <= 160 {
                deviceCustomWatts = [Int(b[2]), Int(b[3]), Int(b[4])]
                break
            }
        }
        if !loggedStateTags, tlvs[0xAA] != nil {
            loggedStateTags = true
            logLine("状态帧标签: " + tlvs.map { String(format: "%02X=%@", Int($0.key), $0.value.hexString) }.sorted().joined(separator: " "))
        }
        if cmd == 0x021D {
            logLine("protocolSwitch ACK: \(tlvs.map { String(format: "%02X", $0.key) + "=" + $0.value.hexString }.sorted().joined(separator: " "))")
        }
        // E1 屏保状态结构体：[flags, type, id LE16, …]
        // flags bit7(0x80)=屏保显示开关；type=样式（3=自定义），关闭后仍为 3，
        // 之前拿 type!=0 判开关，导致关了被轮询刷回开启。
        if let e1 = unwrapBytes(tlvs[0xE1]), e1.count >= 4 {
            let deviceOn = e1[0] & 0x80 != 0
            let deviceId = Int(e1[2]) | (Int(e1[3]) << 8)
            if currentScreensaverId == 0 { currentScreensaverId = deviceId }
            if let expect = screensaverExpect, Date() < screensaverGuardUntil {
                if deviceOn == expect {
                    screensaverExpect = nil // 设备已跟上，解除保护
                }
                // 保护期内不刷回本地开关，只记日志
                logLine(String(format: "E1 flags=0x%02X type=%d id=%d 设备开关=%@ 期望=%@",
                               Int(e1[0]), Int(e1[1]), currentScreensaverId,
                               deviceOn ? "开" : "关", expect ? "开" : "关"))
            } else {
                screensaverExpect = nil
                screensaverEnabled = deviceOn
            }
        }
        totalWatts = ports.reduce(0) { $0 + $1.watts }
        if tlvs[0xA5] != nil {
            powerHistory.append(PowerSample(date: Date(), total: totalWatts, ports: ports.map(\.watts), volts: ports.map(\.volts), amps: ports.map(\.amps)))
            updateLiveActivity(total: totalWatts)
            if powerHistory.count > 90 { powerHistory.removeFirst(powerHistory.count - 90) }
        }
        labTick(total: totalWatts)
    }
}

extension BLEManager {
    func labTick(total: Double) {
        let d = UserDefaults.standard
        if d.bool(forKey: "lab_record") {
            if total > 0.5, d.object(forKey: "lab_session_start") == nil {
                d.set(Date().timeIntervalSince1970, forKey: "lab_session_start")
                d.set(0.0, forKey: "lab_session_peak"); d.set(0.0, forKey: "lab_session_wh")
                d.set(Date().timeIntervalSince1970, forKey: "lab_last_tick")
            }
            if let start = d.object(forKey: "lab_session_start") as? Double {
                let now = Date().timeIntervalSince1970
                let last = d.double(forKey: "lab_last_tick")
                d.set(d.double(forKey: "lab_session_wh") + total * max(now - last, 0) / 3600, forKey: "lab_session_wh")
                d.set(now, forKey: "lab_last_tick")
                d.set(max(d.double(forKey: "lab_session_peak"), total), forKey: "lab_session_peak")
                if total <= 0.5 {
                    var r = LabStore.records
                    r.append(ChargeRecord(start: Date(timeIntervalSince1970: start), end: Date(),
                                          peak: d.double(forKey: "lab_session_peak"),
                                          energyWh: d.double(forKey: "lab_session_wh")))
                    LabStore.records = Array(r.suffix(50))
                    d.removeObject(forKey: "lab_session_start")
                }
            }
        }
        if d.bool(forKey: "lab_full_notify") {
            if total > 10 { d.set(true, forKey: "lab_was_charging") }
            if total < 5, d.bool(forKey: "lab_was_charging") {
                d.set(false, forKey: "lab_was_charging"); LabStore.notifyFull()
            }
        }
        if d.bool(forKey: "lab_widget") {
            d.set(total, forKey: "widget_total_watts")
        }
    }
}

extension BLEManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        // 不自动扫描，避免一打开 App 就触发蓝牙权限/扫描；等用户点「扫描设备」
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                if self.pendingScan && !self.connected && !self.connecting {
                    self.pendingScan = false
                    self.scan()
                } else if !self.connected && !self.scanning && !self.connecting {
                    // 打开 App 自动连接上次的充电器
                    if UserDefaults.standard.bool(forKey: "ble_auto_connect"),
                       UserDefaults.standard.string(forKey: "last_peripheral") != nil {
                        self.connectLast()
                    } else { self.status = "未连接" }
                }
            case .unauthorized:
                self.resetConnectionState(); self.scanning = false
                self.status = "缺少蓝牙权限，请在系统设置中开启"
            case .poweredOff, .resetting:
                self.resetConnectionState(); self.scanning = false
                self.status = "蓝牙已关闭"
            default: break
            }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        Task { @MainActor in
            if !self.devices.contains(where: { $0.identifier == peripheral.identifier }) {
                self.devices.append(peripheral)
                self.logLine("发现设备 \(peripheral.name ?? "充电器") RSSI=\(RSSI)")
            }
            // 自动连接扫描中：扫到上次那台直接连
            if self.scanning, !self.connected, !self.connecting, !self.userDisconnected,
               UserDefaults.standard.bool(forKey: "ble_auto_connect"),
               peripheral.identifier.uuidString == UserDefaults.standard.string(forKey: "last_peripheral") {
                self.connect(peripheral)
            }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in self.logLine("蓝牙已连接，发现服务中…") }
        peripheral.discoverServices([CBUUID(string: AnkerProtocol.serviceUUID)])
    }
    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            if self.isPairingError(error) {
                self.failConnection("蓝牙配对失败。请在系统设置→蓝牙里忽略该充电器，退出官方 Anker App 后重试")
            } else {
                self.failConnection(error?.localizedDescription ?? "未知错误，请重试")
            }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            let wasConnecting = self.connecting && !self.connected
            self.resetConnectionState()
            if self.pendingScan {
                self.pendingScan = false
                self.userDisconnected = false
                self.scan()
            } else if self.pendingReconnect {
                self.pendingReconnect = false
                self.status = "登录成功，正在用真实身份重新握手"
                self.connect(peripheral)
            } else if self.suppressDisconnectStatus {
                self.suppressDisconnectStatus = false // 保留 failConnection 的失败提示
            } else if wasConnecting {
                self.status = "连接失败\(error.map { "：\($0.localizedDescription)" } ?? "")"
            } else if self.userDisconnected {
                self.userDisconnected = false
                self.status = "已断开"
            } else if UserDefaults.standard.bool(forKey: "ble_auto_connect") {
                // 意外断开：自动重连同一台
                self.status = "连接断开，正在自动重连…"
                self.logLine("意外断开，自动重连")
                self.connect(peripheral)
            } else {
                self.status = "已断开"
            }
            self.logLine("断开连接\(error.map { "：\($0.localizedDescription)" } ?? "")")
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            Task { @MainActor in
                if self.isPairingError(error) {
                    self.failConnection("蓝牙配对失败。请在系统设置→蓝牙里忽略该充电器后重试")
                } else {
                    self.failConnection("服务发现失败：\(error.localizedDescription)")
                }
            }
            return
        }
        let services = peripheral.services ?? []
        Task { @MainActor in
            self.pendingServices = services.count; self.logLine("发现 \(services.count) 个服务")
            if services.isEmpty { self.failConnection("未找到充电器服务，请重试") }
        }
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            if let error {
                if self.isPairingError(error) {
                    self.failConnection("蓝牙配对失败。请在系统设置→蓝牙里忽略该充电器后重试")
                } else {
                    self.failConnection("特征发现失败：\(error.localizedDescription)")
                }
                return
            }
            for ch in service.characteristics ?? [] {
                if ch.uuid == CBUUID(string: AnkerProtocol.writeUUID) { self.writeChar = ch }
                if ch.uuid == CBUUID(string: AnkerProtocol.notifyUUID) {
                    self.notifyChar = ch
                    peripheral.setNotifyValue(true, for: ch); self.logLine("订阅通知特征（可能触发系统配对弹窗）") // 加密特征会在这里触发系统配对
                }
            }
            self.pendingServices = max(0, self.pendingServices - 1)
            self.maybeStartHandshake()
        }
    }
    /// 写/通知特征都就绪才握手；全部服务扫完仍缺特征则明确失败，不卡在半路
    private func maybeStartHandshake() {
        guard connecting, !handshakeStarted else { return }
        if writeChar != nil && notifyReady {
            startHandshake()
        } else if pendingServices == 0 && notifyChar == nil {
            if writeChar != nil {
                logLine("未找到通知特征，仍尝试握手")
                startHandshake()
            } else {
                failConnection("未找到写入特征，请重试")
            }
        }
        // notifyChar 已找到但还没订阅成功：等 didUpdateNotificationStateFor
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            if let error {
                // 配对被拒/失败最常在这里报：以前没实现这个回调，失败后状态卡死
                if self.isPairingError(error) {
                    self.failConnection("蓝牙配对失败。请在系统设置→蓝牙里忽略该充电器，退出官方 Anker App 后重试")
                } else {
                    self.failConnection("通知订阅失败：\(error.localizedDescription)")
                }
                return
            }
            if characteristic.isNotifying {
                self.logLine("通知订阅成功（配对通过）")
                self.notifyReady = true
                self.maybeStartHandshake()
            }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            self.logLine("写入失败：\(error.localizedDescription)")
            if self.isPairingError(error) && !self.connected {
                self.failConnection("蓝牙配对失败。请在系统设置→蓝牙里忽略该充电器，退出官方 Anker App 后重试")
            }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            Task { @MainActor in
                self.logLine("读取失败：\(error.localizedDescription)")
                if self.isPairingError(error) && !self.connected {
                    self.failConnection("蓝牙配对失败。请在系统设置→蓝牙里忽略该充电器，退出官方 Anker App 后重试")
                }
            }
            return
        }
        guard let v = characteristic.value else { return }
        Task { @MainActor in self.handleNotify(v) }
    }
}
