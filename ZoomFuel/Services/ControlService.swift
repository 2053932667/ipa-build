import Foundation
import Security

struct ControlOutcome {
    var ok: Bool
    var taskId: String?
    var status: String
    var code: String
    var message: String
    /// 服务端回包原文，失败时直接给用户看，省得再猜
    var raw: String = ""
}

/// 云端车控。三步顺序不能乱：createPinVerifyCode → security/key → execute
struct ControlService {
    let api = ApiClient.shared

    // MARK: - 下发

    func send(cloud: String,
              params: [String: String] = [:],
              jsonParams: [String: Any] = [:],
              pin: String? = nil,
              token: String,
              carId: String,
              phone: String,
              deviceId: String) async throws -> ControlOutcome {

        // 1) 建校验会话（漏了必 40008）
        let pinVerify = try await createPinVerify(token: token, carId: carId)

        // 2) 取公钥（服务端每次新签发，所以必须紧挨着 execute，不能缓存）
        let key = try await publicKey(token: token, carId: carId, mobile: phone)
        let limit = Identity.oaepLimit(keyBits: RSATool.keyBits(key))

        // 3) 组内层 JSON —— 严格照官方 CloudControlImpl.sendV4：
        //    密文里只放 cmd / type / pin / deviceId / pinVerifyCode（外加 ENCRYPT_KEYS 四个键，
        //    有就带）。业务参数（taskId/airTemperature/timeHour/weeks 等）一律不进密文，
        //    只平铺到表单。RSA-OAEP-SHA256 在 2048 位 key 下明文上限 190 字节，
        //    r58 把 5 个预约参数塞进密文导致 277 字节直接超长抛错，这就是「没拿到回包」的根因。
        var inner: [String: Any] = ["cmd": cloud, "type": cloud,
                                    "pin": pin ?? "", "deviceId": deviceId]
        if !pinVerify.isEmpty { inner["pinVerifyCode"] = pinVerify }
        for k in Self.encryptKeys {
            if let v = params[k], !v.isEmpty { inner[k] = v }
            else if let v = jsonParams[k] { inner[k] = v }
        }

        var plain = try compactJSON(inner)
        // 超长先丢 pin（type 绝不能省，省了回 code=10）
        if plain.data(using: .utf8)!.count > limit, inner["pin"] != nil {
            inner.removeValue(forKey: "pin")
            plain = try compactJSON(inner)
        }
        if plain.data(using: .utf8)!.count > limit {
            throw ApiError(code: "OAEP",
                           message: "密文明文 \(plain.data(using: .utf8)!.count) 字节，超过上限 \(limit)")
        }
        guard let cipher = RSATool.encrypt(plain, with: key) else {
            throw ApiError(code: "RSA", message: "加密失败")
        }

        var fields = ["s": cipher, "carId": carId, "token": token, "isNev": "0"]
        // 官方把业务参数平铺成表单字段（putIfAbsent，不覆盖 s/carId/token/isNev），
        // 服务端从表单读业务参数、从密文读指令与凭据。
        for (k, v) in Self.formArgs(params: params, jsonParams: jsonParams) { fields[k] = v }
        let resp = try await api.postForm("/app-third/api/v4/control/execute", fields: fields)

        let code = controlCode(resp)
        guard code == "0" else {
            return ControlOutcome(ok: false, taskId: nil, status: "",
                                  code: code,
                                  message: controlMessage(resp) ?? "下发失败",
                                  raw: rawJSON(resp))
        }
        let d = unwrap(resp)
        return ControlOutcome(ok: true,
                              taskId: d.str("taskId") ?? d.str("task_id") ?? resp.str("taskId"),
                              status: d.str("handleStatus") ?? "Initialized",
                              code: "0",
                              message: controlMessage(resp) ?? "指令发送成功",
                              raw: rawJSON(resp))
    }

    /// 官方 ENCRYPT_KEYS：只有这四个键允许进密文（CloudControlImpl 第 9 行）
    static let encryptKeys: Set<String> = ["wifiPassword", "appId", "random", "timestamp"]
    /// 官方 LOCAL_ONLY_KEYS：只走蓝牙、永不发云端的键
    static let localOnlyKeys: Set<String> = ["sts", "lv", "lf", "rf", "v"]

    /// 平铺到表单的业务参数（去掉协议自带键与本地专用键，避免覆盖 s/carId/token）
    static func formArgs(params: [String: String], jsonParams: [String: Any]) -> [String: String] {
        let reserved: Set<String> = ["s", "carId", "token", "isNev",
                                     "cmd", "type", "deviceId", "pin", "pinVerifyCode"]
        var out: [String: String] = [:]
        for (k, v) in params where !v.isEmpty && !reserved.contains(k) && !localOnlyKeys.contains(k) {
            out[k] = v
        }
        for (k, v) in jsonParams where !reserved.contains(k) && !localOnlyKeys.contains(k) {
            if let s = v as? String, s.isEmpty { continue }
            out[k] = "\(v)"
        }
        return out
    }

    // MARK: - 回执

    /// 非终态（服务端把 Running 拼成了 Runing）
    private let inFlight: Set<String> = ["", "initialized", "runing", "running", "sending"]

    func result(taskId: String, token: String, carId: String) async throws -> ControlOutcome {
        let resp = try await api.postForm("/app-third/api/control-result/get-control-result",
                                          fields: ["token": token, "carId": carId, "id": taskId])
        let d = unwrap(resp)
        let status = d.str("handleStatus") ?? ""
        let hcode = d.str("handleCode") ?? ""
        let desc = d.str("handleDesc") ?? d.str("desc") ?? controlMessage(resp) ?? ""
        let lower = status.lowercased()
        let ok = !inFlight.contains(lower)
            && (lower.contains("success") || lower.contains("completed")
                || desc.contains("成功") || desc.contains("已处于"))
        return ControlOutcome(ok: ok, taskId: taskId, status: status, code: hcode,
                              message: desc, raw: rawJSON(d))
    }

    /// 轮询到终态。execute 后 2 秒采样几乎必然still Runing，所以要等。
    func waitResult(taskId: String, token: String, carId: String,
                    timeout: TimeInterval = 45) async -> ControlOutcome {
        let deadline = Date().addingTimeInterval(timeout)
        var last = ControlOutcome(ok: false, taskId: taskId, status: "Initialized", code: "", message: "")
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if let r = try? await result(taskId: taskId, token: token, carId: carId) {
                last = r
                if !inFlight.contains(r.status.lowercased()) { return r }
            }
        }
        if last.status.isEmpty { last.status = "Timeout" }
        return last
    }

    // MARK: - 设备登记（1005 / 1004）

    /// 控车风险短信。新设备第一次控车前必须发一次，验证码 5 分钟有效。
    func sendBindSms(token: String, carId: String, phone: String) async throws -> JSONObject {
        try await api.postForm("/app-third/api/code/sms",
                               fields: ["token": token, "carId": carId, "mobile": phone])
    }

    /// 把当前设备登记成「常用设备」。
    /// deviceId 要和 execute 里用的是同一个，且必须 RSA-OAEP-SHA256 加密后 base64。
    /// type 是服务端要求的风险类型，不是错误码：1005→"1"，1004→"0"，传错永远回 1005。
    func bindDevice(token: String,
                    carId: String,
                    phone: String,
                    code: String,
                    deviceId: String,
                    type: String) async throws -> ControlOutcome {
        let key = try await publicKey(token: token, carId: carId, mobile: phone)
        guard let enc = RSATool.encrypt(deviceId, with: key) else {
            throw ApiError(code: "RSA", message: "deviceId 加密失败")
        }
        let resp = try await api.postForm("/app-third/api/v4/control/auth", fields: [
            "token": token,
            "carId": carId,
            "verifyCode": code,
            "deviceId": enc,
            "type": type,
        ])
        let codeStr = codeString(resp)
        let ok = codeStr == "0" || codeStr == "200" || (resp["success"] as? Bool == true)
        return ControlOutcome(ok: ok, taskId: nil, status: "",
                              code: codeStr,
                              message: resp.str("msg") ?? (ok ? "设备已登记" : "登记失败"))
    }

    // MARK: - 底层

    private func createPinVerify(token: String, carId: String) async throws -> String {
        let resp = try await api.postForm("/app-third/api/control/createPinVerifyCode",
                                          fields: ["token": token, "carId": carId])
        let d = unwrap(resp)
        if let s = d.str("pinVerifyCode") ?? d.str("verifyCode") { return s }
        if let s = resp.str("pinVerifyCode") ?? resp.str("verifyCode") { return s }
        // 实测常见形态是 data 直接就是 "<id>::<hash>" 字符串
        if let s = resp["data"] as? String, !s.isEmpty { return s }
        return ""
    }

    private func publicKey(token: String, carId: String, mobile: String) async throws -> SecKey {
        let resp = try await api.get("/app-third/api/v2/security/key",
                                     query: ["token": token, "carId": carId, "mobile": mobile])
        // 公钥在 data 字符串本身（不是 data.publicKey），这是踩过的坑
        var cand: String?
        if let s = resp["data"] as? String { cand = s }
        else if let d = resp["data"] as? JSONObject { cand = d.str("publicKey") ?? d.str("pubKey") }
        if cand == nil { cand = resp.str("publicKey") ?? resp.str("pubKey") }
        guard let b64 = cand, b64.count > 100, let key = RSATool.publicKey(base64: b64) else {
            throw ApiError(code: "KEY", message: "没拿到控车公钥")
        }
        return key
    }

    private func compactJSON(_ dict: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}