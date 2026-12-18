import Foundation
#if canImport(Security)
import Security
#endif

// MARK: - 原始 RSA 私钥运算抽象

/// TLS 客户端证书与 CertificateVerify 需要在「整块」上做 RSA 私钥运算。
/// iOS 侧走 SecKey（.rsaSignatureRaw），便于在 Linux 上换实现做自测。
protocol RsaRawSigner {
    var modulusBytes: Int { get }
    func rawSign(_ block: Data) throws -> Data
}

#if canImport(Security)
struct SecKeyRawSigner: RsaRawSigner {
    let key: SecKey
    let modulusBytes: Int

    init(key: SecKey, modulusBytes: Int = 256) {
        self.key = key
        self.modulusBytes = modulusBytes
    }

    func rawSign(_ block: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureRaw, block as CFData, &error) else {
            let message = error?.takeRetainedValue().localizedDescription ?? "RSA 签名失败"
            throw AdbError.streamFailure(message)
        }
        return signature as Data
    }
}
#endif

// MARK: - 填充方案

enum RsaPadding {
    static func pkcs1v15SHA256(_ message: Data, signer: RsaRawSigner) throws -> Data {
        let digest = Sha256Hash.hash(message)
        // DigestInfo(SHA-256)
        let digestInfo: [UInt8] = [0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48,
                                   0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20]
        let size = signer.modulusBytes
        let padding = size - 3 - digestInfo.count - digest.count
        guard padding >= 8 else { throw AdbError.streamFailure("RSA 密钥过短") }
        var block = Data([0x00, 0x01])
        block.append(Data(repeating: 0xff, count: padding))
        block.append(0x00)
        block.append(contentsOf: digestInfo)
        block.append(contentsOf: digest)
        return try signer.rawSign(block)
    }

    static func mgf1(seed: [UInt8], length: Int) -> [UInt8] {
        var output: [UInt8] = []
        var counter: UInt32 = 0
        while output.count < length {
            var input = seed
            input.append(UInt8(truncatingIfNeeded: counter >> 24))
            input.append(UInt8(truncatingIfNeeded: counter >> 16))
            input.append(UInt8(truncatingIfNeeded: counter >> 8))
            input.append(UInt8(truncatingIfNeeded: counter))
            output.append(contentsOf: Sha256Hash.hash(Data(input)))
            counter += 1
        }
        return Array(output.prefix(length))
    }

    static func pssSHA256(_ message: Data, signer: RsaRawSigner, salt: [UInt8]? = nil) throws -> Data {
        let size = signer.modulusBytes
        let emBits = size * 8 - 1
        let emLength = (emBits + 7) / 8
        let hLength = 32
        let saltBytes = salt ?? randomBytes(32)

        let messageHash = Sha256Hash.hash(message)
        var mPrime: [UInt8] = [UInt8](repeating: 0, count: 8)
        mPrime.append(contentsOf: messageHash)
        mPrime.append(contentsOf: saltBytes)
        let h = Sha256Hash.hash(Data(mPrime))

        let psLength = emLength - saltBytes.count - hLength - 2
        guard psLength >= 0 else { throw AdbError.streamFailure("RSA 密钥过短") }
        var db: [UInt8] = [UInt8](repeating: 0, count: psLength)
        db.append(0x01)
        db.append(contentsOf: saltBytes)

        let dbMask = mgf1(seed: h, length: emLength - hLength - 1)
        var masked = [UInt8](repeating: 0, count: db.count)
        for index in 0..<db.count { masked[index] = db[index] ^ dbMask[index] }
        let clearBits = 8 * emLength - emBits
        masked[0] &= UInt8(0xff >> clearBits)

        var em = masked
        em.append(contentsOf: h)
        em.append(0xbc)
        guard em.count == size else { throw AdbError.streamFailure("PSS 编码长度异常") }
        return try signer.rawSign(Data(em))
    }

    static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        #if canImport(Security)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        #else
        for index in 0..<count { bytes[index] = UInt8.random(in: 0...255) }
        #endif
        return bytes
    }
}

// MARK: - DER 编码

enum DER {
    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var value = count
        var bytes: [UInt8] = []
        while value > 0 {
            bytes.insert(UInt8(truncatingIfNeeded: value), at: 0)
            value >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func wrap(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    static func sequence(_ items: [[UInt8]]) -> [UInt8] {
        wrap(0x30, items.flatMap { $0 })
    }

    static func integer(_ raw: [UInt8]) -> [UInt8] {
        var bytes = raw
        while bytes.count > 1, bytes.first == 0x00 { bytes.removeFirst() }
        if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0x00, at: 0) }
        if bytes.isEmpty { bytes = [0x00] }
        return wrap(0x02, bytes)
    }

    static func integer(_ value: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var v = value
        if v == 0 { bytes = [0] }
        while v > 0 {
            bytes.insert(UInt8(truncatingIfNeeded: v), at: 0)
            v >>= 8
        }
        return integer(bytes)
    }

    static func oid(_ dotted: String) -> [UInt8] {
        let parts = dotted.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return wrap(0x06, []) }
        var bytes: [UInt8] = [UInt8(parts[0] * 40 + parts[1])]
        for part in parts.dropFirst(2) {
            var value = part
            var stack: [UInt8] = [UInt8(value & 0x7f)]
            value >>= 7
            while value > 0 {
                stack.insert(UInt8((value & 0x7f) | 0x80), at: 0)
                value >>= 7
            }
            bytes.append(contentsOf: stack)
        }
        return wrap(0x06, bytes)
    }

    static func utf8String(_ text: String) -> [UInt8] {
        wrap(0x0c, Array(text.utf8))
    }

    static func octetString(_ bytes: [UInt8]) -> [UInt8] {
        wrap(0x04, bytes)
    }

    static func bitString(_ bytes: [UInt8]) -> [UInt8] {
        wrap(0x03, [0x00] + bytes)
    }

    static func boolean(_ value: Bool) -> [UInt8] {
        wrap(0x01, [value ? 0xff : 0x00])
    }

    static func contextTag(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        wrap(0xa0 | tag, content)
    }

    static func utcTime(_ date: Date) -> [UInt8] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return wrap(0x17, Array(formatter.string(from: date).utf8))
    }

    /// Name ::= SEQUENCE { RDNSequence } 里的单个 CN
    static func commonName(_ name: String) -> [UInt8] {
        let attribute = sequence([oid("2.5.4.3"), utf8String(name)])
        let rdn = wrap(0x31, attribute)
        return sequence([rdn])
    }
}

// MARK: - 自签名客户端证书

enum X509Factory {
    static let sha256WithRSA: [UInt8] = DER.sequence([DER.oid("1.2.840.113549.1.1.11"), DER.wrap(0x05, [])])

    static func selfSignedCertificate(commonName: String,
                                      modulus: [UInt8],
                                      exponent: UInt32,
                                      signer: RsaRawSigner) throws -> Data {
        let serial = DER.integer(RsaPadding.randomBytes(8))
        let name = DER.commonName(commonName)
        let now = Date()
        let notBefore = now.addingTimeInterval(-24 * 60 * 60)
        let notAfter = now.addingTimeInterval(20 * 365 * 24 * 60 * 60)

        var exponentBytes: [UInt8] = []
        var e = exponent
        if e == 0 { exponentBytes = [0x01, 0x00, 0x01] }
        while e > 0 {
            exponentBytes.insert(UInt8(truncatingIfNeeded: e), at: 0)
            e >>= 8
        }
        let rsaPublicKey = DER.sequence([DER.integer(modulus), DER.integer(exponentBytes)])
        let spki = DER.sequence([
            DER.sequence([DER.oid("1.2.840.113549.1.1.1"), DER.wrap(0x05, [])]),
            DER.bitString(rsaPublicKey)
        ])

        let validity = DER.sequence([DER.utcTime(notBefore), DER.utcTime(notAfter)])

        let basicConstraints = DER.sequence([
            DER.oid("2.5.29.19"),
            DER.boolean(true),
            DER.octetString(DER.sequence([DER.boolean(true), DER.integer(0)]))
        ])
        let keyUsage = DER.sequence([
            DER.oid("2.5.29.15"),
            DER.boolean(true),
            DER.octetString(DER.wrap(0x03, [0x02, 0x84]))
        ])
        let extensions = DER.contextTag(3, DER.sequence([basicConstraints, keyUsage]))

        let tbs = DER.sequence([
            DER.contextTag(0, DER.integer(2)),
            serial,
            sha256WithRSA,
            name,           // issuer
            validity,
            name,           // subject
            spki,
            extensions
        ])

        let signature = try RsaPadding.pkcs1v15SHA256(Data(tbs), signer: signer)
        let certificate = DER.sequence([tbs, sha256WithRSA, DER.bitString([UInt8](signature))])
        return Data(certificate)
    }
}
