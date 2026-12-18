import Foundation

// MARK: - TLS 1.3 客户端

/// ADB 无线调试（Android 11+）强制 TLS 1.3 + 客户端证书。
/// 系统框架不暴露 export_keying_material，所以这里自带一个最小可用的 TLS 1.3 客户端：
/// 只支持 TLS_AES_128_GCM_SHA256 + x25519 + RSA 客户端证书，够与 adbd 互通。
final class Tls13Client: AdbChannel {
    private let channel: AdbChannel
    private let certificate: Data?
    private let signer: RsaRawSigner?

    private var incoming: [UInt8] = []
    private var appBuffer: [UInt8] = []

    private var handshakeTranscript: [UInt8] = []
    private var handshakeBuffer: [UInt8] = []

    private var readCipher: AesGcm?
    private var readIV: [UInt8] = []
    private var readSequence: UInt64 = 0
    private var writeCipher: AesGcm?
    private var writeIV: [UInt8] = []
    private var writeSequence: UInt64 = 0

    private(set) var exporterMasterSecret: [UInt8] = []
    /// 「到服务端 Finished 为止」的握手记录，应用密钥与 EKM 都以它为上下文
    private var serverFinishedTranscript: [UInt8] = []
    private var clientHandshakeTrafficSecret: [UInt8] = []

    private static let clientContextString = "TLS 1.3, client CertificateVerify"

    init(channel: AdbChannel, certificate: Data?, signer: RsaRawSigner?) {
        self.channel = channel
        self.certificate = certificate
        self.signer = signer
    }

    /// 关掉整条 TLS 连接（含底层 socket）
    func close() {
        channel.close()
    }

    /// 把读超时透传给底层 socket（服务端可能迟迟不响应）
    func setReadTimeout(_ seconds: TimeInterval) {
        (channel as? SocketChannel)?.setReadTimeout(seconds)
    }

    // MARK: 握手

    func handshake() throws {
        let clientPrivate = RsaPadding.randomBytes(32)
        let clientPublic = X25519.publicKey(privateKey: clientPrivate)

        let clientHello = buildClientHello(publicKey: clientPublic)
        try sendRecord(type: 22, payload: clientHello)
        handshakeTranscript.append(contentsOf: clientHello)

        var serverHandshakeBytes: [UInt8] = []
        var clientFinishedSent = false
        var pendingCertificateRequest = false

        while !clientFinishedSent {
            let (type, payload) = try readRecord()
            switch type {
            case 22:
                serverHandshakeBytes.append(contentsOf: payload)
            case 23:
                guard let cipher = readCipher else {
                    throw AdbError.protocolViolation("TLS：收到加密记录但尚无握手密钥")
                }
                guard let plain = decrypt(cipher: cipher, iv: readIV, sequence: &readSequence, record: payload) else {
                    throw AdbError.protocolViolation("TLS：握手记录解密失败")
                }
                guard let inner = plain.last else { throw AdbError.protocolViolation("TLS：空记录") }
                let content = Array(plain.dropLast())
                switch inner {
                case 22: serverHandshakeBytes.append(contentsOf: content)
                case 21: throw AdbError.io("TLS 告警：\(serverAlert(content))")
                default: break
                }
            case 21:
                throw AdbError.io("TLS 告警：\(serverAlert(payload))")
            case 20:
                continue // change_cipher_spec：兼容模式的空记录，直接跳过
            default:
                throw AdbError.protocolViolation("TLS：未知记录类型 \(type)")
            }

            // 逐条解析握手消息
            while true {
                guard serverHandshakeBytes.count >= 4 else { break }
                let length = (Int(serverHandshakeBytes[1]) << 16) | (Int(serverHandshakeBytes[2]) << 8) | Int(serverHandshakeBytes[3])
                guard serverHandshakeBytes.count >= 4 + length else { break }
                let message = Array(serverHandshakeBytes[0..<(4 + length)])
                let messageType = serverHandshakeBytes[0]
                let body = Array(serverHandshakeBytes[4..<(4 + length)])
                serverHandshakeBytes.removeFirst(4 + length)

                switch messageType {
                case 2: // ServerHello
                    try processServerHello(body, clientPrivate: clientPrivate)
                case 8: // EncryptedExtensions
                    handshakeTranscript.append(contentsOf: message)
                case 13: // CertificateRequest
                    pendingCertificateRequest = true
                    handshakeTranscript.append(contentsOf: message)
                case 11: // Certificate
                    handshakeTranscript.append(contentsOf: message)
                case 15: // CertificateVerify
                    handshakeTranscript.append(contentsOf: message)
                case 20: // Finished
                    handshakeTranscript.append(contentsOf: message)
                    serverFinishedTranscript = handshakeTranscript
                    // 服务端 Finished 已到，轮到客户端飞行
                    try sendClientFlight(requested: pendingCertificateRequest)
                    clientFinishedSent = true
                case 4: // NewSessionTicket
                    handshakeTranscript.append(contentsOf: message)
                default:
                    handshakeTranscript.append(contentsOf: message)
                }
                if clientFinishedSent { break }
            }
        }

        try installApplicationKeys()
    }

    private func processServerHello(_ body: [UInt8], clientPrivate: [UInt8]) throws {
        var cursor = 0
        func take(_ count: Int) throws -> [UInt8] {
            guard cursor + count <= body.count else { throw AdbError.protocolViolation("ServerHello 截断") }
            let slice = Array(body[cursor..<(cursor + count)])
            cursor += count
            return slice
        }

        _ = try take(2)                  // legacy_version
        _ = try take(32)                 // random
        let sessionIDLength = Int(try take(1)[0])
        _ = try take(sessionIDLength)
        let cipherSuite = try take(2)
        _ = try take(1)                  // compression

        guard cipherSuite == [0x13, 0x01] else {
            throw AdbError.protocolViolation("TLS：服务端选择了不支持的套件 \(cipherSuite)")
        }

        var serverKeyShare: [UInt8]?
        let extHigh = Int(try take(1)[0])
        let extLow = Int(try take(1)[0])
        let extensionsEnd = cursor + ((extHigh << 8) | extLow)
        while cursor + 4 <= min(extensionsEnd, body.count) {
            let extType = (Int(body[cursor]) << 8) | Int(body[cursor + 1])
            let extLength = (Int(body[cursor + 2]) << 8) | Int(body[cursor + 3])
            cursor += 4
            guard cursor + extLength <= body.count else { break }
            let extData = Array(body[cursor..<(cursor + extLength)])
            cursor += extLength
            if extType == 51, extData.count >= 36 { // key_share
                serverKeyShare = Array(extData[4..<36])
            } else if extType == 43 { // supported_versions
                guard extData == [0x03, 0x04] else { throw AdbError.protocolViolation("TLS：服务端不是 1.3") }
            }
        }

        guard let peerKey = serverKeyShare else { throw AdbError.protocolViolation("TLS：缺少 key_share") }
        let shared = X25519.sharedSecret(privateKey: clientPrivate, peerPublic: peerKey)

        // ServerHello 之后计算握手密钥
        var helloHash = handshakeTranscript
        helloHash.append(contentsOf: buildHandshakeMessage(type: 2, body: body))

        let zeros = [UInt8](repeating: 0, count: 32)
        let earlySecret = Hkdf256.extract(salt: zeros, ikm: zeros)
        let derivedEarly = tlsDeriveSecret(secret: earlySecret, label: "derived", transcript: [])
        let handshakeSecret = Hkdf256.extract(salt: derivedEarly, ikm: shared)

        let clientHandshakeSecret = tlsDeriveSecret(secret: handshakeSecret, label: "c hs traffic", transcript: helloHash)
        let serverHandshakeSecret = tlsDeriveSecret(secret: handshakeSecret, label: "s hs traffic", transcript: helloHash)

        readCipher = AesGcm(key: tlsExpandLabel(secret: serverHandshakeSecret, label: "key", context: [], length: 16))
        readIV = tlsExpandLabel(secret: serverHandshakeSecret, label: "iv", context: [], length: 12)
        readSequence = 0
        writeCipher = AesGcm(key: tlsExpandLabel(secret: clientHandshakeSecret, label: "key", context: [], length: 16))
        writeIV = tlsExpandLabel(secret: clientHandshakeSecret, label: "iv", context: [], length: 12)
        writeSequence = 0

        handshakeTranscript = helloHash
        storedHandshakeSecret = handshakeSecret
        clientHandshakeTrafficSecret = clientHandshakeSecret
    }

    private var storedHandshakeSecret: [UInt8] = []

    private func sendClientFlight(requested: Bool) throws {
        // 先把证书与 CertificateVerify 写进 transcript，再算 Finished
        if requested, let certificate, let signer {
            let certMessage = buildCertificateMessage(certificate: Array(certificate))
            handshakeTranscript.append(contentsOf: certMessage)

            let verifyContent = clientVerifyContent()
            let signature = try RsaPadding.pssSHA256(Data(verifyContent), signer: signer)
            var verifyBody: [UInt8] = []
            verifyBody.append(contentsOf: [0x08, 0x04]) // rsa_pss_rsae_sha256
            verifyBody.append(UInt8(truncatingIfNeeded: signature.count >> 8))
            verifyBody.append(UInt8(truncatingIfNeeded: signature.count))
            verifyBody.append(contentsOf: [UInt8](signature))
            let verifyMessage = buildHandshakeMessage(type: 15, body: verifyBody)
            handshakeTranscript.append(contentsOf: verifyMessage)

            try sendHandshakeMessages([certMessage, verifyMessage])
        } else if requested {
            let certMessage = buildCertificateMessage(certificate: [])
            handshakeTranscript.append(contentsOf: certMessage)
            try sendHandshakeMessages([certMessage])
        }

        let finishedSecret = tlsExpandLabel(secret: clientHandshakeTrafficSecret, label: "finished", context: [], length: 32)
        let transcriptHash = Sha256Hash.hash(Data(handshakeTranscript))
        let verifyData = Hmac256.authenticate(key: finishedSecret, message: transcriptHash)
        let finishedMessage = buildHandshakeMessage(type: 20, body: verifyData)
        handshakeTranscript.append(contentsOf: finishedMessage)
        try sendHandshakeMessages([finishedMessage])
    }

    private func installApplicationKeys() throws {
        let zeros = [UInt8](repeating: 0, count: 32)
        let derivedHandshake = tlsDeriveSecret(secret: storedHandshakeSecret, label: "derived", transcript: [])
        let masterSecret = Hkdf256.extract(salt: derivedHandshake, ikm: zeros)

        let clientAppSecret = tlsDeriveSecret(secret: masterSecret, label: "c ap traffic", transcript: serverFinishedTranscript)
        let serverAppSecret = tlsDeriveSecret(secret: masterSecret, label: "s ap traffic", transcript: serverFinishedTranscript)
        exporterMasterSecret = tlsDeriveSecret(secret: masterSecret, label: "exp master", transcript: serverFinishedTranscript)

        writeCipher = AesGcm(key: tlsExpandLabel(secret: clientAppSecret, label: "key", context: [], length: 16))
        writeIV = tlsExpandLabel(secret: clientAppSecret, label: "iv", context: [], length: 12)
        writeSequence = 0
        readCipher = AesGcm(key: tlsExpandLabel(secret: serverAppSecret, label: "key", context: [], length: 16))
        readIV = tlsExpandLabel(secret: serverAppSecret, label: "iv", context: [], length: 12)
        readSequence = 0
    }

    private func clientVerifyContent() -> [UInt8] {
        var content = [UInt8](repeating: 0x20, count: 64)
        content.append(contentsOf: Array(Tls13Client.clientContextString.utf8))
        content.append(0x00)
        content.append(contentsOf: Sha256Hash.hash(Data(handshakeTranscript)))
        return content
    }

    /// PKCS#1 里 adb 用的 EKM 标签带结尾 NUL，长度 10
    func exportKeyingMaterial(length: Int = 64) -> [UInt8] {
        var label = Array("adb-label".utf8)
        label.append(0x00)
        // BoringSSL 的第一步用「空上下文的摘要」作为 HKDF 上下文，第二步再用一次同样的摘要
        let emptyContextHash = Sha256Hash.hash(Data())
        let derived = tlsExpandLabel(secret: exporterMasterSecret,
                                     label: String(decoding: label, as: UTF8.self),
                                     context: emptyContextHash, length: 32)
        return tlsExpandLabel(secret: derived, label: "exporter", context: emptyContextHash, length: length)
    }

    // MARK: 记录层

    private func sendHandshakeMessages(_ messages: [[UInt8]]) throws {
        let payload = messages.flatMap { $0 }
        try sendEncrypted(type: 22, payload: payload)
    }

    private func sendEncrypted(type: UInt8, payload: [UInt8]) throws {
        guard let cipher = writeCipher else { throw AdbError.protocolViolation("TLS：写密钥缺失") }
        var inner = payload
        inner.append(type)
        let nonce = AesGcm.gcmNonce(iv: writeIV, sequence: writeSequence)
        let length = inner.count + AesGcm.tagSize
        let aad: [UInt8] = [0x17, 0x03, 0x03,
                            UInt8(truncatingIfNeeded: length >> 8), UInt8(truncatingIfNeeded: length)]
        let sealed = cipher.seal(plaintext: inner, nonce: nonce, aad: aad)
        writeSequence += 1
        var record = aad
        record.append(contentsOf: sealed.ciphertext)
        record.append(contentsOf: sealed.tag)
        try channel.write(Data(record))
    }

    private func decrypt(cipher: AesGcm, iv: [UInt8], sequence: inout UInt64, record: [UInt8]) -> [UInt8]? {
        guard record.count >= AesGcm.tagSize else { return nil }
        let nonce = AesGcm.gcmNonce(iv: iv, sequence: sequence)
        let aad: [UInt8] = [0x17, 0x03, 0x03,
                            UInt8(truncatingIfNeeded: record.count >> 8), UInt8(truncatingIfNeeded: record.count)]
        let body = Array(record.dropLast(AesGcm.tagSize))
        let tag = Array(record.suffix(AesGcm.tagSize))
        guard let plain = cipher.open(ciphertext: body, tag: tag, nonce: nonce, aad: aad) else { return nil }
        sequence += 1
        return plain
    }

    private func sendRecord(type: UInt8, payload: [UInt8]) throws {
        var record: [UInt8] = [type, 0x03, 0x03,
                               UInt8(truncatingIfNeeded: payload.count >> 8),
                               UInt8(truncatingIfNeeded: payload.count)]
        record.append(contentsOf: payload)
        try channel.write(Data(record))
    }

    private func fillIncoming(_ count: Int) throws {
        while incoming.count < count {
            let chunk = try channel.read(max: max(count - incoming.count, 4096))
            if chunk.isEmpty { throw AdbError.connectionClosed }
            incoming.append(contentsOf: [UInt8](chunk))
        }
    }

    private func readRecord() throws -> (UInt8, [UInt8]) {
        try fillIncoming(5)
        let header = Array(incoming[0..<5])
        let length = (Int(header[3]) << 8) | Int(header[4])
        guard length <= 18432 else { throw AdbError.protocolViolation("TLS：记录超长 \(length)") }
        try fillIncoming(5 + length)
        let payload = Array(incoming[5..<(5 + length)])
        incoming.removeFirst(5 + length)
        return (header[0], payload)
    }

    private func serverAlert(_ payload: [UInt8]) -> String {
        guard payload.count >= 2 else { return "未知" }
        return "level=\(payload[0]) desc=\(payload[1])"
    }

    // MARK: 应用数据

    /// 满足 AdbChannel 的单参数写（带默认值的版本不能当协议实现）
    func write(_ data: Data) throws {
        try write(data, chunkSize: 16000)
    }

    func write(_ data: Data, chunkSize: Int) throws {
        var offset = 0
        let bytes = [UInt8](data)
        while offset < bytes.count {
            let size = min(chunkSize, bytes.count - offset)
            try sendEncrypted(type: 23, payload: Array(bytes[offset..<(offset + size)]))
            offset += size
        }
    }

    func read(max: Int) throws -> Data {
        while appBuffer.isEmpty {
            let (type, payload) = try readRecord()
            if type == 21 {
                if payload.count >= 2, payload[1] == 0 { throw AdbError.connectionClosed }
                throw AdbError.io("TLS 告警：\(serverAlert(payload))")
            }
            guard type == 23 else { continue }
            guard let cipher = readCipher else { throw AdbError.protocolViolation("TLS：读密钥缺失") }
            guard let plain = decrypt(cipher: cipher, iv: readIV, sequence: &readSequence, record: payload) else {
                throw AdbError.protocolViolation("TLS：应用记录解密失败")
            }
            guard let inner = plain.last else { continue }
            let content = Array(plain.dropLast())
            switch inner {
            case 23:
                appBuffer.append(contentsOf: content)
            case 21:
                throw AdbError.io("TLS 告警：\(serverAlert([UInt8](content)))")
            case 22:
                continue // NewSessionTicket / KeyUpdate 等握手后消息直接忽略
            default:
                continue
            }
        }
        let size = min(max, appBuffer.count)
        let chunk = Array(appBuffer[0..<size])
        appBuffer.removeFirst(size)
        return Data(chunk)
    }

    // MARK: 报文构造

    private func buildHandshakeMessage(type: UInt8, body: [UInt8]) -> [UInt8] {
        var message: [UInt8] = [type,
                                UInt8(truncatingIfNeeded: body.count >> 16),
                                UInt8(truncatingIfNeeded: body.count >> 8),
                                UInt8(truncatingIfNeeded: body.count)]
        message.append(contentsOf: body)
        return message
    }

    private func buildCertificateMessage(certificate: [UInt8]) -> [UInt8] {
        // TLS 1.3 的 Certificate 先有 certificate_request_context（这里为空）
        var body: [UInt8] = [0x00]
        var entry: [UInt8] = []
        entry.append(UInt8(truncatingIfNeeded: certificate.count >> 16))
        entry.append(UInt8(truncatingIfNeeded: certificate.count >> 8))
        entry.append(UInt8(truncatingIfNeeded: certificate.count))
        entry.append(contentsOf: certificate)
        entry.append(contentsOf: [0x00, 0x00]) // 无扩展
        if !certificate.isEmpty {
            body.append(UInt8(truncatingIfNeeded: entry.count >> 16))
            body.append(UInt8(truncatingIfNeeded: entry.count >> 8))
            body.append(UInt8(truncatingIfNeeded: entry.count))
            body.append(contentsOf: entry)
        } else {
            body.append(contentsOf: [0x00, 0x00, 0x00])
        }
        return buildHandshakeMessage(type: 11, body: body)
    }

    private func buildClientHello(publicKey: [UInt8]) -> [UInt8] {
        var body: [UInt8] = [0x03, 0x03]
        body.append(contentsOf: RsaPadding.randomBytes(32))
        let sessionID = RsaPadding.randomBytes(32)
        body.append(UInt8(sessionID.count))
        body.append(contentsOf: sessionID)
        body.append(contentsOf: [0x00, 0x02, 0x13, 0x01])  // TLS_AES_128_GCM_SHA256
        body.append(contentsOf: [0x01, 0x00])              // null 压缩

        var extensions: [UInt8] = []
        // supported_versions
        extensions.append(contentsOf: [0x00, 0x2b, 0x00, 0x03, 0x02, 0x03, 0x04])
        // supported_groups: x25519
        extensions.append(contentsOf: [0x00, 0x0a, 0x00, 0x04, 0x00, 0x02, 0x00, 0x1d])
        // signature_algorithms
        extensions.append(contentsOf: [0x00, 0x0d, 0x00, 0x08, 0x00, 0x06, 0x08, 0x04, 0x04, 0x03, 0x04, 0x01])
        // key_share
        extensions.append(contentsOf: [0x00, 0x33, 0x00, 0x26, 0x00, 0x24, 0x00, 0x1d, 0x00, 0x20])
        extensions.append(contentsOf: publicKey)

        body.append(UInt8(truncatingIfNeeded: extensions.count >> 8))
        body.append(UInt8(truncatingIfNeeded: extensions.count))
        body.append(contentsOf: extensions)
        return buildHandshakeMessage(type: 1, body: body)
    }
}

// MARK: - 把 TLS 客户端包装成 AdbChannel

final class TlsChannel: AdbChannel {
    private let tls: Tls13Client

    init(host: String, port: UInt16, certificate: Data?, signer: RsaRawSigner?, timeout: TimeInterval = 10) throws {
        let socket = try SocketChannel(host: host, port: port, timeout: timeout)
        tls = Tls13Client(channel: socket, certificate: certificate, signer: signer)
        do {
            try tls.handshake()
        } catch {
            socket.close()
            throw error
        }
    }

    var exportedKeyMaterial: [UInt8] { tls.exportKeyingMaterial() }

    func read(max: Int) throws -> Data { try tls.read(max: max) }
    func write(_ data: Data) throws { try tls.write(data) }
    func close() { tls.close() }
    func setReadTimeout(_ seconds: TimeInterval) { tls.setReadTimeout(seconds) }
}
