import Foundation

// MARK: - X25519（TLS 1.3 密钥交换）

enum X25519 {
    /// RFC 7748 的固定基点
    static let basepoint: [UInt8] = {
        var bytes = [UInt8](repeating: 0, count: 32)
        bytes[0] = 9
        return bytes
    }()

    static func clamp(_ scalar: [UInt8]) -> [UInt8] {
        var bytes = scalar
        bytes[0] &= 248
        bytes[31] &= 127
        bytes[31] |= 64
        return bytes
    }

    static func sharedSecret(privateKey: [UInt8], peerPublic: [UInt8]) -> [UInt8] {
        let scalar = clamp(privateKey)
        var u = peerPublic
        u[31] &= 127

        let x1 = feFromBytes(u)
        var x2 = feOne()
        var z2 = feZero()
        var x3 = x1
        var z3 = feOne()
        var swap: UInt8 = 0

        for position in (0...254).reversed() {
            let bit = (scalar[position / 8] >> UInt8(position & 7)) & 1
            swap ^= bit
            if swap == 1 {
                (x2, x3) = (x3, x2)
                (z2, z3) = (z3, z2)
            }
            swap = bit

            let a = feAdd(x2, z2)
            let aa = feSq(a)
            let b = feSub(x2, z2)
            let bb = feSq(b)
            let e = feSub(aa, bb)
            let c = feAdd(x3, z3)
            let d = feSub(x3, z3)
            let da = feMul(d, a)
            let cb = feMul(c, b)
            let sum = feAdd(da, cb)
            let diff = feSub(da, cb)
            x3 = feSq(sum)
            z3 = feMul(x1, feSq(diff))
            x2 = feMul(aa, bb)
            z2 = feMul(e, feAdd(aa, feMulSmall(e, 121665)))
        }

        if swap == 1 {
            (x2, x3) = (x3, x2)
            (z2, z3) = (z3, z2)
        }

        let result = feMul(x2, feInvert(z2))
        return feToBytes(result)
    }

    static func publicKey(privateKey: [UInt8]) -> [UInt8] {
        sharedSecret(privateKey: privateKey, peerPublic: basepoint)
    }
}
