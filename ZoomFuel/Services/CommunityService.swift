import Foundation

/// 社区：积分、签到、会员日活动
struct CommunityService {
    let api = ApiClient.shared

    func points(memberId: String) async throws -> [JSONObject] {
        let resp = try await api.postJSON("/api-user/point/getUserPointInfo",
                                          body: ["memberId": memberId], host: .community)
        if let arr = resp["data"] as? [JSONObject] { return arr }
        if let d = resp["data"] as? JSONObject { return [d] }
        return []
    }

    func signedToday(userId: String) async throws -> Bool {
        let resp = try await api.postJSON("/api-user/user/checkUserSignin",
                                          body: ["userId": userId], host: .community)
        if let b = resp["data"] as? Bool { return b }
        if let n = resp["data"] as? NSNumber { return n.boolValue }
        return false
    }

    func sign(userId: String) async throws -> String {
        let resp = try await api.postJSON("/api-user/userSign/userSign",
                                          body: ["userId": userId, "source": "app", "isSupply": "0"],
                                          host: .community)
        return resp.str("message") ?? "签到完成"
    }

    struct Activity: Identifiable {
        let id: String
        let name: String
        let period: String
    }

    func activities(keyword: String = "") async throws -> [Activity] {
        let resp = try await api.get("/api-content/appActivity/activitySearch",
                                     query: ["keyword": keyword, "pageNum": "1", "pageSize": "20"],
                                     host: .community)
        let d = unwrap(resp)
        let rows = (d["records"] as? [JSONObject]) ?? (d["list"] as? [JSONObject]) ?? []
        return rows.compactMap { row in
            let id = row.str("id") ?? row.str("activityId") ?? ""
            guard !id.isEmpty else { return nil }
            let start = row.str("startTime") ?? ""
            let end = row.str("endTime") ?? ""
            return Activity(id: id,
                            name: row.str("activityName") ?? row.str("name") ?? "活动",
                            period: start.isEmpty ? "" : "\(start) ~ \(end)")
        }
    }

    func activityDetail(id: String) async throws -> JSONObject {
        let resp = try await api.postJSON("/api-content/appActivity/v2/activityDetail/\(id)",
                                          body: [:], host: .community)
        return unwrap(resp)
    }

    /// 报名。字段名随活动变（fieldName / jsonName），所以由调用方把表单值传进来。
    func enroll(activityId: String, fields: [String: String]) async throws -> String {
        var body: JSONObject = [:]
        for (k, v) in fields { body[k] = v }
        let resp = try await api.postJSON("/api-content/appActivity/v2/activitiesEnter/\(activityId)",
                                          body: body, host: .community)
        let code = codeString(resp)
        if code != "0" && code != "200" {
            throw ApiError(code: code,
                           message: resp.str("message") ?? resp.str("msg") ?? "报名失败")
        }
        return resp.str("message") ?? resp.str("msg") ?? "报名成功"
    }
}