import Foundation

/// ADB 配对使用的 SPAKE2（Ed25519 群），与 AOSP/BoringSSL 的 `SPAKE2_*` 行为一致
enum Spake2Role {
    case alice   // 配对请求方（手机）
    case bob     // 配对响应方（设备）
}

final class Spake2 {
    /// BoringSSL 里 M、N 两个掩码点（压缩编码）
    private static let mBytes: [UInt8] = [
        0x5a, 0xda, 0x7e, 0x4b, 0xf6, 0xdd, 0xd9, 0xad, 0xb6, 0x62, 0x6d, 0x32, 0x13, 0x1c, 0x6b, 0x5c,
        0x51, 0xa1, 0xe3, 0x47, 0xa3, 0x47, 0x8f, 0x53, 0xcf, 0xcf, 0x44, 0x1b, 0x88, 0xee, 0xd1, 0x2e,
    ]
    private static let nBytes: [UInt8] = [
        0x10, 0xe3, 0xdf, 0x0a, 0xe3, 0x7d, 0x8e, 0x7a, 0x99, 0xb5, 0xfe, 0x74, 0xb4, 0x46, 0x72, 0x10,
        0x3d, 0xbd, 0xdc, 0xbd, 0x06, 0xaf, 0x68, 0x0d, 0x71, 0x32, 0x9a, 0x11, 0x69, 0x3b, 0xc7, 0x78,
    ]

    let role: Spake2Role
    let myName: [UInt8]
    let theirName: [UInt8]

    private var privateKey: [UInt8] = []
    private var passwordHash: [UInt8] = []
    private var passwordScalar: [UInt8] = []
    private(set) var myMessage: [UInt8] = []
    private(set) var state: Int = 0

    init(role: Spake2Role, myName: [UInt8], theirName: [UInt8]) {
        self.role = role
        self.myName = myName
        self.theirName = theirName
    }

    /// seed 需为 64 字节随机数（与 BoringSSL 的 private_tmp 等价）
    func generateMessage(password: [UInt8], seed: [UInt8]) -> [UInt8] {
        precondition(state == 0, "SPAKE2 状态错误")
        precondition(seed.count == 64, "SPAKE2 seed 必须 64 字节")

        privateKey = scMul8(scReduce(seed))

        var hashed = Sha512.hash(password)
        passwordHash = hashed
        var pwScalar = scReduce(hashed)
        pwScalar = scAddOrderMultiples(pwScalar, bits: pwScalar[0] & 7)
        passwordScalar = pwScalar
        hashed.removeAll()

        let p = ed25519ScalarMultPoint(privateKey, ed25519Base())
        let maskPoint = ed25519Decode(role == .alice ? Self.mBytes : Self.nBytes)!
        let mask = ed25519ScalarMultPoint(pwScalar, maskPoint)
        myMessage = ed25519Encode(ed25519Add(p, mask))
        state = 1
        return myMessage
    }

    /// 处理对端消息，返回 64 字节共享密钥
    func processMessage(_ theirMessage: [UInt8]) -> [UInt8]? {
        guard state == 1, theirMessage.count == 32 else { return nil }
        guard let qStar = ed25519Decode(theirMessage) else { return nil }

        let peersMaskPoint = ed25519Decode(role == .alice ? Self.nBytes : Self.mBytes)!
        let peersMask = ed25519ScalarMultPoint(passwordScalar, peersMaskPoint)
        let q = ed25519Add(qStar, ed25519Neg(peersMask))
        let dhShared = ed25519Encode(ed25519ScalarMultPoint(privateKey, q))

        var input = [UInt8]()
        func appendField(_ field: [UInt8]) {
            var length = UInt64(field.count)
            for _ in 0..<8 {
                input.append(UInt8(length & 0xff))
                length >>= 8
            }
            input.append(contentsOf: field)
        }

        if role == .alice {
            appendField(myName)
            appendField(theirName)
            appendField(myMessage)
            appendField(theirMessage)
        } else {
            appendField(theirName)
            appendField(myName)
            appendField(theirMessage)
            appendField(myMessage)
        }
        appendField(dhShared)
        appendField(passwordHash)

        state = 2
        return Sha512.hash(input)
    }
}
