import Foundation
import Security
import CryptoKit

// MARK: - ADB 密钥

/// legacy TCP 连接的 RSA-2048 身份：公钥按 Android `android_pubkey` 格式编码（524 字节）
struct AdbKey {
    static let modulusSize = 256
    static let encodedSize = 524

    let privateKey: SecKey
    let blob: Data
    let name: String

    init(privateKey: SecKey, name: String) throws {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw AdbError.authRejected
        }
        var error: Unmanaged<CFError>?
        guard let der = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw AdbError.authRejected
        }
        let parsed = try Self.parsePublicKeyDER(der)
        self.privateKey = privateKey
        self.name = name
        self.blob = Self.encodeBlob(modulus: parsed.modulus, exponent: parsed.exponent)
    }

    /// adbd 要求的载荷：base64(524B) + " " + 名字 + "\0"
    func publicKeyPayload() -> Data {
        var payload = Data(blob.base64EncodedString().utf8)
        payload.append(contentsOf: Data(" \(name)\0".utf8))
        return payload
    }

    /// PKCS#1 v1.5 + SHA1 签名（adbd 用 NID_sha1 校验）
    func sign(_ token: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        if let signature = SecKeyCreateSignature(privateKey,
                                                 .rsaSignatureMessagePKCS1v15SHA1,
                                                 token as CFData,
                                                 &error) {
            let data = signature as Data
            if data.count == Self.modulusSize { return data }
        }

        // 兜底：手工拼 DigestInfo + PKCS#1 v1.5 填充，再做原始 RSA 运算
        let digest = Data(Insecure.SHA1.hash(data: token))
        let digestInfo: [UInt8] = [0x30, 0x21, 0x30, 0x09, 0x06, 0x05,
                                   0x2b, 0x0e, 0x03, 0x02, 0x1a, 0x05, 0x00, 0x04, 0x14]
        let padding = Self.modulusSize - 3 - digestInfo.count - digest.count
        guard padding > 8 else { throw AdbError.authRejected }

        var block = Data([0x00, 0x01])
        block.append(Data(repeating: 0xff, count: padding))
        block.append(0x00)
        block.append(contentsOf: digestInfo)
        block.append(digest)

        var rawError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey,
                                                    .rsaSignatureRaw,
                                                    block as CFData,
                                                    &rawError) else {
            throw AdbError.authRejected
        }
        return signature as Data
    }

    // MARK: 编码

    private static func encodeBlob(modulus: [UInt8], exponent: UInt32) -> Data {
        // Android 结构：len(字数) + n0inv + n(LE 256B) + rr(LE 256B) + exponent
        let reversed = Array(modulus.reversed())
        var words = [UInt32](repeating: 0, count: modulusSize / 4)
        for index in 0..<words.count {
            let offset = index * 4
            words[index] = UInt32(reversed[offset])
                | (UInt32(reversed[offset + 1]) << 8)
                | (UInt32(reversed[offset + 2]) << 16)
                | (UInt32(reversed[offset + 3]) << 24)
        }

        var blob = Data()
        blob.appendLE(UInt32(modulusSize / 4))          // 64 个 32 位字
        blob.appendLE(n0inv(words[0]))                  // -1/n[0] mod 2^32
        blob.append(contentsOf: reversed)               // 模数（小端）
        blob.append(contentsOf: montgomeryRR(words))    // R^2 mod n（小端）
        blob.appendLE(exponent)                         // 65537
        return blob
    }

    /// -1/n0 mod 2^32，牛顿迭代（每轮翻倍精度，5 轮足够）
    private static func n0inv(_ n0: UInt32) -> UInt32 {
        var x: UInt32 = 1
        for _ in 0..<5 {
            x = x &* (2 &- n0 &* x)
        }
        return 0 &- x
    }

    /// R^2 mod n，R = 2^2048：从 1 开始连续翻倍 4096 次，过程中不断对 n 取模
    private static func montgomeryRR(_ n: [UInt32]) -> [UInt8] {
        var accumulator = [UInt32](repeating: 0, count: n.count + 1)
        accumulator[0] = 1
        for _ in 0..<4096 {
            doubleModulo(&accumulator, n)
        }
        var out: [UInt8] = []
        out.reserveCapacity(modulusSize)
        for word in accumulator[0..<n.count] {
            out.append(UInt8(truncatingIfNeeded: word))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 24))
        }
        return out
    }

    private static func doubleModulo(_ value: inout [UInt32], _ modulus: [UInt32]) {
        var carry: UInt64 = 0
        for index in 0..<value.count {
            let doubled = (UInt64(value[index]) << 1) | carry
            value[index] = UInt32(truncatingIfNeeded: doubled)
            carry = doubled >> 32
        }
        if !isLess(value, modulus) {
            subtract(&value, modulus)
        }
    }

    private static func isLess(_ lhs: [UInt32], _ rhs: [UInt32]) -> Bool {
        var index = lhs.count - 1
        while index >= 0 {
            let rv: UInt32 = index < rhs.count ? rhs[index] : 0
            if lhs[index] != rv { return lhs[index] < rv }
            index -= 1
        }
        return false
    }

    private static func subtract(_ value: inout [UInt32], _ modulus: [UInt32]) {
        var borrow: Int64 = 0
        for index in 0..<value.count {
            let mv = Int64(index < modulus.count ? modulus[index] : 0)
            var result = Int64(value[index]) - mv - borrow
            borrow = 0
            if result < 0 {
                result += 1 << 32
                borrow = 1
            }
            value[index] = UInt32(truncatingIfNeeded: result)
        }
    }

    // MARK: DER

    private struct DERPublicKey {
        let modulus: [UInt8]
        let exponent: UInt32
    }

    /// 解析 PKCS#1 RSAPublicKey（SEQUENCE { INTEGER n, INTEGER e }）
    private static func parsePublicKeyDER(_ der: Data) throws -> DERPublicKey {
        let bytes = [UInt8](der)
        var cursor = 0

        func readTagLength() throws -> (tag: UInt8, length: Int) {
            guard cursor < bytes.count else { throw AdbError.authRejected }
            let tag = bytes[cursor]
            cursor += 1
            guard cursor < bytes.count else { throw AdbError.authRejected }
            var length = Int(bytes[cursor])
            cursor += 1
            if length & 0x80 != 0 {
                let count = length & 0x7f
                guard count > 0, count <= 3, cursor + count <= bytes.count else {
                    throw AdbError.authRejected
                }
                length = 0
                for _ in 0..<count {
                    length = (length << 8) | Int(bytes[cursor])
                    cursor += 1
                }
            }
            return (tag, length)
        }

        let sequence = try readTagLength()
        guard sequence.tag == 0x30 else { throw AdbError.authRejected }

        let modulusTag = try readTagLength()
        guard modulusTag.tag == 0x02, cursor + modulusTag.length <= bytes.count else {
            throw AdbError.authRejected
        }
        var modulus = Array(bytes[cursor..<(cursor + modulusTag.length)])
        cursor += modulusTag.length

        let exponentTag = try readTagLength()
        guard exponentTag.tag == 0x02, cursor + exponentTag.length <= bytes.count else {
            throw AdbError.authRejected
        }
        var exponent: UInt32 = 0
        for byte in bytes[cursor..<(cursor + exponentTag.length)] {
            exponent = (exponent << 8) | UInt32(byte)
        }

        while modulus.count > 1, modulus.first == 0 { modulus.removeFirst() }
        guard modulus.count == modulusSize else {
            throw AdbError.streamFailure("RSA 模长异常：\(modulus.count) 字节")
        }
        return DERPublicKey(modulus: modulus, exponent: exponent)
    }
}

// MARK: - 密钥存储

enum AdbKeyStore {
    private static let tag = Data("online.nohao.wirelessadb.adbkey".utf8)
    private static let keyName = "wirelessadb@ios"

    static func loadOrCreate() throws -> AdbKey {
        if let existing = load() {
            return try AdbKey(privateKey: existing, name: keyName)
        }
        var error: Unmanaged<CFError>?
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: tag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let message = error?.takeRetainedValue().localizedDescription ?? "未知错误"
            throw AdbError.streamFailure("生成 RSA 密钥失败：\(message)")
        }
        return try AdbKey(privateKey: key, name: keyName)
    }

    static func load() -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrApplicationTag as String: tag,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let item else {
            return nil
        }
        return unsafeBitCast(item, to: SecKey.self)
    }

    static func reset() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrApplicationTag as String: tag
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 认证策略

/// 设备发 AUTH TOKEN 时先回签名；被拒后改发公钥触发"允许调试"弹窗
final class RsaAuthenticator: AdbAuthenticator {
    private let key: AdbKey
    private var sentSignature = false
    private var sentPublicKey = false

    init(key: AdbKey) {
        self.key = key
    }

    func challenge(type: UInt32, token: Data) throws -> AdbMessage {
        guard type == AdbAuthType.token.rawValue else {
            throw AdbError.protocolViolation("AUTH 类型异常：\(type)")
        }
        if !sentSignature {
            sentSignature = true
            return AdbMessage(.auth, AdbAuthType.signature.rawValue, 0, payload: try key.sign(token))
        }
        if !sentPublicKey {
            sentPublicKey = true
            return AdbMessage(.auth, AdbAuthType.rsaPublicKey.rawValue, 0, payload: key.publicKeyPayload())
        }
        return AdbMessage(.auth, AdbAuthType.signature.rawValue, 0, payload: try key.sign(token))
    }
}
