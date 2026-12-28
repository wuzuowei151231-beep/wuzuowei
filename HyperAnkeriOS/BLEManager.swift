import Foundation
import CoreBluetooth
import CryptoKit
import Combine

struct PortState: Identifiable {
    let id: Int
    var watts: Double = 0; var volts: Double = 0; var amps: Double = 0
    var enabled: Bool = true; var cableCode: UInt8 = 3; var chargeCode: UInt8 = 0
    var countdownSec: Int = 0
    var cableText: String { ["3A·60W Max","5A·100W Max","EPR·240W Max","无线缆"][min(Int(cableCode),3)] }
}

@MainActor
final class BLEManager: NSObject, ObservableObject {
    @Published var status = "未连接"
    @Published var devices: [CBPeripheral] = []
    @Published var connected = false
    @Published var authenticated = false
    @Published var ports: [PortState] = (1...3).map { PortState(id: $0) }
    @Published var totalWatts: Double = 0
    @Published var modeAA: Int? = nil
    @Published var brightness: Double = 100
    @Published var log: [String] = []
    @Published var userId: String = UserDefaults.standard.string(forKey: "user_id") ?? ""

    private var central: CBCentralManager?
    @Published var scanning = false
    private var handshakeStarted = false
    private var pendingReconnect = false
    private var connecting = false
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var crypto = SessionCrypto.initial
    private var privateKey: P256.KeyAgreement.PrivateKey?
    private var handshakeStep = 0
    private var pollTimer: Timer?

    override init() {
        super.init()
        // queue: nil = 主队列，delegate 回调都在主线程
        central = CBCentralManager(delegate: self, queue: nil)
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
    }

    func logLine(_ s: String) { log.insert(s, at: 0); if log.count > 200 { log.removeLast() } }

    func scan() {
        guard let central else { status = "蓝牙未就绪"; return }
        switch central.state {
        case .poweredOn:
            devices = []; scanning = true; status = "扫描中…"
            central.scanForPeripherals(withServices: [CBUUID(string: AnkerProtocol.advUUID),
                                                      CBUUID(string: AnkerProtocol.serviceUUID)], options: nil)
        case .unauthorized:
            status = "缺少蓝牙权限，请在系统设置中开启"
        case .poweredOff:
            status = "蓝牙已关闭"
        default:
            status = "蓝牙未就绪，请稍候再试"
        }
    }
    func stopScan() { central?.stopScan(); scanning = false }
    func connect(_ p: CBPeripheral) {
        guard let central, central.state == .poweredOn else { status = "蓝牙未开启"; return }
        guard !connecting, p.state == .disconnected else { return }
        connecting = true; handshakeStarted = false
        peripheral = p; p.delegate = self; status = "正在连接充电器…"
        UserDefaults.standard.set(p.identifier.uuidString, forKey: "last_peripheral")
        stopScan(); central.connect(p)
    }
    func connectLast() {
        guard let central, central.state == .poweredOn,
              let idStr = UserDefaults.standard.string(forKey: "last_peripheral"),
              let uuid = UUID(uuidString: idStr),
              let p = central.retrievePeripherals(withIdentifiers: [uuid]).first else {
            status = "没有可自连的充电器（尚未连接过），请扫描后连接"; return
        }
        connect(p)
    }
    func disconnect() {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
    }

    // MARK: sending
    func send(command: UInt16, tlvPayload: Data, encrypted: Bool = true) {
        guard let p = peripheral, let ch = writeChar else { return }
        var payload = tlvPayload; var cmd = command
        if encrypted {
            guard let ct = try? crypto.encrypt(tlvPayload) else { logLine("加密失败"); return }
            payload = ct; cmd |= 0x4000
        }
        let frame = AnkerProtocol.frame(command: cmd, payload: payload)
        logLine("→ \(String(format: "0x%04X", cmd)) \(frame.hexString)")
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
        status = "加密会话握手中…"
        // 0x0001 connect, A1=timestamp, A2=user placeholder uuid text (anonymous)
        let placeholder = AnkerProtocol.tlvTimestamp()
            + AnkerProtocol.tlv(0xA2, Data(UUID().uuidString.lowercased().utf8))
        send(command: 0x0001, tlvPayload: placeholder)
    }
    private func handshakeNext(after command: UInt16, tlvs: [UInt8: Data]) {
        switch command {
        case 0x0001:
            // 0x0003 capability: A1 ts, A3=0x20, A4=00 F0
            send(command: 0x0003, tlvPayload: AnkerProtocol.tlvTimestamp()
                 + AnkerProtocol.tlvU8(0xA3, 0x20) + AnkerProtocol.tlv(0xA4, Data([0x00, 0xF0])))
        case 0x0003:
            send(command: 0x0029, tlvPayload: AnkerProtocol.tlvTimestamp())
        case 0x0029:
            // 0x0005 set capability: A3=0x20 A4=MTU LE16 A5=auth A6=encrypt
            let mtu = UInt16(peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 247)
            var mtuData = Data([UInt8(mtu & 0xFF), UInt8(mtu >> 8)])
            send(command: 0x0005, tlvPayload: AnkerProtocol.tlvTimestamp()
                 + AnkerProtocol.tlvU8(0xA3, 0x20) + AnkerProtocol.tlv(0xA4, mtuData)
                 + AnkerProtocol.tlvU8(0xA5, 0x01) + AnkerProtocol.tlvU8(0xA6, 0x01))
            _ = mtuData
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
                logLine("ECDH 失败：设备公钥缺失"); status = "握手失败"; return
            }
            let raw = secret.withUnsafeBytes { Data($0) }
            guard raw.count >= 28 else { logLine("ECDH 共享密钥长度异常"); return }
            crypto = SessionCrypto(key: raw.prefix(16), nonce: raw.subdata(in: 16..<28))
            logLine("ECDH 完成，会话密钥已切换")
            // 0x0022 get AES key: A1 ts, A3=80 8F FF FF, A5=timezone text
            send(command: 0x0022, tlvPayload: AnkerProtocol.tlvTimestamp()
                 + AnkerProtocol.tlv(0xA3, Data([0x80, 0x8F, 0xFF, 0xFF]))
                 + AnkerProtocol.tlv(0xA5, Data(TimeZone.current.identifier.utf8)))
        case 0x0022:
            // 0x0027 user auth: A1 ts, A2=user_id(40 hex), A3=password blob
            let uid = userId.count == 40 ? userId : String(repeating: "0", count: 40)
            send(command: 0x0027, tlvPayload: AnkerProtocol.tlvTimestamp()
                 + AnkerProtocol.tlv(0xA2, Data(uid.utf8))
                 + AnkerProtocol.tlv(0xA3, AnkerProtocol.authPassword))
        case 0x0027:
            authenticated = userId.count == 40
            status = authenticated ? "已连接，实时数据正常。" : "已连接但未通过账号身份认证：仅显示只读数据，充电器约 60 秒会断开。"
            connected = true; connecting = false
            startPolling()
        default: break
        }
    }
    private func startPolling() {
        pollTimer?.invalidate()
        send(command: 0x0200, tlvPayload: AnkerProtocol.actionPayload(Data()))
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.send(command: 0x0200, tlvPayload: AnkerProtocol.actionPayload(Data())) }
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
    func setMode(_ mode: Int) { // 0x0206 A2: 0智能 1标准 2自定义(APK) / 4自定义(官方UI)
        send(command: 0x0206, tlvPayload: AnkerProtocol.actionPayload(AnkerProtocol.tlv(0xA2, Data([0x01, UInt8(mode)]))))
    }
    func setFixedAllocation(_ v: Int) { // 0x0205: 0双电脑 1 C1优先
        send(command: 0x0205, tlvPayload: AnkerProtocol.actionPayload(AnkerProtocol.tlv(0xA2, Data([0x01, UInt8(v)]))))
    }
    func applyCustomSplit(profile: Int, autoExit: Bool, watts: [Int]) { // 0x0206 envelope A2=2 A3=[profile,autoExit,C1,C2,C3]
        let a3 = Data([UInt8(profile), autoExit ? 1 : 0] + watts.map { UInt8(min(max($0, 0), 140)) })
        let extra = AnkerProtocol.tlv(0xA2, Data([0x01, 0x02])) + AnkerProtocol.tlv(0xA3, Data([0x04]) + a3)
        send(command: 0x0206, tlvPayload: AnkerProtocol.actionPayload(extra))
    }
    func selectScreensaver(pictureId: Int, enabled: Bool) { // 0x021F
        var id = UInt16(pictureId).littleEndian
        let extra = AnkerProtocol.tlv(0xA2, Data([0x01, enabled ? 1 : 0]))
                  + AnkerProtocol.tlv(0xA3, Data(bytes: &id, count: 2))
        send(command: 0x021F, tlvPayload: AnkerProtocol.actionPayload(extra))
    }

    // MARK: receiving
    private var rxBuffer = Data()
    private func handleNotify(_ data: Data) {
        rxBuffer.append(data)
        // Frames may arrive split/coalesced; extract by FF09 + length
        while rxBuffer.count >= 4 {
            guard rxBuffer[0] == 0xFF, rxBuffer[1] == 0x09 else { rxBuffer.removeFirst(); continue }
            let total = Int(rxBuffer[2]) | Int(rxBuffer[3]) << 8
            guard total >= 10, rxBuffer.count >= total else { break }
            let frameData = rxBuffer.prefix(total); rxBuffer.removeFirst(total)
            guard let frame = AnkerProtocol.parse(Data(frameData)) else { continue }
            var payload = frame.payload; var cmd = frame.command
            if cmd & 0x4000 != 0 {
                guard let pt = try? crypto.decrypt(payload) else { logLine("解密失败 cmd=\(String(format:"0x%04X",cmd))"); continue }
                payload = pt; cmd &= ~0x4000
            }
            cmd &= ~0x0800 // ACK/response bit
            let tlvs = AnkerProtocol.parseTLVs(payload)
            logLine("← \(String(format: "0x%04X", cmd)) \(payload.hexString)")
            if [0x0001,0x0003,0x0029,0x0005,0x0021,0x0022,0x0027].contains(cmd) && !connected {
                handshakeNext(after: cmd, tlvs: tlvs)
            }
            parseTelemetry(cmd: cmd, tlvs: tlvs)
        }
    }
    private func parseTelemetry(cmd: UInt16, tlvs: [UInt8: Data]) {
        // Known tags from APK: AA mode, AB custom watts, AC/AD/AE port control
        // (byte10 cableInfo, byte11 chargeCode). Port power structs are logged raw
        // because exact offsets were not fully recovered from obfuscated DEX.
        if let aa = tlvs[0xAA]?.first { modeAA = Int(aa) }
        for (i, tag) in [UInt8(0xAC), 0xAD, 0xAE].enumerated() {
            guard let v = tlvs[tag], v.count >= 12 else { continue }
            ports[i].cableCode = v[10]; ports[i].chargeCode = v[11]
        }
        if let a9 = tlvs[0xA9]?.first { brightness = Double(a9) }
        totalWatts = ports.reduce(0) { $0 + $1.watts }
    }
}

extension BLEManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        // 不自动扫描，避免一打开 App 就触发蓝牙权限/扫描；等用户点「扫描设备」
        Task { @MainActor in
            switch central.state {
            case .poweredOn: if !self.connected && !self.scanning { self.status = "未连接" }
            case .unauthorized: self.status = "缺少蓝牙权限，请在系统设置中开启"
            case .poweredOff: self.status = "蓝牙已关闭"; self.scanning = false
            default: break
            }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        Task { @MainActor in if !self.devices.contains(where: { $0.identifier == peripheral.identifier }) { self.devices.append(peripheral) } }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([CBUUID(string: AnkerProtocol.serviceUUID)])
    }
    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.connecting = false; self.connected = false
            self.status = "连接失败：\(error?.localizedDescription ?? "未知错误")"
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.connected = false; self.connecting = false; self.handshakeStarted = false
            self.authenticated = false; self.writeChar = nil
            self.pollTimer?.invalidate()
            if self.pendingReconnect {
                self.pendingReconnect = false
                self.status = "登录成功，正在用真实身份重新握手"
                self.connect(peripheral)
            } else {
                self.status = "已断开"
            }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for s in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: s) }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            for ch in service.characteristics ?? [] {
                if ch.uuid == CBUUID(string: AnkerProtocol.writeUUID) { self.writeChar = ch }
                if ch.uuid == CBUUID(string: AnkerProtocol.notifyUUID) { peripheral.setNotifyValue(true, for: ch) }
            }
            if self.writeChar != nil { self.startHandshake() } else { self.status = "未找到写入特征"; self.connecting = false }
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let v = characteristic.value else { return }
        Task { @MainActor in self.handleNotify(v) }
    }
}
