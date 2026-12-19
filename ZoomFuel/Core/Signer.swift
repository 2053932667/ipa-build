import Foundation
import CryptoKit

/// 社区域签名：md5(time + nonce + salt)，对应反编译里的 CommunitySignInterceptor
enum Signer {
    static func nonce(_ n: Int = 16) -> String {
        let chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        return String((0..<n).map { _ in chars.randomElement()! })
    }

    static func communityHeaders(token: String?) -> [String: String] {
        let t = String(Int(Date().timeIntervalSince1970 * 1000))
        let n = nonce()
        let raw = t + n + Identity.signSalt
        let digest = Insecure.MD5.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined()
        var h: [String: String] = [
            "client_id": Identity.clientId,
            "client_secret": Identity.clientSecret,
            "X-Nonce": n,
            "X-Sign-time": t,
            "X-Signature": digest,
            "User-Agent": "okhttp/4.12.0",
        ]
        if let token, !token.isEmpty {
            h["Authorization"] = token.lowercased().hasPrefix("bearer ") ? token : "Bearer " + token
        }
        return h
    }
}