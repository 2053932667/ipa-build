import Foundation

/// 云端中转：不需要 App Group 也能让小组件拿到车况、发指令。
/// 链路：App 同步成功 → POST /push 把车况+token 存到自己服务器；
///       小组件 → GET /state 取快照、POST /cmd 让服务器代为调长安接口。
/// 全部走 HTTPS + 固定 key，服务器地址和 key 必须和 relay.py 里一致。
enum Relay {
    /// CloudBase 网关（HTTP 网关路由 /relay，路径透传已开启）
    static let base = "https://zoomfuel-d8gmjdnzv58a3d1dd-1327257758.ap-shanghai.app.tcloudbase.com/relay"
    /// 部署时改成同一个私密串：relay.py 的 RELAY_KEY
    static let key = "zf-2b7c9d41e6"

    /// 小组件不知道自己是哪台设备（读不到 App 的 Keychain），
    /// 所以沿用 App 里那台已登记设备的固定 deviceId 做索引。
    static var deviceId: String { DeviceIdentity.parityId }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 10
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    // MARK: - 小组件用：读状态

    static func fetchState() async -> [String: Any]? {
        guard var comps = URLComponents(string: base + "/state") else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "d", value: deviceId),
            URLQueryItem(name: "key", value: key),
        ]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = obj["state"] as? [String: Any], !state.isEmpty else { return nil }
        return state
    }

    // MARK: - 小组件用：发指令

    struct CommandResult {
        var ok: Bool
        var message: String
        var code: String
    }

    static func send(_ cmd: String, params: [String: String] = [:]) async -> CommandResult {
        var body: [String: Any] = ["d": deviceId, "key": key, "cmd": cmd]
        if !params.isEmpty { body["params"] = params }
        guard let url = URL(string: base + "/cmd"),
              let data = try? JSONSerialization.data(withJSONObject: body) else {
            return CommandResult(ok: false, message: "本地组包失败", code: "local")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = data

        guard let (respData, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return CommandResult(ok: false, message: "中转服务器连不上", code: "net")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any] else {
            return CommandResult(ok: false, message: "服务器返回 HTTP \(http.statusCode)", code: "http")
        }
        let ok = (obj["ok"] as? Bool) ?? ((obj["ok"] as? Int) == 1)
        let msg = (obj["message"] as? String) ?? ""
        let code = (obj["code"] as? String) ?? "\(http.statusCode)"
        return CommandResult(ok: ok, message: msg.isEmpty ? (ok ? "已下发" : "下发失败") : msg, code: code)
    }

    // MARK: - App 用：推快照

    @discardableResult
    static func push(_ payload: [String: Any]) async -> Bool {
        guard let url = URL(string: base + "/push"),
              let data = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        guard let (_, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }

    /// 拼出 /push 的 body：车况 + 控车凭据（服务器代控要用）
    static func payload(soc: Int,
                        evRange: Int,
                        fuelLiters: Double,
                        fuelRange: Int,
                        locked: Bool?,
                        charging: Bool,
                        targetTemp: Double,
                        plate: String,
                        carToken: String,
                        communityToken: String,
                        carId: String,
                        vin: String,
                        phone: String,
                        pin: String = "") -> [String: Any] {
        var d: [String: Any] = [
            "d": deviceId,
            "key": key,
            "soc": soc,
            "evRange": evRange,
            "fuelLiters": fuelLiters,
            "fuelRange": fuelRange,
            "charging": charging,
            "targetTemp": targetTemp,
            "plate": plate,
            "updatedAt": Date().timeIntervalSince1970,
            // 服务端代控需要的凭据
            "carToken": carToken,
            "communityToken": communityToken,
            "carId": carId,
            "vin": vin,
            "phone": phone,
            // 涉车指令要控车码：存在服务端，组件点按钮时由服务端带上
            "pin": pin,
        ]
        if let l = locked { d["locked"] = l }
        return d
    }
}
