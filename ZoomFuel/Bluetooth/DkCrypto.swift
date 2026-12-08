import Foundation
import Security
import CommonCrypto

/// 对应 APK 的 DkCrypto。所有细节按 DkCrypto.java 逐行对齐：
/// - nonce：16 个字符，字符集 "0123456789ABCDEF"（大写）
/// - 签名原文：TreeMap（按 key 排序）里所有 value 直接拼接（含 nonce）
/// - 签名算法：SHA-256 摘要 + NONEwithRSA（即对摘要做 PKCS#1 v1.5 裸签名）→ iOS 的 .rsaSignatureRaw
/// - compactJson：自己拼的紧凑 JSON，gsonEscape 会把 = & ' < > 转成 \u 形式（base64 里的 = 必须转）
/// - encryptPkcs1：服务端 X.509 公钥 RSA/None/PKCS1Padding，按 (模长-11) 分段
enum DkCrypto {

    /// 数字钥匙侧的本机标识（APK 是 md5(android_id|net.neet.zoom)；iOS 复用云端的同一个 deviceId）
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
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            _ = CC_MD5(buf.baseAddress, CC_LONG(data.count), &digest)
        }
        return Data(digest).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ data: Data) -> Data? {
        var digest = [UInt8](repeating: 0, count: 32)
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            _ = CC_SHA256(buf.baseAddress, CC_LONG(data.count), &digest)
        }
        return Data(digest)
    }

    /// APK：md5(SPKI) 的十六进制字符串 substring(8, 24)，用来标识「这把我自己的公钥」
    static func publicKeyFingerprint(_ spki: Data) -> String {
        let hex = md5Hex(spki)
        guard hex.count >= 24 else { return hex }
        let from = hex.index(hex.startIndex, offsetBy: 8)
        let to = hex.index(hex.startIndex, offsetBy: 24)
        return String(hex[from..<to])
    }

    // MARK: - 签名

    static func hexNonce(_ chars: Int) -> String {
        let table = Array("0123456789ABCDEF")
        var bytes = [UInt8](repeating: 0, count: max(chars, 1))
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        var out = ""
        out.reserveCapacity(bytes.count)
        for b in bytes {
            out.append(table[Int(b) & 0x0F])
        }
        return String(out.prefix(chars))
    }

    /// SHA-256 的 DigestInfo 前缀（即 Java "SHA256withRSA" 往签名块里塞的那段 DER）
    static let sha256InfoPrefix = Data([
        0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01,
        0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
    ])

    /// APK 的 signedParams：按 key 排序后把所有 value 直接拼起来（含 nonce），SHA-256 后签名。
    /// mode 决定「签什么」，服务端对同一段数据有两种常见校验口径，靠变体重试兜住：
    /// 0 = 裸摘要（NONEwithRSA，APK 的口径）  1 = 摘要带 DigestInfo（SHA256withRSA）
    /// 2 = 对签名参数的紧凑 JSON 取 SHA-256（裸） 3 = 同上但带 DigestInfo
    static func signedParams(_ params: [String: String], privateKey: SecKey, mode: Int = 0) -> [String: String]? {
        var all = params
        all["nonce"] = hexNonce(16)
        let joined = all.keys.sorted().compactMap { all[$0] }.joined()
        var payload: Data
        if mode == 2 || mode == 3 {
            guard let d = sha256(Data(compactJson(all).utf8)) else { return nil }
            payload = d
        } else {
            guard let d = sha256(Data(joined.utf8)) else { return nil }
            payload = d
        }
        if mode == 1 || mode == 3 { payload = sha256InfoPrefix + payload }
        guard let sig = signPkcs1(payload, key: privateKey) else { return nil }
        all["privateKeySign"] = sig.base64EncodedString()
        return all
    }

    /// PKCS#1 v1.5 签名：待签块 = 00 01 FF...FF 00 || payload，再做裸 RSA。
    /// Apple 的 .rsaSignatureRaw 不做 padding，所以必须自己拼完整块。
    static func signPkcs1(_ payload: Data, key: SecKey) -> Data? {
        let k = SecKeyGetBlockSize(key)
        guard k > payload.count + 11 else { return nil }
        var block = Data([0x00, 0x01])
        block.append(Data(repeating: 0xFF, count: k - payload.count - 3))
        block.append(0x00)
        block.append(payload)
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(key, .rsaSignatureRaw, block as CFData, &error) else {
            return nil
        }
        return sig as Data
    }

    /// APK 的 compactJson：key 排序、值全部是字符串、紧凑无空格
    static func compactJson(_ params: [String: String]) -> String {
        let keys = params.keys.sorted()
        var out = "{"
        for (i, k) in keys.enumerated() {
            if i > 0 { out.append(",") }
            out.append("\"")
            out.append(escape(k))
            out.append("\":\"")
            out.append(escape(params[k] ?? ""))
            out.append("\"")
        }
        out.append("}")
        return out
    }

    /// APK 的 gsonEscape
    private static func escape(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "\t": out += "\\t"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "&": out += "\\u0026"
            case "'": out += "\\u0027"
            case "<": out += "\\u003c"
            case "=": out += "\\u003d"
            case ">": out += "\\u003e"
            default: out.append(ch)
            }
        }
        return out
    }

    // MARK: - 服务端公钥 / 加密

    /// 服务端下发的是 X.509 SubjectPublicKeyInfo（base64，可能带 PEM 头尾）。
    /// iOS 的 SecKeyCreateWithData 更认 PKCS#1，所以先直接试，失败再把 SPKI 剥成 PKCS#1 重试。
    static func serverKey(_ raw: String) -> SecKey? {
        let clean = raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----BEGIN RSA PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END RSA PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: clean, options: [.ignoreUnknownCharacters]) else { return nil }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ]
        if let key = SecKeyCreateWithData(data as CFData, attrs as CFDictionary, nil) {
            return key
        }
        if let p1 = pkcs1(fromSPKI: data) {
            return SecKeyCreateWithData(p1 as CFData, attrs as CFDictionary, nil)
        }
        return nil
    }

    // MARK: - DER 解析（把 SPKI 还原成 PKCS#1）

    private static func readTLV(_ b: [UInt8], _ i: inout Int) -> (tag: UInt8, start: Int, end: Int)? {
        guard i + 2 <= b.count else { return nil }
        let tag = b[i]
        i += 1
        var len = Int(b[i])
        i += 1
        if len & 0x80 != 0 {
            let n = len & 0x7F
            guard n >= 1, n <= 3, i + n <= b.count else { return nil }
            len = 0
            for _ in 0..<n {
                len = (len << 8) | Int(b[i])
                i += 1
            }
        }
        guard i + len <= b.count else { return nil }
        let start = i
        i += len
        return (tag: tag, start: start, end: i)
    }

    static func pkcs1(fromSPKI data: Data) -> Data? {
        let b = [UInt8](data)
        var i = 0
        guard let outer = readTLV(b, &i), outer.tag == 0x30 else { return nil }
        var j = outer.start
        guard let first = readTLV(b, &j) else { return nil }
        // 已经是 PKCS#1：外层 SEQUENCE 里第一个就是 INTEGER（modulus）
        if first.tag == 0x02 { return data }
        guard first.tag == 0x30 else { return nil }
        var k = j
        guard let bit = readTLV(b, &k), bit.tag == 0x03 else { return nil }
        var payload = Array(b[bit.start..<bit.end])
        if let f = payload.first, f == 0x00 { payload.removeFirst() }
        return payload.isEmpty ? nil : Data(payload)
    }

    /// APK 的 encryptPkcs1：RSA/None/PKCS1Padding，按 (模长 - 11) 分段，结果 base64（NO_WRAP）
    static func encryptPkcs1(_ plain: String, key: SecKey) -> String? {
        guard let bytes = plain.data(using: .utf8) else { return nil }
        let block = SecKeyGetBlockSize(key)
        let chunk = block - 11
        guard chunk > 0 else { return nil }
        var out = Data()
        var offset = 0
        while offset < bytes.count {
            let len = min(chunk, bytes.count - offset)
            let piece = bytes.subdata(in: offset..<(offset + len))
            var error: Unmanaged<CFError>?
            guard let enc = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, piece as CFData, &error) else {
                return nil
            }
            out.append(enc as Data)
            offset += len
        }
        return out.base64EncodedString()
    }

    // MARK: - 解密（钥匙材料）

    /// 服务端下发的 cardInfoEnc / dkeyEnc 可能是 hex 也可能是 base64，
    /// 统一按 RSA 密文处理并按模长分段解密（APK 是 RSA/None/PKCS1Padding）。
    static func decryptHex(_ raw: String, key: SecKey) -> Data? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var cipher: Data?
        let hexSet = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        if text.count % 2 == 0, text.unicodeScalars.allSatisfy({ hexSet.contains($0) }) {
            cipher = DkHex.data(text)
        }
        if cipher == nil {
            cipher = Data(base64Encoded: text, options: [.ignoreUnknownCharacters])
        }
        guard let cipherBytes = cipher, !cipherBytes.isEmpty else { return nil }
        let block = SecKeyGetBlockSize(key)
        var out = Data()
        var offset = 0
        while offset < cipherBytes.count {
            let end = min(offset + block, cipherBytes.count)
            let piece = cipherBytes.subdata(in: offset..<end)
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
