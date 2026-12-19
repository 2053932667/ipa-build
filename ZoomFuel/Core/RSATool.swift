import Foundation
import Security

/// 控车加密：RSA-OAEP-SHA256（不是 PKCS1，写错服务端一律 40008）
enum RSATool {

    /// 从 `security/key` 返回的裸 base64（X.509 SubjectPublicKeyInfo）解析公钥
    static func publicKey(base64 spki: String) -> SecKey? {
        let cleaned = spki.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let der = Data(base64Encoded: cleaned) else { return nil }

        // SPKI => 取出里面的 PKCS#1 RSAPublicKey
        let pkcs1 = stripSPKI(der) ?? der
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &error) else {
            return nil
        }
        return key
    }

    static func keyBits(_ key: SecKey) -> Int {
        SecKeyGetBlockSize(key) * 8
    }

    /// OAEP-SHA256 加密，返回 base64
    static func encrypt(_ plain: String, with key: SecKey) -> String? {
        guard let data = plain.data(using: .utf8) else { return nil }
        var error: Unmanaged<CFError>?
        guard let cipher = SecKeyCreateEncryptedData(
            key, .rsaEncryptionOAEPSHA256, data as CFData, &error
        ) as Data? else { return nil }
        return cipher.base64EncodedString()
    }

    // MARK: - 极简 DER 处理

    /// 跳过 SPKI 头，返回内部 PKCS#1（30 82 xx xx 02 82 ...）数据
    private static func stripSPKI(_ der: Data) -> Data? {
        let bytes = [UInt8](der)
        guard bytes.count > 32, bytes[0] == 0x30 else { return nil }
        // 找 BIT STRING: 0x03
        var i = 2
        if bytes[1] & 0x80 != 0 { i = 2 + Int(bytes[1] & 0x7f) }
        // 遍历外层 SEQUENCE 的成员，定位 0x03
        while i < bytes.count - 4 {
            if bytes[i] == 0x03 {
                var j = i + 1
                var len = 0
                if bytes[j] & 0x80 != 0 {
                    let n = Int(bytes[j] & 0x7f)
                    j += 1
                    for _ in 0..<n { len = (len << 8) | Int(bytes[j]); j += 1 }
                } else {
                    len = Int(bytes[j]); j += 1
                }
                // BIT STRING 首字节是 unused bits 数（0）
                guard j < bytes.count, bytes[j] == 0x00, j + 1 + len <= bytes.count else { return nil }
                return der.subdata(in: (j + 1)..<(j + 1 + len))
            }
            var j = i + 1
            var len = 0
            if bytes[j] & 0x80 != 0 {
                let n = Int(bytes[j] & 0x7f)
                j += 1
                for _ in 0..<n { len = (len << 8) | Int(bytes[j]); j += 1 }
            } else {
                len = Int(bytes[j]); j += 1
            }
            i = j + len
        }
        return nil
    }
}