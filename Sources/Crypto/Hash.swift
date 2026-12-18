import Foundation

// MARK: - SHA-256

/// 纯 Swift SHA-256（TLS 1.3 密钥调度与 HKDF 都需要）
struct Sha256Hash {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    private var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                                   0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    private var buffer: [UInt8] = []
    private var total: UInt64 = 0

    static let digestSize = 32
    static let blockSize = 64

    init() {}

    static func hash(_ data: Data) -> [UInt8] {
        var hasher = Sha256Hash()
        hasher.update(data)
        return hasher.finalize()
    }

    static func hash(_ bytes: [UInt8]) -> [UInt8] { hash(Data(bytes)) }

    mutating func update(_ data: Data) {
        buffer.append(contentsOf: data)
        total &+= UInt64(data.count)
        while buffer.count >= 64 {
            let block = Array(buffer[0..<64])
            buffer.removeFirst(64)
            compress(block)
        }
    }

    mutating func update(_ bytes: [UInt8]) { update(Data(bytes)) }

    mutating func finalize() -> [UInt8] {
        let bitLength = total &* 8
        var padding: [UInt8] = [0x80]
        let remainder = (buffer.count + 1) % 64
        let zeros = remainder <= 56 ? 56 - remainder : 120 - remainder
        padding.append(contentsOf: [UInt8](repeating: 0, count: zeros))
        for index in (0..<8).reversed() {
            padding.append(UInt8(truncatingIfNeeded: bitLength >> (UInt64(index) * 8)))
        }
        update(Data(padding))
        var out: [UInt8] = []
        out.reserveCapacity(32)
        for word in state {
            out.append(UInt8(truncatingIfNeeded: word >> 24))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word))
        }
        return out
    }

    private mutating func compress(_ block: [UInt8]) {
        var w = [UInt32](repeating: 0, count: 64)
        for index in 0..<16 {
            let offset = index * 4
            w[index] = (UInt32(block[offset]) << 24) | (UInt32(block[offset + 1]) << 16)
                | (UInt32(block[offset + 2]) << 8) | UInt32(block[offset + 3])
        }
        for index in 16..<64 {
            let s0 = rotr(w[index - 15], 7) ^ rotr(w[index - 15], 18) ^ (w[index - 15] >> 3)
            let s1 = rotr(w[index - 2], 17) ^ rotr(w[index - 2], 19) ^ (w[index - 2] >> 10)
            w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
        }

        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]

        for index in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ ch &+ Sha256Hash.k[index] &+ w[index]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj
            h = g; g = f; f = e
            e = d &+ temp1
            d = c; c = b; b = a
            a = temp1 &+ temp2
        }

        state[0] = state[0] &+ a
        state[1] = state[1] &+ b
        state[2] = state[2] &+ c
        state[3] = state[3] &+ d
        state[4] = state[4] &+ e
        state[5] = state[5] &+ f
        state[6] = state[6] &+ g
        state[7] = state[7] &+ h
    }

    private func rotr(_ value: UInt32, _ bits: UInt32) -> UInt32 {
        (value >> bits) | (value << (32 - bits))
    }
}

// MARK: - HMAC / HKDF（TLS 1.3 只用 SHA-256 版本）

enum Hmac256 {
    static func authenticate(key: [UInt8], message: [UInt8]) -> [UInt8] {
        var blockKey = key
        if blockKey.count > 64 {
            blockKey = Sha256Hash.hash(Data(blockKey))
        }
        if blockKey.count < 64 {
            blockKey.append(contentsOf: [UInt8](repeating: 0, count: 64 - blockKey.count))
        }
        let inner = blockKey.map { $0 ^ 0x36 }
        let outer = blockKey.map { $0 ^ 0x5c }
        var innerHasher = Sha256Hash()
        innerHasher.update(inner)
        innerHasher.update(message)
        let innerDigest = innerHasher.finalize()
        var outerHasher = Sha256Hash()
        outerHasher.update(outer)
        outerHasher.update(innerDigest)
        return outerHasher.finalize()
    }
}

enum Hkdf256 {
    static func extract(salt: [UInt8], ikm: [UInt8]) -> [UInt8] {
        let actualSalt = salt.isEmpty ? [UInt8](repeating: 0, count: 32) : salt
        return Hmac256.authenticate(key: actualSalt, message: ikm)
    }

    static func expandLabel(prk: [UInt8], info: [UInt8], length: Int) -> [UInt8] {
        var output: [UInt8] = []
        var previous: [UInt8] = []
        var counter: UInt8 = 1
        while output.count < length {
            var message = previous
            message.append(contentsOf: info)
            message.append(counter)
            previous = Hmac256.authenticate(key: prk, message: message)
            output.append(contentsOf: previous)
            counter &+= 1
        }
        return Array(output.prefix(length))
    }
}

/// TLS 1.3 的 HKDF-Expand-Label
func tlsExpandLabel(secret: [UInt8], label: String, context: [UInt8], length: Int) -> [UInt8] {
    var fullLabel = Array("tls13 ".utf8)
    fullLabel.append(contentsOf: Array(label.utf8))
    var info: [UInt8] = []
    info.append(UInt8(truncatingIfNeeded: length >> 8))
    info.append(UInt8(truncatingIfNeeded: length))
    info.append(UInt8(fullLabel.count))
    info.append(contentsOf: fullLabel)
    info.append(UInt8(context.count))
    info.append(contentsOf: context)
    return Hkdf256.expandLabel(prk: secret, info: info, length: length)
}

func tlsDeriveSecret(secret: [UInt8], label: String, transcript: [UInt8]) -> [UInt8] {
    tlsExpandLabel(secret: secret, label: label, context: Sha256Hash.hash(Data(transcript)), length: 32)
}
