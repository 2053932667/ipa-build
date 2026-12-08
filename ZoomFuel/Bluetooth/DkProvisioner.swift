import Foundation

/// 数字钥匙下载。链路与 apk 的 AndroidBleKeyGateway.downloadKey 完全一致：
/// 1) GET /app-third/api/v2/security/key?token=&carId=  → 服务端 RSA 公钥（PEM/base64）
/// 2) POST /app-third/api/dk/key/register               → publicKeyId
/// 3) POST /app-third/api/dk/key/get-share-record       → unDownloadInfos 里挑 recordId
///    （挑不到再 POST /dk/key/query-key 的 keys）
/// 4) POST /app-third/api/dk/key/download-share-key     → bleMac + cardInfoEnc + dkeyEnc
///
/// 关键点：这 4 个 POST 都**不是**普通表单。APK 的 postDk 只发两个字段：
///   token 与 s，s = RSA_PKCS1( compactJson( signedParams(params) ) )，用服务端公钥加密。
/// 之前把参数平铺成表单字段，服务端直接回 40008 系统服务异常。
struct DkProvisioner {
    let api = ApiClient.shared
    let appId = Identity.dkAppId

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func provision(token: String, carId: String, userId: String) async throws -> DkKeyStore.Stored {
        guard !token.isEmpty, !carId.isEmpty else {
            throw Failure(message: "未登录或未绑定车辆，无法下载钥匙")
        }
        let store = DkKeyStore.shared
        guard let priv = store.privateKey(),
              let pubBase64 = store.publicKeyBase64(),
              let fingerprint = store.publicKeyFingerprint() else {
            throw Failure(message: "本机 RSA 密钥生成失败（Keychain）")
        }
        let deviceId = DeviceIdentity.currentOrCreate()

        // 1) 服务端公钥
        let keyResp = try await api.get("/app-third/api/v2/security/key",
                                        query: ["token": token, "carId": carId])
        let keyText = unwrap(keyResp).str("publicKey")
            ?? unwrap(keyResp).str("pubKey")
            ?? keyResp.str("publicKey")
            ?? keyResp.str("pubKey")
            ?? dataText(keyResp)
        guard !keyText.isEmpty, let serverKey = DkCrypto.serverKey(keyText) else {
            throw Failure(message: "没拿到数字钥匙服务端公钥 code=\(codeString(keyResp)) \(msg(of: keyResp))")
        }

        // 2) publicKeyId：本地缓存优先，否则注册（APK 用 md5(SPKI)[8..24] 当缓存键）
        let cacheKey = pkCacheKey(fingerprint, userId: userId)
        var publicKeyId = UserDefaults.standard.string(forKey: cacheKey) ?? ""
        if publicKeyId.isEmpty {
            publicKeyId = try await register(token: token, userId: userId, publicKey: pubBase64,
                                             deviceId: deviceId, serverKey: serverKey,
                                             priv: priv, cacheKey: cacheKey)
        }

        // 3) recordId
        guard let recordId = try await findRecord(token: token, carId: carId, userId: userId,
                                                  deviceId: deviceId, serverKey: serverKey, priv: priv) else {
            throw Failure(message: "云端没有可下载的数字钥匙记录（先在官方 App 激活数字钥匙，并确认它分享给了这个账号）")
        }

        // 4) 下载。验签口径按变体重试：v0 裸摘要（APK 的 NONEwithRSA）→ v1 摘要带 DigestInfo
        //    （服务端若用 SHA256withRSA 校验）→ v2 对签名参数的紧凑 JSON 取摘要
        var lastError = Failure(message: "数字钥匙下载失败")
        var tried: [String] = []
        for mode in 0...3 {
            do {
                let stored = try await download(token: token, carId: carId, userId: userId,
                                                publicKeyId: publicKeyId, recordId: recordId,
                                                serverKey: serverKey, priv: priv, signMode: mode)
                UserDefaults.standard.set(mode, forKey: "zoom.ble.signmode")
                return stored
            } catch let err as Failure {
                lastError = err
                tried.append("v\(mode)")
                guard err.message.contains("验签") || err.message.contains("签名") else { throw err }
            }
        }
        throw Failure(message: "\(lastError.message)（已尝试签名变体 \(tried.joined(separator: "/"))）")
    }

    // MARK: - 四个 DK 接口

    private func register(token: String, userId: String, publicKey: String, deviceId: String,
                          serverKey: SecKey, priv: SecKey, cacheKey: String) async throws -> String {
        let params: [String: String] = [
            "appId": appId,
            "userId": userId,
            "publicKey": publicKey,
            "algorithm": "RSA",
            "deviceId": deviceId,
        ]
        let resp = try await postDk("/app-third/api/dk/key/register", token: token,
                                    serverKey: serverKey, params: params, priv: priv)
        let d = unwrap(resp)
        let pkid = d.str("publicKeyId") ?? d.str("id")
            ?? resp.str("publicKeyId") ?? resp.str("id") ?? dataText(resp)
        guard !pkid.isEmpty else {
            throw Failure(message: "注册公钥未返回 publicKeyId：code=\(codeString(resp)) \(msg(of: resp))")
        }
        UserDefaults.standard.set(pkid, forKey: cacheKey)
        return pkid
    }

    private func findRecord(token: String, carId: String, userId: String, deviceId: String,
                            serverKey: SecKey, priv: SecKey) async throws -> String? {
        var recordId = ""
        let shareParams: [String: String] = ["appId": appId, "carId": carId]
        if let resp = try? await postDk("/app-third/api/dk/key/get-share-record", token: token,
                                        serverKey: serverKey, params: shareParams, priv: priv) {
            let d = unwrap(resp)
            let infos = d.arr("unDownloadInfos") ?? d.arr("keys") ?? []
            recordId = pickRecord(infos, userId: userId)
        }
        if recordId.isEmpty {
            let queryParams: [String: String] = [
                "carId": carId, "appId": appId, "deviceId": deviceId, "userId": userId,
            ]
            if let resp = try? await postDk("/app-third/api/dk/key/query-key", token: token,
                                            serverKey: serverKey, params: queryParams, priv: priv) {
                let keys = unwrap(resp).arr("keys") ?? []
                recordId = keys.first { !($0.str("recordId") ?? "").isEmpty }?.str("recordId") ?? ""
            }
        }
        return recordId.isEmpty ? nil : recordId
    }

    private func download(token: String, carId: String, userId: String, publicKeyId: String,
                          recordId: String, serverKey: SecKey, priv: SecKey,
                          signMode: Int) async throws -> DkKeyStore.Stored {
        let params: [String: String] = [
            "userId": userId,
            "publicKeyId": publicKeyId,
            "recordId": recordId,
            "protocolType": "1",
        ]
        let resp = try await postDk("/app-third/api/dk/key/download-share-key", token: token,
                                    serverKey: serverKey, params: params, priv: priv,
                                    signMode: signMode)
        let d = unwrap(resp)
        var mac = d.str("bleMac") ?? d.str("mac") ?? d.str("macAddress") ?? d.str("bluetoothMac") ?? ""
        if mac.isEmpty {
            mac = deepStr(d, keys: ["bleMac", "mac", "macAddress", "bluetoothMac"]) ?? ""
        }
        guard !mac.isEmpty else { throw Failure(message: "下载成功但未返回蓝牙 MAC") }
        let cardInfoEnc = d.str("cardInfoEnc") ?? ""
        let dkeyEnc = d.str("dkeyEnc") ?? ""
        guard !cardInfoEnc.isEmpty, !dkeyEnc.isEmpty else {
            throw Failure(message: "下载返回缺少密钥密文（cardInfoEnc / dkeyEnc）")
        }

        let store = DkKeyStore.shared
        let stored = DkKeyStore.Stored(carId: carId, mac: mac, keyId: d.str("keyId") ?? "",
                                       cardInfoEnc: cardInfoEnc, dkeyEnc: dkeyEnc)
        store.save(stored)
        store.remember(carId: carId)
        store.resetOffline()

        // 立刻解一次，确认本机私钥能开（开不了说明服务端登记的公钥不是这一把）
        guard let info = DkCrypto.decryptHex(cardInfoEnc, key: priv), !info.isEmpty,
              let dkey = DkCrypto.decryptHex(dkeyEnc, key: priv), !dkey.isEmpty else {
            throw Failure(message: "钥匙密文解密失败：本机 RSA 私钥与服务端登记的公钥不匹配")
        }
        return stored
    }

    /// APK postDk：只发 token + s；s 是 RSA 加密后的签名参数 JSON
    private func postDk(_ path: String, token: String, serverKey: SecKey,
                        params: [String: String], priv: SecKey,
                        signMode: Int = 0) async throws -> JSONObject {
        guard let signed = DkCrypto.signedParams(params, privateKey: priv, mode: signMode) else {
            throw Failure(message: "参数签名失败（变体 v\(signMode)）")
        }
        let json = DkCrypto.compactJson(signed)
        guard let s = DkCrypto.encryptPkcs1(json, key: serverKey) else {
            throw Failure(message: "请求加密失败（服务端公钥不可用）")
        }
        let resp = try await api.postForm(path, fields: ["token": token, "s": s])
        if isOk(resp) { return resp }
        throw Failure(message: "\(short(path)) code=\(codeString(resp)) \(msg(of: resp))")
    }

    // MARK: - 判断 / 挑记录

    private func isOk(_ resp: JSONObject) -> Bool {
        let code = codeString(resp)
        if code == "0" || code == "200" { return true }
        if code.isEmpty {
            if let ok = resp["success"] as? Bool { return ok }
            return resp["data"] != nil
        }
        return false
    }

    private func msg(of resp: JSONObject) -> String {
        resp.str("msg") ?? resp.str("message") ?? resp.str("errorMsg") ?? resp.str("error") ?? ""
    }

    /// APK 的 IovJson.dataText：有些接口直接把 data 当字符串返回
    private func dataText(_ obj: JSONObject) -> String {
        if let s = obj["data"] as? String, !s.isEmpty { return s }
        if let r = obj["result"] as? String, !r.isEmpty { return r }
        if let b = obj["body"] as? String, !b.isEmpty { return b }
        return ""
    }

    private func short(_ path: String) -> String {
        path.components(separatedBy: "/").last ?? path
    }

    private func pkCacheKey(_ fingerprint: String, userId: String) -> String {
        "zoom.ble.pkid.\(userId).\(fingerprint)"
    }

    /// APK pickShareRecordId：优先 sharerUserId 是自己；再看 status=0 且 endTime 未过期；取 startTime 最大的
    private func pickRecord(_ infos: [JSONObject], userId: String) -> String {
        let mine = infos.filter { ($0.str("sharerUserId") ?? "") == userId }
        let base = mine.isEmpty ? infos : mine
        let valid = base.filter { shareValid($0) }
        let fresh = valid.filter { ($0.str("status") ?? "") == "0" }
        let pool = fresh.isEmpty ? (valid.isEmpty ? base : valid) : fresh
        let best = pool.max { a, b in (a.str("startTime") ?? "") < (b.str("startTime") ?? "") }
        return best?.str("recordId") ?? ""
    }

    private func shareValid(_ o: JSONObject) -> Bool {
        let st = o.str("status") ?? ""
        if !st.isEmpty && st != "0" && st != "1" { return false }
        guard let end = o.str("endTime"), !end.isEmpty else { return false }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let d = f.date(from: end) else { return false }
        return d > Date()
    }

    /// 服务端有时把 mac 埋进 data 的下一层，APK 用 deepStr 兜底
    private func deepStr(_ obj: Any, keys: [String], depth: Int = 0) -> String? {
        guard depth < 5 else { return nil }
        if let d = obj as? [String: Any] {
            for k in keys {
                if let v = d[k] as? String, !v.isEmpty { return v }
            }
            for (_, v) in d {
                if let s = deepStr(v, keys: keys, depth: depth + 1) { return s }
            }
        }
        if let a = obj as? [Any] {
            for v in a {
                if let s = deepStr(v, keys: keys, depth: depth + 1) { return s }
            }
        }
        return nil
    }
}
