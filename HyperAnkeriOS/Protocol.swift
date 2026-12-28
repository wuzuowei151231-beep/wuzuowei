import Foundation
import CryptoKit

// FF09 framing recovered from HyperAnker 0.2.1 APK (classes.dex strings/bytecode)
// Frame: FF 09 | totalLen LE16 | pattern(03 00 01) | command BE16 | payload | XOR checksum
// Encrypted: command |= 0x4000, payload = AES-128-GCM(TLVs) ciphertext||tag(16)
// AAD = 3322110077665544bbaa9988ffeeddcc
enum AnkerProtocol {
    static let serviceUUID = "8C850001-0302-41C5-B46E-CF057C562025"
    static let writeUUID   = "8C850002-0302-41C5-B46E-CF057C562025"
    static let notifyUUID  = "8C850003-0302-41C5-B46E-CF057C562025"
    static let advUUID     = "0000FF09-0000-1000-8000-00805F9B34FB"
    static let pattern: [UInt8] = [0x03, 0x00, 0x01]
    static let aad = Data(hex: "3322110077665544bbaa9988ffeeddcc")
    // Initial (pre-ECDH) session constants embedded in APK Lvf1.<clinit>
    static let initialKey   = Data(hex: "b8ff7422955d4eb6d554a2c470280559")
    static let initialNonce = Data(hex: "6ba3e3f2f3a60f2971ce5d1f")
    // 0x0027 A3 password blob embedded in APK Ls01.<clinit> (20 bytes)
    static let authPassword = Data(hex: "b092f8a4e3f8268d7b0dc9d5d3e8d0b9d10dedbd")

    static func tlv(_ tag: UInt8, _ value: Data) -> Data {
        precondition(value.count < 256)
        return Data([tag, UInt8(value.count)]) + value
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
        var body = Data([0xFF, 0x09])
        let total = 2 + 2 + 3 + 2 + payload.count + 1
        body.append(UInt8(total & 0xFF)); body.append(UInt8(total >> 8))
        body.append(contentsOf: pattern)
        body.append(UInt8(command >> 8)); body.append(UInt8(command & 0xFF))
        body.append(payload)
        body.append(body.reduce(0) { $0 ^ $1 })
        return body
    }

    struct ParsedFrame { let command: UInt16; let payload: Data }
    static func parse(_ data: Data) -> ParsedFrame? {
        guard data.count >= 10, data[0] == 0xFF, data[1] == 0x09 else { return nil }
        let total = Int(data[2]) | Int(data[3]) << 8
        guard total == data.count, data.dropLast().reduce(0) { $0 ^ $1 } == data.last else { return nil }
        let cmd = UInt16(data[7]) << 8 | UInt16(data[8])
        return ParsedFrame(command: cmd, payload: data.subdata(in: 9..<(data.count - 1)))
    }

    static func parseTLVs(_ data: Data) -> [UInt8: Data] {
        var out: [UInt8: Data] = [:]; var i = 0
        while i + 2 <= data.count {
            let tag = data[i]; let len = Int(data[i + 1])
            guard i + 2 + len <= data.count else { break }
            out[tag] = data.subdata(in: (i + 2)..<(i + 2 + len))
            i += 2 + len
        }
        return out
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
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            d.append(UInt8(hex[idx..<next], radix: 16) ?? 0); idx = next
        }
        self = d
    }
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
