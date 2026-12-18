import Foundation

// MARK: - AES-128（GCM 只用加密方向）

struct Aes128 {
    private var roundKeys: [[UInt8]] = []

    private static let sbox: [UInt8] = [
        0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
        0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
        0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
        0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
        0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
        0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
        0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
        0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
        0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
        0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
        0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
        0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
        0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
        0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
        0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
        0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16
    ]

    private static let rcon: [UInt8] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36]

    init(key: [UInt8]) {
        precondition(key.count == 16, "AES-128 需要 16 字节密钥")
        var expanded = key
        var index = 0
        var rconIndex = 0
        while expanded.count < 176 {
            var temp = Array(expanded[(expanded.count - 4)..<expanded.count])
            if expanded.count % 16 == 0 {
                temp = [temp[1], temp[2], temp[3], temp[0]].map { Aes128.sbox[Int($0)] }
                temp[0] ^= Aes128.rcon[rconIndex]
                rconIndex += 1
            }
            for byte in temp {
                expanded.append(expanded[index] ^ byte)
                index += 1
            }
        }
        roundKeys = stride(from: 0, to: 176, by: 16).map { Array(expanded[$0..<($0 + 16)]) }
    }

    func encrypt(_ block: [UInt8]) -> [UInt8] {
        var state = block
        for index in 0..<16 { state[index] ^= roundKeys[0][index] }
        for round in 1...10 {
            state = Array(state.map { Aes128.sbox[Int($0)] })
            state = shiftRows(state)
            if round != 10 { state = mixColumns(state) }
            for index in 0..<16 { state[index] ^= roundKeys[round][index] }
        }
        return state
    }

    private func shiftRows(_ state: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        for row in 0..<4 {
            for column in 0..<4 {
                out[row + 4 * column] = state[row + 4 * ((column + row) % 4)]
            }
        }
        return out
    }

    private func mixColumns(_ state: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        for column in 0..<4 {
            let a0 = state[4 * column], a1 = state[4 * column + 1]
            let a2 = state[4 * column + 2], a3 = state[4 * column + 3]
            out[4 * column] = Aes128.xtime(a0) ^ (Aes128.xtime(a1) ^ a1) ^ a2 ^ a3
            out[4 * column + 1] = a0 ^ Aes128.xtime(a1) ^ (Aes128.xtime(a2) ^ a2) ^ a3
            out[4 * column + 2] = a0 ^ a1 ^ Aes128.xtime(a2) ^ (Aes128.xtime(a3) ^ a3)
            out[4 * column + 3] = (Aes128.xtime(a0) ^ a0) ^ a1 ^ a2 ^ Aes128.xtime(a3)
        }
        return out
    }

    private static func xtime(_ value: UInt8) -> UInt8 {
        ((value << 1) ^ ((value & 0x80) != 0 ? 0x1b : 0)) & 0xff
    }
}

// MARK: - AES-128-GCM

struct AesGcm {
    static let tagSize = 16

    private let cipher: Aes128
    private let h: [UInt8]

    init(key: [UInt8]) {
        cipher = Aes128(key: key)
        h = cipher.encrypt([UInt8](repeating: 0, count: 16))
    }

    static func gcmNonce(iv: [UInt8], sequence: UInt64) -> [UInt8] {
        var nonce = iv
        var value = sequence
        for index in (0..<8).reversed() {
            nonce[4 + index] ^= UInt8(truncatingIfNeeded: value)
            value >>= 8
        }
        return nonce
    }

    func seal(plaintext: [UInt8], nonce: [UInt8], aad: [UInt8]) -> (ciphertext: [UInt8], tag: [UInt8]) {
        let j0 = j0Block(nonce: nonce)
        var counter = j0
        increment(&counter)
        var ciphertext: [UInt8] = []
        ciphertext.reserveCapacity(plaintext.count)
        var stream = self.cipher.encrypt(counter)
        var position = 0
        while position < plaintext.count {
            if position > 0 && position % 16 == 0 {
                increment(&counter)
                stream = self.cipher.encrypt(counter)
            }
            ciphertext.append(plaintext[position] ^ stream[position % 16])
            position += 1
        }
        let tag = computeTag(h: h, j0: j0, aad: aad, ciphertext: ciphertext)
        return (ciphertext, tag)
    }

    func open(ciphertext: [UInt8], tag: [UInt8], nonce: [UInt8], aad: [UInt8]) -> [UInt8]? {
        let j0 = j0Block(nonce: nonce)
        let expected = computeTag(h: h, j0: j0, aad: aad, ciphertext: ciphertext)
        guard constantTimeEqual(expected, tag) else { return nil }
        var counter = j0
        increment(&counter)
        var stream = self.cipher.encrypt(counter)
        var plaintext: [UInt8] = []
        plaintext.reserveCapacity(ciphertext.count)
        var position = 0
        while position < ciphertext.count {
            if position > 0 && position % 16 == 0 {
                increment(&counter)
                stream = self.cipher.encrypt(counter)
            }
            plaintext.append(ciphertext[position] ^ stream[position % 16])
            position += 1
        }
        return plaintext
    }

    private func j0Block(nonce: [UInt8]) -> [UInt8] {
        var block = nonce
        block.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        return block
    }

    private func increment(_ counter: inout [UInt8]) {
        for index in (12..<16).reversed() {
            counter[index] = counter[index] &+ 1
            if counter[index] != 0 { return }
        }
    }

    private func computeTag(h: [UInt8], j0: [UInt8], aad: [UInt8], ciphertext: [UInt8]) -> [UInt8] {
        var y = [UInt8](repeating: 0, count: 16)
        var offset = 0
        while offset < aad.count {
            var block = [UInt8](repeating: 0, count: 16)
            for index in 0..<16 where offset + index < aad.count {
                block[index] = aad[offset + index]
            }
            y = multiply(xor(y, block), h)
            offset += 16
        }
        offset = 0
        while offset < ciphertext.count {
            var block = [UInt8](repeating: 0, count: 16)
            for index in 0..<16 where offset + index < ciphertext.count {
                block[index] = ciphertext[offset + index]
            }
            y = multiply(xor(y, block), h)
            offset += 16
        }
        var lengthBlock = [UInt8](repeating: 0, count: 16)
        let aadBits = UInt64(aad.count) * 8
        let textBits = UInt64(ciphertext.count) * 8
        for index in 0..<8 {
            lengthBlock[index] = UInt8(truncatingIfNeeded: aadBits >> (UInt64(7 - index) * 8))
            lengthBlock[8 + index] = UInt8(truncatingIfNeeded: textBits >> (UInt64(7 - index) * 8))
        }
        y = multiply(xor(y, lengthBlock), h)
        return xor(y, cipher.encrypt(j0))
    }

    private func xor(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        for index in 0..<16 { out[index] = a[index] ^ b[index] }
        return out
    }

    private func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<a.count { difference |= a[index] ^ b[index] }
        return difference == 0
    }

    /// GF(2^128) 乘法，位串行实现（记录长度有限，足够快且不易出错）
    private func multiply(_ x: [UInt8], _ h: [UInt8]) -> [UInt8] {
        var z = [UInt8](repeating: 0, count: 16)
        var v = h
        for byteIndex in 0..<16 {
            for bit in 0..<8 {
                if (x[byteIndex] >> (7 - UInt8(bit))) & 1 == 1 {
                    for index in 0..<16 { z[index] ^= v[index] }
                }
                let carry = v[15] & 1
                for index in (1..<16).reversed() {
                    v[index] = (v[index] >> 1) | ((v[index - 1] & 1) << 7)
                }
                v[0] >>= 1
                if carry == 1 { v[0] ^= 0xe1 }
            }
        }
        return z
    }
}
