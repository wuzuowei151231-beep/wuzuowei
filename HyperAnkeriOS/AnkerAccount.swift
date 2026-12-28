import Foundation
import CryptoKit
import Security

// Anker 账号短信登录，接口与参数还原自 HyperAnker 0.2.1 APK
// (Lv.o 发验证码 / Lj0.o 登录 / Lk8.p 请求头与错误处理 / Lhg.c 生成 EC 公钥)
@MainActor
final class AnkerAccount: ObservableObject {
    @Published var phone = ""
    @Published var code = ""
    @Published var busy = false
    @Published var sendingCode = false
    @Published var message = ""
    @Published var countdown = 0
    @Published var userId: String = KeychainStore.load("user_id") ?? ""
    @Published var authToken: String = KeychainStore.load("auth_token") ?? ""

    var loggedIn: Bool { userId.count == 40 && !authToken.isEmpty }

    private let base = "https://aiot-api-cn.anker.com.cn" // 区域 CN (Lwg.g)
    private var timer: Timer?

    func sendCode() {
        let phone = phone.trimmingCharacters(in: .whitespaces)
        guard !phone.isEmpty else { message = "请先填写手机号。"; return }
        guard phone.allSatisfy({ $0.isNumber }) else { message = "手机号包含非法字符"; return }
        guard phone.count >= 11 else { message = "手机号位数不足"; return }
        sendingCode = true; message = ""
        Task {
            do {
                _ = try await post(path: "/passport/phone_verification_code", body: [
                    "ab": "CN",
                    "phone_number": phone,
                    "phone_code": "86",
                    "kind": "login",
                ])
                message = "验证码已发送，请查收短信"
                startCountdown()
            } catch {
                message = "验证码发送失败：\(error.localizedDescription)"
            }
            sendingCode = false
        }
    }

    func login(onSuccess: @escaping (String) -> Void) {
        let phone = phone.trimmingCharacters(in: .whitespaces)
        let code = code.trimmingCharacters(in: .whitespaces)
        guard !phone.isEmpty, !code.isEmpty else { message = "请填写手机号和短信验证码。"; return }
        guard code.allSatisfy({ $0.isNumber }) else { message = "验证码只能是数字"; return }
        guard (4...8).contains(code.count) else { message = "验证码长度应为 4–8 位"; return }
        busy = true; message = ""
        Task {
            do {
                // client_secret_info.public_key = 04 || X(32) || Y(32) 的十六进制 (Lhg.c)
                let priv = P256.KeyAgreement.PrivateKey()
                let pubHex = (Data([0x04]) + priv.publicKey.rawRepresentation).hexString
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let tzOffsetMs = Int64(TimeZone.current.secondsFromGMT() * 1000)
                let json = try await post(path: "/passport/phone_verification_login", body: [
                    "ab": "CN",
                    "client_secret_info": ["public_key": pubHex],
                    "enc": 0,
                    "phone_number": phone,
                    "phone_code": "86",
                    "verify_code": code,
                    "kind": "login",
                    "time_zone": tzOffsetMs,
                    "transaction": String(nowMs),
                ])
                let data = json["data"] as? [String: Any]
                let uid = (data?["user_id"] as? String) ?? (data?["uid"] as? String) ?? ""
                let token = (data?["auth_token"] as? String) ?? ""
                guard uid.count == 40, uid.allSatisfy({ $0.isHexDigit }) else {
                    throw AccountError.text("登录成功但没有返回有效的用户 ID。")
                }
                guard !token.isEmpty else {
                    throw AccountError.text("登录成功但没有返回会话令牌。")
                }
                userId = uid; authToken = token
                KeychainStore.save("user_id", uid)
                KeychainStore.save("auth_token", token)
                UserDefaults.standard.set(uid, forKey: "user_id")
                message = "登录成功，正在用真实身份重新握手"
                onSuccess(uid)
            } catch {
                message = "登录失败：\(error.localizedDescription)"
            }
            busy = false
        }
    }


    // MARK: - 云端屏保图库（官方 App 的 8 张照片存在 Anker 云端，充电器只存 4 张像素）
    struct CloudScreensaver: Identifiable {
        let id: Int; let seq: Int; let name: String; let hash: UInt32; let imageURL: String
    }
    @Published var cloudGallery: [CloudScreensaver] = []
    @Published var galleryMessage = ""
    @Published var galleryLoading = false

    func fetchGallery(serial: String) {
        guard loggedIn else { galleryMessage = "登录后可查看云端屏保图库"; return }
        guard !serial.isEmpty else { galleryMessage = "先连接一次充电器，拿到序列号再拉图库"; return }
        galleryLoading = true; galleryMessage = ""
        Task {
            do {
                let json = try await post(path: "/mini_power/v1/app/style/get_manual_clock_screensavers",
                                          body: ["sn": serial], authenticated: true)
                let list = ((json["data"] as? [String: Any])?["list"] as? [[String: Any]]) ?? []
                cloudGallery = list.compactMap { item in
                    guard let id = (item["id"] as? NSNumber)?.intValue else { return nil }
                    let hashStr = (item["hash_code"] as? String) ?? "0"
                    let hash = UInt32(hashStr.replacingOccurrences(of: "0x", with: ""), radix: 16) ?? 0
                    return CloudScreensaver(id: id,
                        seq: (item["seq"] as? NSNumber)?.intValue ?? 0,
                        name: (item["name"] as? String) ?? "",
                        hash: hash,
                        imageURL: (item["img_url"] as? String) ?? "")
                }.sorted { $0.seq < $1.seq }
                galleryMessage = cloudGallery.isEmpty ? "云端图库为空" : "云端共 \(cloudGallery.count) 张，点一张切换（充电器内只存 4 张像素，不在机内的需在官方 App 重新推送）"
            } catch {
                galleryMessage = "图库拉取失败：\(error.localizedDescription)"
            }
            galleryLoading = false
        }
    }

    // MARK: - 协议管理云端（对照原版 HyperAnker：get/set_port_protocol_status）
    static let cloudProtocolNames = ["UFCS", "SCP", "PD 12V", "5-11V PPS", "5-16V PPS", "4.5-21V PPS", "支持小米澎湃秒充"]
    @Published var protocolCloudMessage = ""

    func fetchProtocolMasks(serial: String, completion: @escaping ([UInt16]?) -> Void) {
        guard loggedIn, !serial.isEmpty else { completion(nil); return }
        Task {
            do {
                let json = try await post(path: "/mini_power/v1/app/setting/get_port_protocol_status",
                                          body: ["device_sn": serial, "version": "v1.1.1"], authenticated: true)
                completion(Self.parseProtocolMasks(json))
            } catch {
                protocolCloudMessage = "云端协议状态拉取失败：\(error.localizedDescription)"
                completion(nil)
            }
        }
    }
    static func parseProtocolMasks(_ json: [String: Any]) -> [UInt16]? {
        func masks(from list: [[String: Any]]) -> [UInt16]? {
            var out: [UInt16] = []
            for item in list {
                if let tlv = item["tlv"] as? [Any], let first = tlv.first as? NSNumber {
                    out.append(UInt16(clamping: first.intValue)); continue
                }
                if let mask = item["mask"] as? NSNumber {
                    out.append(UInt16(clamping: mask.intValue)); continue
                }
                // protocols:[{list:[{name,status}]}] 按位拼
                var m: UInt16 = 0; var found = false
                if let protos = item["protocols"] as? [[String: Any]] {
                    for group in protos {
                        if let entries = group["list"] as? [[String: Any]] {
                            for (i, e) in entries.enumerated() where i < 7 {
                                found = true
                                if ((e["status"] as? NSNumber)?.intValue ?? 0) != 0 { m |= (1 << i) }
                            }
                        }
                    }
                }
                if found { out.append(m) }
            }
            return out.count >= 3 ? Array(out.prefix(3)) : nil
        }
        if let data = json["data"] as? [String: Any] {
            if let list = data["port_list"] as? [[String: Any]], let m = masks(from: list) { return m }
            if let list = data["list"] as? [[String: Any]], let m = masks(from: list) { return m }
        }
        if let list = json["data"] as? [[String: Any]], let m = masks(from: list) { return m }
        return nil
    }
    func saveProtocolMasks(serial: String, masks: [UInt16]) {
        guard loggedIn, !serial.isEmpty else {
            protocolCloudMessage = "未登录，协议只写充电器、未同步云端"; return
        }
        let portList: [[String: Any]] = (0..<3).map { i in
            let entries: [[String: Any]] = Self.cloudProtocolNames.enumerated().map { bit, name in
                ["name": name, "status": (masks[i] >> bit) & 1]
            }
            return ["title": "C\(i + 1)", "ports": ["C\(i + 1)"],
                    "protocols": [["subTitle": "C\(i + 1)", "range": "C\(i + 1)", "list": entries]],
                    "tlv": [Int(masks[i])]]
        }
        Task {
            do {
                _ = try await post(path: "/mini_power/v1/app/setting/set_port_protocol_status",
                                   body: ["device_sn": serial, "port_list": portList,
                                          "type": "ports", "version": "v1.1.1"], authenticated: true)
                protocolCloudMessage = "云端协议状态已同步"
            } catch {
                protocolCloudMessage = "云端协议同步失败：\(error.localizedDescription)"
            }
        }
    }

    func logout() {
        userId = ""; authToken = ""; code = ""
        KeychainStore.delete("user_id"); KeychainStore.delete("auth_token")
        UserDefaults.standard.removeObject(forKey: "user_id")
        message = "已退出登录"
    }

    private func startCountdown() {
        countdown = 60
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.countdown > 0 { self.countdown -= 1 }
                if self.countdown == 0 { self.timer?.invalidate() }
            }
        }
    }

    // 请求头与 Lk8.p 一致
    private func post(path: String, body: [String: Any], authenticated: Bool = false) async throws -> [String: Any] {
        guard let url = URL(string: base + path) else { throw AccountError.text("网络错误") }
        var req = URLRequest(url: url, timeoutInterval: 25)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("anker_power", forHTTPHeaderField: "app-name")
        req.setValue("3.22.2", forHTTPHeaderField: "app-version")
        req.setValue("iOS", forHTTPHeaderField: "os-type")
        req.setValue("PHONE", forHTTPHeaderField: "model-type")
        req.setValue("CN", forHTTPHeaderField: "country")
        req.setValue("zh", forHTTPHeaderField: "language")
        req.setValue("ktor-client", forHTTPHeaderField: "user-agent")
        if authenticated {
            req.setValue(authToken, forHTTPHeaderField: "x-auth-token")
            req.setValue(userId, forHTTPHeaderField: "uid")
            let md5 = Insecure.MD5.hash(data: Data(userId.utf8)).map { String(format: "%02x", $0) }.joined()
            req.setValue(md5, forHTTPHeaderField: "gtoken")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw AccountError.text("网络请求失败：\(error.localizedDescription)")
        }
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        if http == 401 { throw AccountError.text("Anker 登录已过期或被拒绝。") }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AccountError.text("Anker 云端返回了无法解析的响应。")
        }
        let codeNum = (json["code"] as? NSNumber)?.intValue ?? (json["status"] as? NSNumber)?.intValue
        if let codeNum, codeNum != 0 {
            let msg = (json["msg"] as? String) ?? ""
            throw AccountError.text(Self.mapError(code: codeNum, msg: msg))
        }
        if !(200..<300).contains(http) {
            throw AccountError.text("Anker 云端请求失败（HTTP \(http)）")
        }
        return json
    }

    // 错误文案映射与 Lk8.d 一致
    private static func mapError(code: Int, msg: String) -> String {
        switch code {
        case 100053:
            return "验证码发送受限（服务端：\(msg) / code 100053）。同一出口 IP 当日短信额度用尽，请换网络（如关闭 VPN / 用移动数据）或次日再试。"
        default:
            if msg.contains("频繁") || msg.contains("限流") {
                return "登录过于频繁，服务端限流（\(msg)）。请稍后再试。"
            }
            return msg.isEmpty ? "Anker 云端返回 \(code)" : msg
        }
    }

    enum AccountError: LocalizedError {
        case text(String)
        var errorDescription: String? { if case .text(let s) = self { return s }; return nil }
    }
}

enum KeychainStore {
    static func save(_ key: String, _ value: String) {
        delete(key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecValueData as String: Data(value.utf8),
        ]
        SecItemAdd(query as CFDictionary, nil)
    }
    static func load(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func delete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
