import Foundation

// MARK: - 配对码配对

/// AOSP 配对通道：TLS 1.3（客户端证书）→ EKM 拼到配对码后面当 SPAKE2 密码
/// → AES-128-GCM 通道交换 8196 字节 PeerInfo（内含本机 ADB 公钥）。
final class AdbPairingClient {
    struct Outcome {
        let peerType: UInt32
        let peerName: String?
        let publicKeySize: Int
    }

    private enum PacketType: UInt8 {
        case spake2Message = 0
        case peerInfo = 1
    }

    /// AOSP `struct PeerInfo { uint32 type; uint8 data[8188]; }` —— 整个结构正好 8192 字节
    private static let peerInfoSize = 8192
    private static let peerInfoDataSize = 8192 - 4
    private static let peerTypeRsaPublicKey: UInt32 = 1
    private static let clientName: [UInt8] = Array("adb pair client".utf8) + [0]
    private static let serverName: [UInt8] = Array("adb pair server".utf8) + [0]

    private let host: String
    private let port: UInt16
    private let code: String
    private let certificate: Data
    private let signer: RsaRawSigner
    private let publicKeyBlob: Data

    /// 阶段回调：给界面显示「卡在哪一步」
    var onPhase: ((String) -> Void)?

    private var channel: AdbChannel?
    private var tls: Tls13Client?

    init(host: String, port: UInt16, code: String, publicKeyBlob: Data,
         certificate: Data, signer: RsaRawSigner) {
        self.host = host
        self.port = port
        self.code = code
        self.certificate = certificate
        self.signer = signer
        self.publicKeyBlob = publicKeyBlob
    }

    func run() throws -> Outcome {
        do {
            return try perform()
        } catch AdbError.connectionClosed {
            throw AdbError.protocolViolation("设备断开了配对连接：配对码不对，或设备上取消了配对")
        }
    }

    private func perform() throws -> Outcome {
        let socket = try SocketChannel(host: host, port: port, timeout: 10)
        channel = socket
        // 分阶段超时：卡住时能尽快给出原因，而不是一直等
        onPhase?("已连上配对端口，TLS 握手中…")
        socket.setReadTimeout(20)
        let tls = Tls13Client(channel: socket, certificate: certificate, signer: signer)
        self.tls = tls
        try tls.handshake()
        onPhase?("TLS 完成，交换 SPAKE2…")
        socket.setReadTimeout(25)

        // 密码 = 配对码 + TLS 导出的 64 字节密钥材料
        var password = Array(code.utf8)
        password.append(contentsOf: tls.exportKeyingMaterial(length: 64))

        let spake2 = Spake2(role: .alice, myName: AdbPairingClient.clientName,
                            theirName: AdbPairingClient.serverName)
        let myMessage = spake2.generateMessage(password: password, seed: RsaPadding.randomBytes(64))
        guard myMessage.count == 32 else {
            throw AdbError.protocolViolation("SPAKE2 消息长度异常")
        }

        try writePacket(type: .spake2Message, payload: myMessage)
        let (_, theirMessage) = try readPacket(expected: .spake2Message)
        guard theirMessage.count == 32 else {
            throw AdbError.protocolViolation("对端 SPAKE2 消息长度异常")
        }
        guard let keyMaterial = spake2.processMessage(theirMessage) else {
            throw AdbError.protocolViolation("SPAKE2 校验失败（配对码可能不对）")
        }

        let cipher = try PairingCipher(keyMaterial: keyMaterial)

        // PeerInfo：本机 RSA 公钥（524 字节 android_pubkey），设备会写进 adb_keys
        var peerInfo = [UInt8](repeating: 0, count: AdbPairingClient.peerInfoSize)
        let type = AdbPairingClient.peerTypeRsaPublicKey
        peerInfo[0] = UInt8(truncatingIfNeeded: type)
        peerInfo[1] = UInt8(truncatingIfNeeded: type >> 8)
        peerInfo[2] = UInt8(truncatingIfNeeded: type >> 16)
        peerInfo[3] = UInt8(truncatingIfNeeded: type >> 24)
        let blob = [UInt8](publicKeyBlob)
        let copyLength = min(blob.count, AdbPairingClient.peerInfoDataSize)
        peerInfo.replaceSubrange(4..<(4 + copyLength), with: blob[0..<copyLength])

        onPhase?("SPAKE2 通过，正在发送本机公钥…")
        if let socket = channel as? SocketChannel { socket.setReadTimeout(45) }
        let sealed = cipher.encrypt(peerInfo)
        try writePacket(type: .peerInfo, payload: sealed)
        onPhase?("已发送公钥，等待设备确认…")

        let (_, peerPayload) = try readPacket(expected: .peerInfo)
        let plain = try cipher.decrypt(peerPayload)
        guard plain.count == AdbPairingClient.peerInfoSize else {
            throw AdbError.protocolViolation("对端 PeerInfo 结构异常（\(plain.count) 字节，期望 \(AdbPairingClient.peerInfoSize)）")
        }
        onPhase?("收到设备信息，配对完成")
        let peerType = UInt32(plain[0]) | (UInt32(plain[1]) << 8)
            | (UInt32(plain[2]) << 16) | (UInt32(plain[3]) << 24)
        return Outcome(peerType: peerType,
                       peerName: AdbPairingClient.parseName(Array(plain[4...])),
                       publicKeySize: blob.count)
    }

    func close() {
        tls = nil
        channel?.close()
        channel = nil
    }

    /// 用户点「取消配对」：关掉 socket，让阻塞中的读立刻返回
    func cancel() {
        close()
    }

    private static func parseName(_ data: [UInt8]) -> String? {
        var bytes: [UInt8] = []
        for byte in data {
            if byte == 0 { break }
            bytes.append(byte)
        }
        guard !bytes.isEmpty else { return nil }
        let text = String(decoding: bytes, as: UTF8.self)
        // 设备侧的 GUID 数据是二进制，能打印的才当名字用
        return text.allSatisfy { $0.isASCII && !$0.isNewline } ? text : nil
    }

    // MARK: 报文

    private func writePacket(type: PacketType, payload: [UInt8]) throws {
        guard let tls else { throw AdbError.notConnected }
        var header: [UInt8] = [1, type.rawValue]
        let size = UInt32(payload.count)
        header.append(contentsOf: [
            UInt8(truncatingIfNeeded: size >> 24),
            UInt8(truncatingIfNeeded: size >> 16),
            UInt8(truncatingIfNeeded: size >> 8),
            UInt8(truncatingIfNeeded: size),
        ])
        try tls.write(Data(header))
        try tls.write(Data(payload))
    }

    private func readPacket(expected: PacketType) throws -> (UInt8, [UInt8]) {
        guard let tls else { throw AdbError.notConnected }
        let headerBytes = try readFully(6)
        guard headerBytes[0] == 1 else {
            throw AdbError.protocolViolation("配对报文版本不支持：\(headerBytes[0])")
        }
        guard headerBytes[1] == expected.rawValue else {
            throw AdbError.protocolViolation("配对报文类型异常：\(headerBytes[1])")
        }
        let size = (UInt32(headerBytes[2]) << 24) | (UInt32(headerBytes[3]) << 16)
            | (UInt32(headerBytes[4]) << 8) | UInt32(headerBytes[5])
        guard size > 0, size <= 8192 * 2 else {
            throw AdbError.protocolViolation("配对报文长度异常：\(size)")
        }
        return (headerBytes[1], try readFully(Int(size)))
    }

    private func readFully(_ count: Int) throws -> [UInt8] {
        guard let tls else { throw AdbError.notConnected }
        var output: [UInt8] = []
        output.reserveCapacity(count)
        while output.count < count {
            let chunk = try tls.read(max: count - output.count)
            if chunk.isEmpty { throw AdbError.connectionClosed }
            output.append(contentsOf: [UInt8](chunk))
        }
        return output
    }
}

// MARK: - 配对通道上的 AES-128-GCM

final class PairingCipher {
    private let cipher: AesGcm
    private var encryptSequence: UInt64 = 0
    private var decryptSequence: UInt64 = 0

    init(keyMaterial: [UInt8]) throws {
        let prk = Hkdf256.extract(salt: [], ikm: keyMaterial)
        let key = Hkdf256.expandLabel(prk: prk,
                                      info: Array("adb pairing_auth aes-128-gcm key".utf8),
                                      length: 16)
        guard key.count == 16 else { throw AdbError.protocolViolation("配对密钥派生失败") }
        cipher = AesGcm(key: key)
    }

    /// AOSP 的 nonce：12 字节全零，把序号（小端）摆在最前面 8 字节
    private func nonce(_ sequence: UInt64) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 12)
        var value = sequence
        for index in 0..<8 {
            bytes[index] = UInt8(truncatingIfNeeded: value)
            value >>= 8
        }
        return bytes
    }

    func encrypt(_ plaintext: [UInt8]) -> [UInt8] {
        let sealed = cipher.seal(plaintext: plaintext, nonce: nonce(encryptSequence), aad: [])
        encryptSequence += 1
        return sealed.ciphertext + sealed.tag
    }

    func decrypt(_ payload: [UInt8]) throws -> [UInt8] {
        guard payload.count > AesGcm.tagSize else {
            throw AdbError.protocolViolation("配对密文过短")
        }
        let body = Array(payload.dropLast(AesGcm.tagSize))
        let tag = Array(payload.suffix(AesGcm.tagSize))
        guard let plain = cipher.open(ciphertext: body, tag: tag,
                                      nonce: nonce(decryptSequence), aad: []) else {
            throw AdbError.protocolViolation("配对密文校验失败（配对码可能不对）")
        }
        decryptSequence += 1
        return plain
    }
}

// MARK: - 配对报错翻译

enum PairingDiagnostics {
    /// 把底层错误翻译成能直接照做的排查提示
    static func describe(_ error: Error) -> String {
        let raw = error.localizedDescription
        let lower = raw.lowercased()

        if lower.contains("reset") || lower.contains("broken pipe") || lower.contains("epipe") {
            return "设备主动断开了连接（\(raw)）。八成是配对码或配对端口已经过期：请在设备上退出再用「使用配对码配对设备」重新打开一次，用**新显示的端口和 6 位码**再试；如果设备上根本没弹确认框，也说明这次配对会话已经失效。"
        }
        if lower.contains("tls 告警") {
            let desc = alertDescription(in: raw)
            return "TLS 握手被设备拒绝：\(raw)\(desc)。\n- desc=51/decrypt_error：密钥不一致，通常是配对码不对；\n- desc=40/handshake_failure：设备不接受本次握手参数；\n- desc=42/bad_certificate：设备不接受本机证书。"
        }
        if lower.contains("timed out") || raw.contains("超时") || lower.contains("timeout") {
            return "等待设备响应超时：确认 iPad 与手机在同一 Wi-Fi（关掉 VPN/代理），端口填的是「配对端口」不是连接端口，并注意设备上的配对确认弹窗。"
        }
        if lower.contains("no route to host") || lower.contains("connection refused") || lower.contains("无法解析地址") {
            return "连不上这个地址/端口（\(raw)）：确认 IP 没变、配对端口是设备当前显示的那个，且设备没锁屏休眠。"
        }
        return raw
    }

    private static func alertDescription(in text: String) -> String {
        guard let range = text.range(of: "desc=") else { return "" }
        let number = String(text[range.upperBound...].prefix { $0.isNumber })
        switch number {
        case "40": return "（handshake_failure）"
        case "42": return "（bad_certificate）"
        case "47": return "（illegal_parameter）"
        case "51": return "（decrypt_error）"
        case "70": return "（protocol_version）"
        case "120": return "（no_application_protocol）"
        default: return ""
        }
    }
}
