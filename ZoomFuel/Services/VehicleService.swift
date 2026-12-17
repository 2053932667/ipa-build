import Foundation

/// 车况、定位、手册、OTA
struct VehicleService {
    let api = ApiClient.shared

    /// carId 的真正来源（车主账号下 /user/cars 返回空数组，属正常）
    func detail(token: String, vin: String) async throws -> JSONObject {
        let resp = try await api.get("/app-third/api/v2/car/get-detail-by-vin",
                                     query: ["token": token, "vin": vin, "type": "5"])
        return unwrap(resp)
    }

    func cars(token: String) async throws -> [JSONObject] {
        let resp = try await api.get("/app-third/api/user/cars",
                                     query: ["token": token, "type": "0"])
        return (resp["data"] as? [JSONObject]) ?? []
    }

    /// keys 传 "*" 拿全量（242 个字段），也可传单字段做存在性验证。
    /// 服务端非 0 code 以前会被 unwrap 悄悄吞掉、只剩一张空车况，所以这里显式抛错。
    func status(token: String, carId: String, keys: String = "*") async throws -> JSONObject {
        let resp = try await api.postForm("/app-third/api/car/data", fields: [
            "carId": carId, "token": token, "keys": keys, "isNev": "0",
        ])
        let code = codeString(resp)
        if code != "0" && code != "200" {
            throw ApiError(code: code,
                           message: "服务端 code=\(code) \(resp.str("msg") ?? "")".trimmingCharacters(in: .whitespaces))
        }
        return unwrap(resp)
    }

    func location(token: String, carId: String) async throws -> (lat: Double, lon: Double, address: String) {
        let resp = try await api.get("/app-third/api/car/location",
                                     query: ["token": token, "carId": carId, "mapType": "GCJ02"])
        let d = unwrap(resp)
        let lat = d.dbl("latitude") ?? d.dbl("lat") ?? 0
        let lon = d.dbl("longitude") ?? d.dbl("lon") ?? d.dbl("lng") ?? 0
        let addr = d.str("address") ?? d.str("poiName") ?? ""
        return (lat, lon, addr)
    }

    struct ManualDoc: Identifiable {
        let id = UUID()
        let name: String
        let code: String
        let url: URL
    }

    func manuals(token: String, carId: String) async throws -> [ManualDoc] {
        let resp = try await api.get("/app-third/api/car/manual",
                                     query: ["token": token, "carId": carId])
        let rows = (resp["data"] as? [JSONObject]) ?? []
        return rows.compactMap { row in
            guard let s = row.str("manualUrl"), let url = URL(string: s) else { return nil }
            return ManualDoc(name: row.str("contentName") ?? "驾驶指南",
                             code: row.str("itemCode") ?? "", url: url)
        }
    }

    struct OtaInfo {
        var currentVersion: String = "-"
        var status: Int = 0
        var fileSize: String = "-"
        var taskId: String = ""
        var progress: Int = -1        // -1 表示还没查过
        var versionName: String = ""
    }

    func ota(token: String, carId: String) async throws -> OtaInfo {
        let resp = try await api.get("/app-third/api/ota/get-upgrade-detail",
                                     query: ["token": token, "carId": carId])
        let d = unwrap(resp)
        return OtaInfo(currentVersion: d.str("currentCarVersion") ?? "-",
                       status: d.int("status") ?? 0,
                       fileSize: d.str("fileSize") ?? "-",
                       taskId: d.str("taskId") ?? d.str("id") ?? "",
                       versionName: d.str("versionName") ?? d.str("carVersion") ?? "")
    }

    /// GET /app-third/api/ota/get-progress —— 升级进度，必须带 taskId
    func otaProgress(taskId: String, token: String, carId: String) async throws -> Int {
        let resp = try await api.get("/app-third/api/ota/get-progress",
                                     query: ["token": token, "carId": carId, "taskId": taskId])
        let d = unwrap(resp)
        if let n = d.int("progress") ?? d.int("schedule") ?? d.int("percent") {
            return n
        }
        if let s = d.str("progress"), let n = Int(s) { return n }
        return -1
    }

    /// 三类预约任务。服务端无任务时返回 code=1「没有匹配项」，这里当空数组。
    /// 空调预约的路径是 air-tasks（APK 里 fetchTasks 写死 /app-third/api/control/air-tasks），不是 cyc-open-air-tasks。
    func tasks(kind: String, token: String, carId: String) async throws -> [JSONObject] {
        let path = kind == "cyc-open-air" || kind == "open-air" ? "air" : kind
        let resp = try await api.get("/app-third/api/control/\(path)-tasks",
                                     query: ["token": token, "carId": carId])
        if codeString(resp) == "1" { return [] }
        if let arr = resp["data"] as? [JSONObject] { return arr }
        if let d = resp["data"] as? JSONObject, let arr = d["records"] as? [JSONObject] { return arr }
        return []
    }
}