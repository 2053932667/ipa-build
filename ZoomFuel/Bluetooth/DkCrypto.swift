import Foundation
import Security
import CommonCrypto

/// 对应 APK 的 DkCrypto：RSA-2048（PKCS1 解密 / SHA256withRSA 签名）+ X.509 SPKI 包装。
enum DkCrypto {

    /// 数字钥匙侧的本机标识（APK 是 md5(android_id|net.neet.zoom)；iOS 直接复用云端的 deviceId，
    /// 它本来就是同一个盐算出来的值，服务端与车端只当作「本机」标识）
    static func cardSeid(deviceId: String) -> String {
        deviceId.lowercased()
    }

    // MARK: - DER / SPKI

    private static func derLen(_ n: Int) -> Data {
        if n < 128 { return Data([UInt8(n)]) }
        if n < 256 { return Data([0x81, UInt8(n)]) }
        return Data([0x82, UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
    }

    private static func derTL(_ tag: UInt8, _ payload: Data) -> Data {
        var out = Data([tag])
        out.append(derLen(payload.count))
        out.append(payload)
        return out
    }

    /// PKCS#1 RSAPublicKey（SecKeyCopyExternalRepresentation 的产物）→ SubjectPublicKeyInfo
    static func spki(fromPKCS1 pkcs1: Data) -> Data? {
        let oid = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01])
        let algorithm = derTL(0x30, oid + Data([0x05, 0x00]))
        let bitString = derTL(0x03, Data([0x00]) + pkcs1)
        return derTL(0x30, algorithm + bitString)
    }

    static func md5Hex(_ data: Data) -> String {
        var digest = [UInt8](repeating: 0, count: 16)
        data.withUnsafeBytes { buf in
            _ = CC_MD5(buf.baseAddress, CC_LONG(data.count), &digest)
        }
        return Data(digest).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 签名

    /// APK 的 signedParams：按 key 排序后把所有 value 直接拼起来（含 nonce），
    /// 取 SHA-256 再用 NONEwithRSA 签。这里用等价的 PKCS#1 v1.5 + SHA-256 消息签名。
    static func signedParams(_ params: [String: String], privateKey: SecKey) -> [String: String]? {
        var all = params
        all["nonce"] = randomHex(16)
        let joined = all.keys.sorted().compactMap { all[$0] }.joined()
        guard let msg = joined.data(using: .utf8) else { return nil }
        var error: Unmanaged<CFError>?
        guard let raw = SecKeyCreateSignature(privateKey,
                                              .rsaSignatureMessagePKCS1v15SHA256,
                                              msg as CFData, &error) else { return nil }
        let sig = raw as Data
        all["privateKeySign"] = sig.base64EncodedString()
        return all
    }

    static func randomHex(_ chars: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: max(chars / 2, 1))
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let s = bytes.map { String(format: "%02x", $0) }.joined()
        return String(s.prefix(chars))
    }

    // MARK: - 解密

    /// 服务端下发的 cardInfoEnc / dkeyEnc 是 RSA 密文的 hex，按 256 字节分段解。
    static func decryptHex(_ hex: String, key: SecKey) -> Data? {
        guard let cipher = DkHex.data(hex), !cipher.isEmpty else { return nil }
        let block = SecKeyGetBlockSize(key)
        var out = Data()
        var offset = 0
        while offset < cipher.count {
            let end = min(offset + block, cipher.count)
            let piece = cipher.subdata(in: offset..<end)
            var error: Unmanaged<CFError>?
            guard let dec = SecKeyCreateDecryptedData(key, .rsaEncryptionPKCS1, piece as CFData, &error) else {
                return nil
            }
            out.append(dec as Data)
            offset = end
        }
        return out
    }
}
