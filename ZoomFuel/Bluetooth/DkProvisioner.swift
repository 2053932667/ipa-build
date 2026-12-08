import Foundation

/// 数字钥匙下载。链路照抄 apk 的 AndroidBleKeyGateway：
/// security/key（服务端 RSA 公钥）→ dk/key/register（上传本机公钥，拿 publicKeyId）
/// → get-share-record / query-key（找可下载记录 recordId）
/// → download-share-key（拿 bleMac + cardInfoEnc + dkeyEnc，本地 RSA 私钥解出 dKey）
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
        guard let priv = store.privateKey(), let publicBase64 = store.publicKeyBase64() else {
            throw Failure(message: "本机 RSA 密钥生成失败（Keychain）")
        }
        let deviceId = DeviceIdentity.currentOrCreate()

        // 1) 服务端公钥（部分账号用来加密 share 记录，先取一份备用）
        var serverKey = ""
        if let resp = try? await api.get("/app-third/api/v2/security/key",
                                         query: ["token": token, "carId": carId]) {
            serverKey = unwrap(resp).str("publicKey") ?? resp.str("publicKey") ?? ""
        }

        // 2) 注册本机公钥
        var publicKeyId = ""
        let regParams: [String: String] = [
            "appId": appId, "userId": userId,
            "publicKey": publicBase64, "algorithm": "RSA", "deviceId": deviceId,
        ]
        if let signed = DkCrypto.signedParams(regParams, privateKey: priv) {
            var fields = signed
            fields["token"] = token
            let resp = try await api.postForm("/app-third/api/dk/key/register", fields: fields)
            let d = unwrap(resp)
            publicKeyId = d.str("publicKeyId") ?? d.str("id") ?? d.str("keyId") ?? ""
            if codeString(resp) != "0" && publicKeyId.isEmpty {
                // 已注册过：服务端会返回非 0，但后续 query 仍可用
                if resp.str("msg")?.contains("已") != true {
                    throw Failure(message: "注册公钥失败 code=\(codeString(resp)) \(resp.str("msg") ?? "")")
                }
            }
        } else {
            throw Failure(message: "参数签名失败")
        }

        // 3) 找可下载记录
        var recordId = ""
        var shareRecordId = ""
        let shareParams: [String: String] = ["appId": appId, "carId": carId]
        if let signed = DkCrypto.signedParams(shareParams, privateKey: priv) {
            var fields = signed
            fields["token"] = token
            if let resp = try? await api.postForm("/app-third/api/dk/key/get-share-record", fields: fields) {
                let infos = unwrap(resp).arr("unDownloadInfos") ?? []
                for info in infos {
                    let status = info.str("status") ?? ""
                    let rid = info.str("recordId") ?? ""
                    if status == "0" && !rid.isEmpty { shareRecordId = rid; break }
                }
            }
        }

        let queryParams: [String: String] = [
            "carId": carId, "appId": appId, "deviceId": deviceId, "userId": userId,
        ]
        if let signed = DkCrypto.signedParams(queryParams, privateKey: priv) {
            var fields = signed
            fields["token"] = token
            if let resp = try? await api.postForm("/app-third/api/dk/key/query-key", fields: fields) {
                let keys = unwrap(resp).arr("keys") ?? []
                for k in keys {
                    if let rid = k.str("recordId"), !rid.isEmpty { recordId = rid; break }
                }
            }
        }
        if recordId.isEmpty { recordId = shareRecordId }
        guard !recordId.isEmpty else {
            throw Failure(message: "云端没有可下载的数字钥匙记录（先在官方 App 激活数字钥匙）")
        }

        // 4) 下载
        let dlParams: [String: String] = [
            "userId": userId, "publicKeyId": publicKeyId,
            "recordId": recordId, "protocolType": "1",
        ]
        guard let signedDl = DkCrypto.signedParams(dlParams, privateKey: priv) else {
            throw Failure(message: "参数签名失败")
        }
        var dlFields = signedDl
        dlFields["token"] = token
        dlFields["carId"] = carId
        let resp = try await api.postForm("/app-third/api/dk/key/download-share-key", fields: dlFields)
        let data = unwrap(resp)
        guard codeString(resp) == "0" else {
            throw Failure(message: "下载钥匙失败 code=\(codeString(resp)) \(resp.str("msg") ?? "")")
        }
        let mac = data.str("bleMac") ?? data.str("macAddress") ?? data.str("bluetoothMac") ?? ""
        let cardInfoEnc = data.str("cardInfoEnc") ?? ""
        let dkeyEnc = data.str("dkeyEnc") ?? ""
        let keyId = data.str("keyId") ?? ""
        guard !cardInfoEnc.isEmpty, !dkeyEnc.isEmpty else {
            throw Failure(message: "下载返回缺少密钥密文")
        }
        guard !mac.isEmpty else {
            throw Failure(message: "下载成功但未返回蓝牙 MAC")
        }

        let stored = DkKeyStore.Stored(carId: carId, mac: mac, keyId: keyId,
                                       cardInfoEnc: cardInfoEnc, dkeyEnc: dkeyEnc)
        store.save(stored)
        store.remember(carId: carId)
        store.resetOffline()

        // 立刻解一次，确认 RSA 私钥能解开（解不开说明本机密钥和服务端登记的公钥不是同一对）
        guard store.material(carId: carId) != nil else {
            throw Failure(message: "钥匙密文解密失败：本机 RSA 私钥与服务端登记的公钥不匹配")
        }
        _ = serverKey
        return stored
    }
}
