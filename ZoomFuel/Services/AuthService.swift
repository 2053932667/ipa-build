import Foundation

/// 账号与令牌
struct AuthService {
    let api = ApiClient.shared

    func sendSms(phone: String) async throws {
        _ = try await api.postJSON("/api-sms/sms/sendVerificationCode",
                                   body: ["phone": phone, "type": "temp01"],
                                   host: .community)
    }

    /// 短信换社区 token
    func login(phone: String, code: String) async throws -> String {
        // 注意：这两个接口服务端只吃 JSON，传 form 会一直挂到客户端超时
        let body: JSONObject = [
            "mobile": phone,
            "inviteCode": "",
            "type": "2",
            "validateCode": code,
            "registrationId": "",
        ]
        let resp = try await api.postJSON("/api-auth/oauth/sms/token", body: body, host: .community)
        let data = unwrap(resp)
        guard let token = data.str("access_token") ?? data.str("accessToken") ?? data.str("token"),
              !token.isEmpty else {
            throw ApiError(code: codeString(resp), message: "没拿到 access_token")
        }
        return token
    }

    /// 当前用户（VIN、memberId、昵称、车牌）
    func currentUser() async throws -> JSONObject {
        let resp = try await api.get("/api-auth/oauth/current/user", host: .community)
        return unwrap(resp)
    }

    /// 换车控 token（有效期只有 2 小时）
    func carToken(vin: String) async throws -> String {
        let resp = try await api.postJSON("/api-auth/oauth/user/mmsToken",
                                          body: ["vin": vin], host: .community)
        let data = unwrap(resp)
        guard let token = data.str("access_token") ?? data.str("accessToken") ?? data.str("token") else {
            throw ApiError(code: codeString(resp), message: "没拿到车控 token")
        }
        return token
    }
}