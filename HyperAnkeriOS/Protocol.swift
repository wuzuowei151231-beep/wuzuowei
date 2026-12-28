import Foundation
import CryptoKit

// FF09 framing recovered from HyperAnker 0.2.1 APK (classes.dex strings/bytecode)
// Frame: FF 09 | totalLen LE16 | pattern(03 00 group) | command BE16 | payload | XOR checksum
// group: 0x01 = negotiation（握手）, 0x0F = session（0x02xx 业务命令）。
// 之前所有帧都发 group=0x01：0x0200 读还能回，但 0x020A bind 无响应、
// 0x020B trigger 回状态 04、模式写命令不生效，充电头屏幕显示连接失败。
// Encrypted: command |= 0x4000, payload = AES-128-GCM(TLVs) ciphertext||tag(16)
// AAD = 3322110077665544bbaa9988ffeeddcc
enum AnkerProtocol {
    static let serviceUUID = "8C850001-0302-41C5-B46E-CF057C562025"
    static let writeUUID   = "8C850002-0302-41C5-B46E-CF057C562025"
    static let notifyUUID  = "8C850003-0302-41C5-B46E-CF057C562025"
    static let advUUID     = "0000FF09-0000-1000-8000-00805F9B34FB"
    static let negotiationGroup: UInt8 = 0x01
    static let sessionGroup: UInt8 = 0x0F
    /// 0x02xx 起是 session 组，其余（握手 0x0001…0x0029）是 negotiation 组
    static func group(for command: UInt16) -> UInt8 {
        command >= 0x0200 ? sessionGroup : negotiationGroup
    }
    static let aad = Data(hex: "3322110077665544bbaa9988ffeeddcc")
    // Initial (pre-ECDH) session constants embedded in APK Lvf1.<clinit>
    static let initialKey   = Data(hex: "b8ff7422955d4eb6d554a2c470280559")
    static let initialNonce = Data(hex: "6ba3e3f2f3a60f2971ce5d1f")
    // 0x0027 A3 password blob embedded in APK Ls01.<clinit> (20 bytes)
    static let authPassword = Data(hex: "b092f8a4e3f8268d7b0dc9d5d3e8d0b9d10dedbd")

    static func tlv(_ tag: UInt8, _ value: Data) -> Data {
        let v = value.prefix(255)
        return Data([tag, UInt8(v.count)]) + v
    }
    static func tlvU8(_ tag: UInt8, _ v: UInt8) -> Data { tlv(tag, Data([v])) }
    static func tlvTimestamp() -> Data {
        var t = UInt32(Date().timeIntervalSince1970).littleEndian
        return tlv(0xA1, Data(bytes: &t, count: 4))
    }
    // Typed wrappers used by official/HyperAnker writes: A1=0x21 marker, FE=timestamp
    static func actionPayload(_ extra: Data) -> Data {
        tlv(0xA1, Data([0x21])) + extra + tlv(0xFE, timestampData())
    }
    static func timestampData() -> Data {
        var t = UInt32(Date().timeIntervalSince1970).littleEndian
        return Data(bytes: &t, count: 4)
    }

    static func frame(command: UInt16, payload: Data) -> Data {
        let payload = payload.prefix(65000) // 防 total 超 UInt16 时 UInt8(total>>8) 溢出闪退
        var body = Data([0xFF, 0x09])
        let total = 2 + 2 + 3 + 2 + payload.count + 1
        body.append(UInt8(total & 0xFF)); body.append(UInt8(total >> 8))
        // command 已带 0x4000 加密位，按逻辑 opcode 判组别
        body.append(contentsOf: [0x03, 0x00, group(for: command & ~0x4000)])
        body.append(UInt8(command >> 8)); body.append(UInt8(command & 0xFF))
        body.append(payload)
        body.append(body.reduce(0) { $0 ^ $1 })
        return body
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB88320 & (0 &- (crc & 1))) }
        }
        return crc ^ 0xFFFFFFFF
    }

    struct ParsedFrame { let command: UInt16; let payload: Data }
    static func parse(_ data: Data) -> ParsedFrame? {
        // Data 切片的 startIndex 可能非 0，先转数组再按 0 下标读，避免越界闪退
        let b = [UInt8](data)
        guard b.count >= 10, b[0] == 0xFF, b[1] == 0x09 else { return nil }
        let total = Int(b[2]) | Int(b[3]) << 8
        guard total == b.count, b.dropLast().reduce(0) { $0 ^ $1 } == b.last else { return nil }
        let cmd = UInt16(b[7]) << 8 | UInt16(b[8])
        return ParsedFrame(command: cmd, payload: Data(b[9..<(b.count - 1)]))
    }

    static func parseTLVs(_ data: Data) -> [UInt8: Data] {
        // 设备响应在 TLV 前带 1 字节状态码（0x00=成功，如 0x0021 回
        // 00 A1 40 <64B公钥>）；不跳过它会把 00 当 tag、A1 当长度，
        // 整个 TLV 列表解析失败。先按无状态码严格解析，失败再跳 1 字节。
        let b = [UInt8](data)
        func strict(from offset: Int) -> [UInt8: Data]? {
            var out: [UInt8: Data] = [:]; var i = offset
            while i < b.count {
                guard i + 2 <= b.count else { return nil }
                let tag = b[i]; let len = Int(b[i + 1])
                guard i + 2 + len <= b.count else { return nil }
                out[tag] = Data(b[(i + 2)..<(i + 2 + len)])
                i += 2 + len
            }
            return out
        }
        if let fields = strict(from: 0), !fields.isEmpty { return fields }
        return strict(from: 1) ?? [:]
    }
}

struct SessionCrypto {
    var key: Data
    var nonce: Data
    static let initial = SessionCrypto(key: AnkerProtocol.initialKey, nonce: AnkerProtocol.initialNonce)

    func encrypt(_ plaintext: Data) throws -> Data {
        let sealed = try AES.GCM.seal(plaintext,
            using: SymmetricKey(data: key),
            nonce: AES.GCM.Nonce(data: nonce),
            authenticating: AnkerProtocol.aad)
        return sealed.ciphertext + sealed.tag
    }
    func decrypt(_ ciphertextAndTag: Data) throws -> Data {
        guard ciphertextAndTag.count > 16 else { throw CryptoError.tooShort }
        let ct = ciphertextAndTag.dropLast(16), tag = ciphertextAndTag.suffix(16)
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ct, tag: tag)
        return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: AnkerProtocol.aad)
    }
    enum CryptoError: Error { case tooShort }
}

extension Data {
    init(hex: String) {
        var d = Data(); var idx = hex.startIndex
        while let next = hex.index(idx, offsetBy: 2, limitedBy: hex.endIndex) {
            d.append(UInt8(hex[idx..<next], radix: 16) ?? 0); idx = next
        }
        self = d
    }
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
