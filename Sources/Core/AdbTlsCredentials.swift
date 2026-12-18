import Foundation

#if canImport(Security)
import Security

// MARK: - ADB TLS 凭据（自签名客户端证书 + 原始 RSA 签名）

enum AdbTlsCredentials {
    private static let lock = NSLock()
    private static var cache: [String: (certificate: Data, signer: RsaRawSigner)] = [:]

    /// ADB 无线调试要求客户端证书用的是同一把 ADB RSA 密钥，
    /// 因此证书公钥与私钥签名都复用 Keychain 里的那个身份。
    static func load(for key: AdbKey) throws -> (certificate: Data, signer: RsaRawSigner) {
        let fingerprint = Sha256Hash.hash(Data(key.blob)).map { String(format: "%02x", $0) }.joined()
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[fingerprint] { return cached }

        let signer = SecKeyRawSigner(key: key.privateKey, modulusBytes: AdbKey.modulusSize)
        let certificate = try X509Factory.selfSignedCertificate(commonName: "adb",
                                                                modulus: key.modulusBytes,
                                                                exponent: key.exponentValue,
                                                                signer: signer)
        let value = (certificate: certificate, signer: signer)
        cache[fingerprint] = value
        return value
    }
}

extension AdbKey {
    /// android_pubkey 布局：len(4) + n0inv(4) + n(256 小端) + rr(256) + e(4 小端)
    var modulusBytes: [UInt8] {
        let bytes = [UInt8](blob)
        guard bytes.count >= AdbKey.encodedSize else { return [] }
        return Array(bytes[8..<(8 + AdbKey.modulusSize)].reversed())
    }

    var exponentValue: UInt32 {
        let bytes = [UInt8](blob)
        guard bytes.count >= AdbKey.encodedSize else { return 65537 }
        let offset = 8 + AdbKey.modulusSize + AdbKey.modulusSize
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}


#endif
