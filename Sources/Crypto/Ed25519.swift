import Foundation

// MARK: - 素域 2^255-19（5×51 位表示）

typealias Fe = [UInt64]

private let mask51: UInt64 = (1 << 51) - 1

 func feZero() -> Fe { [0, 0, 0, 0, 0] }
 func feOne() -> Fe { [1, 0, 0, 0, 0] }
 func feTwo() -> Fe { [2, 0, 0, 0, 0] }

 func feCarry(_ input: Fe) -> Fe {
    var r = input
    for _ in 0..<2 {
        r[1] = r[1] &+ (r[0] >> 51); r[0] &= mask51
        r[2] = r[2] &+ (r[1] >> 51); r[1] &= mask51
        r[3] = r[3] &+ (r[2] >> 51); r[2] &= mask51
        r[4] = r[4] &+ (r[3] >> 51); r[3] &= mask51
        r[0] = r[0] &+ 19 &* (r[4] >> 51); r[4] &= mask51
    }
    return r
}

 func feAdd(_ a: Fe, _ b: Fe) -> Fe {
    var r = [UInt64](repeating: 0, count: 5)
    for i in 0..<5 { r[i] = a[i] &+ b[i] }
    return feCarry(r)
}

 func feSub(_ a: Fe, _ b: Fe) -> Fe {
    // 加上 2p 保证非负：2p = 2^256 - 38
    var r = [UInt64](repeating: 0, count: 5)
    let twoP: [UInt64] = [(1 << 52) - 38, (1 << 52) - 2, (1 << 52) - 2, (1 << 52) - 2, (1 << 52) - 2]
    for i in 0..<5 { r[i] = a[i] &+ twoP[i] &- b[i] }
    return feCarry(r)
}

 func feNeg(_ a: Fe) -> Fe { feSub(feZero(), a) }

/// 128 位累加器
struct Acc {
    var lo: UInt64 = 0
    var hi: UInt64 = 0

    mutating func add(_ a: UInt64, _ b: UInt64, times19: Bool = false) {
        let x = times19 ? a &* 19 : a
        let product = x.multipliedFullWidth(by: b)
        let (sum, carry) = lo.addingReportingOverflow(product.low)
        lo = sum
        hi = hi &+ product.high &+ (carry ? 1 : 0)
    }
}

 func feMul(_ a: Fe, _ b: Fe) -> Fe {
    var c0 = Acc(), c1 = Acc(), c2 = Acc(), c3 = Acc(), c4 = Acc()

    c0.add(a[0], b[0])
    c0.add(a[1], b[4], times19: true)
    c0.add(a[2], b[3], times19: true)
    c0.add(a[3], b[2], times19: true)
    c0.add(a[4], b[1], times19: true)

    c1.add(a[0], b[1])
    c1.add(a[1], b[0])
    c1.add(a[2], b[4], times19: true)
    c1.add(a[3], b[3], times19: true)
    c1.add(a[4], b[2], times19: true)

    c2.add(a[0], b[2])
    c2.add(a[1], b[1])
    c2.add(a[2], b[0])
    c2.add(a[3], b[4], times19: true)
    c2.add(a[4], b[3], times19: true)

    c3.add(a[0], b[3])
    c3.add(a[1], b[2])
    c3.add(a[2], b[1])
    c3.add(a[3], b[0])
    c3.add(a[4], b[4], times19: true)

    c4.add(a[0], b[4])
    c4.add(a[1], b[3])
    c4.add(a[2], b[2])
    c4.add(a[3], b[1])
    c4.add(a[4], b[0])

    var r = [UInt64](repeating: 0, count: 5)
    var carry: UInt64 = 0

    // 把 carry 加进 (lo, hi) 组成的 128 位累加器，溢出要进到高位，否则会静默丢位
    func value(_ acc: Acc, plus carry: UInt64) -> UInt64 {
        let (sum, overflow) = acc.lo.addingReportingOverflow(carry)
        let high = overflow ? acc.hi &+ 1 : acc.hi
        return (sum >> 51) | (high << 13)
    }

    r[0] = c0.lo & mask51
    carry = value(c0, plus: 0)

    let s1 = c1.lo &+ carry
    let o1 = s1 < c1.lo
    r[1] = s1 & mask51
    carry = (s1 >> 51) | ((o1 ? c1.hi &+ 1 : c1.hi) << 13)

    let s2 = c2.lo &+ carry
    let o2 = s2 < c2.lo
    r[2] = s2 & mask51
    carry = (s2 >> 51) | ((o2 ? c2.hi &+ 1 : c2.hi) << 13)

    let s3 = c3.lo &+ carry
    let o3 = s3 < c3.lo
    r[3] = s3 & mask51
    carry = (s3 >> 51) | ((o3 ? c3.hi &+ 1 : c3.hi) << 13)

    let s4 = c4.lo &+ carry
    let o4 = s4 < c4.lo
    r[4] = s4 & mask51
    carry = (s4 >> 51) | ((o4 ? c4.hi &+ 1 : c4.hi) << 13)

    r[0] = r[0] &+ 19 &* carry
    return feCarry(r)
}

 func feSq(_ a: Fe) -> Fe { feMul(a, a) }

 func feMulSmall(_ a: Fe, _ k: UInt64) -> Fe {
    // a[i] 最多 51 位、k 可能 17 位，乘积会超出 64 位，必须按 128 位累加
    var r = [UInt64](repeating: 0, count: 5)
    var carry: UInt64 = 0
    for i in 0..<5 {
        let product = a[i].multipliedFullWidth(by: k)
        let (low, overflow) = product.low.addingReportingOverflow(carry)
        let high = product.high &+ (overflow ? 1 : 0)
        r[i] = low & mask51
        carry = (low >> 51) | (high << 13)
    }
    r[0] = r[0] &+ 19 &* carry
    return feCarry(r)
}

 func feFromBytes(_ b: [UInt8]) -> Fe {
    func load(_ offset: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(b[offset + i]) << UInt64(8 * i) }
        return v
    }
    let l0 = load(0) & mask51
    let l1 = (load(6) >> 3) & mask51
    let l2 = (load(12) >> 6) & mask51
    let l3 = (load(19) >> 1) & mask51
    let l4 = (load(24) >> 12) & mask51
    return [l0, l1, l2, l3, l4]
}

/// 完全规约到 [0, p) 后序列化成 32 字节小端
 func feToBytes(_ input: Fe) -> [UInt8] {
    let h = feCarry(feCarry(input))

    // 转成 4×64 位
    var x = [UInt64](repeating: 0, count: 4)
    x[0] = h[0] | (h[1] << 51)
    x[1] = (h[1] >> 13) | (h[2] << 38)
    x[2] = (h[2] >> 26) | (h[3] << 25)
    x[3] = (h[3] >> 39) | (h[4] << 12)

    // p = 2^255 - 19
    let p: [UInt64] = [0xffffffffffffffed, 0xffffffffffffffff, 0xffffffffffffffff, 0x7fffffffffffffff]

    var geP = false
    for i in stride(from: 3, through: 0, by: -1) {
        if x[i] != p[i] { geP = x[i] > p[i]; break }
        if i == 0 { geP = true }
    }
    if geP {
        var borrow: UInt64 = 0
        for i in 0..<4 {
            let (diff, b1) = x[i].subtractingReportingOverflow(p[i])
            let (diff2, b2) = diff.subtractingReportingOverflow(borrow)
            x[i] = diff2
            borrow = (b1 || b2) ? 1 : 0
        }
    }

    var out = [UInt8](repeating: 0, count: 32)
    for i in 0..<4 {
        for j in 0..<8 { out[i * 8 + j] = UInt8((x[i] >> UInt64(8 * j)) & 0xff) }
    }
    return out
}

 func feIsNegative(_ a: Fe) -> Bool { feToBytes(a)[0] & 1 == 1 }

 func feEqual(_ a: Fe, _ b: Fe) -> Bool { feToBytes(a) == feToBytes(b) }

 func fePow(_ base: Fe, _ exponent: [UInt8]) -> Fe {
    var result = feOne()
    var started = false
    for byteIndex in stride(from: exponent.count - 1, through: 0, by: -1) {
        for bit in stride(from: 7, through: 0, by: -1) {
            if started { result = feSq(result) }
            if (exponent[byteIndex] >> UInt8(bit)) & 1 == 1 {
                result = started ? feMul(result, base) : base
                started = true
            }
        }
    }
    return result
}

 func feInvert(_ a: Fe) -> Fe {
    // p-2
    var e = [UInt8](repeating: 0xff, count: 32)
    e[0] = 0xeb
    e[31] = 0x7f
    return fePow(a, e)
}

 func fePowP58(_ a: Fe) -> Fe {
    // (p-5)/8
    var e = [UInt8](repeating: 0xff, count: 32)
    e[0] = 0xfd
    e[31] = 0x0f
    return fePow(a, e)
}

// MARK: - 常量

private let dBytes: [UInt8] = [
    0xa3, 0x78, 0x59, 0x13, 0xca, 0x4d, 0xeb, 0x75, 0xab, 0xd8, 0x41, 0x41, 0x4d, 0x0a, 0x70, 0x00,
    0x98, 0xe8, 0x79, 0x77, 0x79, 0x40, 0xc7, 0x8c, 0x73, 0xfe, 0x6f, 0x2b, 0xee, 0x6c, 0x03, 0x52,
]
private let d2Bytes: [UInt8] = [
    0x59, 0xf1, 0xb2, 0x26, 0x94, 0x9b, 0xd6, 0xeb, 0x56, 0xb1, 0x83, 0x82, 0x9a, 0x14, 0xe0, 0x00,
    0x30, 0xd1, 0xf3, 0xee, 0xf2, 0x80, 0x8e, 0x19, 0xe7, 0xfc, 0xdf, 0x56, 0xdc, 0xd9, 0x06, 0x24,
]
private let sqrtMBytes: [UInt8] = [
    0xb0, 0xa0, 0x0e, 0x4a, 0x27, 0x1b, 0xee, 0xc4, 0x78, 0xe4, 0x2f, 0xad, 0x06, 0x18, 0x43, 0x2f,
    0xa7, 0xd7, 0xfb, 0x3d, 0x99, 0x00, 0x4d, 0x2b, 0x0b, 0xdf, 0xc1, 0x4f, 0x80, 0x24, 0x83, 0x2b,
]

/// 曲线阶 l = 2^252 + 27742317777372353535851937790883648493
private let orderBytes: [UInt8] = [
    0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58, 0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10,
]

// MARK: - 点（扩展坐标 X:Y:Z:T）

struct GePoint {
    var X: Fe
    var Y: Fe
    var Z: Fe
    var T: Fe

    static func identity() -> GePoint {
        GePoint(X: feZero(), Y: feOne(), Z: feOne(), T: feZero())
    }
}

private var cachedD2: Fe?
private var cachedSqrtM: Fe?

private func d2() -> Fe {
    if let value = cachedD2 { return value }
    let value = feFromBytes(d2Bytes)
    cachedD2 = value
    return value
}

private func sqrtM1() -> Fe {
    if let value = cachedSqrtM { return value }
    let value = feFromBytes(sqrtMBytes)
    cachedSqrtM = value
    return value
}

private func geAdd(_ p: GePoint, _ q: GePoint) -> GePoint {
    let a = feMul(feSub(p.Y, p.X), feSub(q.Y, q.X))
    let b = feMul(feAdd(p.Y, p.X), feAdd(q.Y, q.X))
    let c = feMul(feMul(p.T, q.T), d2())
    let d = feMulSmall(feMul(p.Z, q.Z), 2)
    let e = feSub(b, a)
    let f = feSub(d, c)
    let g = feAdd(d, c)
    let h = feAdd(b, a)
    return GePoint(X: feMul(e, f), Y: feMul(g, h), Z: feMul(f, g), T: feMul(e, h))
}

private func geDouble(_ p: GePoint) -> GePoint {
    let a = feSq(p.X)
    let b = feSq(p.Y)
    let c = feMulSmall(feSq(p.Z), 2)
    let d = feNeg(a)
    let e = feSub(feSub(feSq(feAdd(p.X, p.Y)), a), b)
    let g = feAdd(d, b)
    let f = feSub(g, c)
    let h = feSub(d, b)
    return GePoint(X: feMul(e, f), Y: feMul(g, h), Z: feMul(f, g), T: feMul(e, h))
}

private func geNeg(_ p: GePoint) -> GePoint {
    GePoint(X: feNeg(p.X), Y: p.Y, Z: p.Z, T: feNeg(p.T))
}

private func geEncode(_ p: GePoint) -> [UInt8] {
    let zInv = feInvert(p.Z)
    let x = feMul(p.X, zInv)
    let y = feMul(p.Y, zInv)
    var out = feToBytes(y)
    if feIsNegative(x) { out[31] |= 0x80 }
    return out
}

private func geDecode(_ bytes: [UInt8]) -> GePoint? {
    var b = bytes
    let sign = (b[31] & 0x80) != 0
    b[31] &= 0x7f
    let y = feFromBytes(b)
    // y 必须 < p
    if feToBytes(y) != b { return nil }

    let y2 = feSq(y)
    let u = feSub(y2, feOne())
    let v = feAdd(feMul(y2, feFromBytes(dBytes)), feOne())

    let v3 = feMul(feSq(v), v)
    let v7 = feMul(feSq(v3), v)
    var x = feMul(feMul(u, v3), fePowP58(feMul(u, v7)))

    let check = feMul(v, feSq(x))
    if feEqual(check, u) {
        // ok
    } else if feEqual(check, feNeg(u)) {
        x = feMul(x, sqrtM1())
    } else {
        return nil
    }

    if feIsNegative(x) != sign { x = feNeg(x) }
    if x == feZero() && sign { return nil }

    return GePoint(X: x, Y: y, Z: feOne(), T: feMul(x, y))
}

/// base point（Ed25519 标准基点）
private func geBase() -> GePoint {
    var bytes = [UInt8](repeating: 0x66, count: 32)
    bytes[0] = 0x58
    return geDecode(bytes)!
}

func ed25519ScalarMult(_ scalar: [UInt8], point: GePoint? = nil) -> [UInt8] {
    let p = point ?? geBase()
    var q = GePoint.identity()
    for i in stride(from: 255, through: 0, by: -1) {
        q = geDouble(q)
        if (scalar[i >> 3] >> UInt8(i & 7)) & 1 == 1 {
            q = geAdd(q, p)
        }
    }
    return geEncode(q)
}

func ed25519Encode(_ p: GePoint) -> [UInt8] { geEncode(p) }
func ed25519Decode(_ b: [UInt8]) -> GePoint? { geDecode(b) }
func ed25519Add(_ a: GePoint, _ b: GePoint) -> GePoint { geAdd(a, b) }
func ed25519Neg(_ a: GePoint) -> GePoint { geNeg(a) }
func ed25519Base() -> GePoint { geBase() }

func ed25519ScalarMultPoint(_ scalar: [UInt8], _ point: GePoint) -> GePoint {
    var q = GePoint.identity()
    for i in stride(from: 255, through: 0, by: -1) {
        q = geDouble(q)
        if (scalar[i >> 3] >> UInt8(i & 7)) & 1 == 1 {
            q = geAdd(q, point)
        }
    }
    return q
}

// MARK: - 标量规约（mod l）

private func orderLimbs() -> [UInt64] {
    var limbs = [UInt64](repeating: 0, count: 4)
    for i in 0..<4 {
        var v: UInt64 = 0
        for j in 0..<8 { v |= UInt64(orderBytes[i * 8 + j]) << UInt64(8 * j) }
        limbs[i] = v
    }
    return limbs
}

private func geq(_ a: [UInt64], _ b: [UInt64]) -> Bool {
    for i in stride(from: max(a.count, b.count) - 1, through: 0, by: -1) {
        let x = i < a.count ? a[i] : 0
        let y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return true
}

private func subInPlace(_ a: inout [UInt64], _ b: [UInt64]) {
    var borrow: UInt64 = 0
    for i in 0..<a.count {
        let y = i < b.count ? b[i] : 0
        let (d1, b1) = a[i].subtractingReportingOverflow(y)
        let (d2, b2) = d1.subtractingReportingOverflow(borrow)
        a[i] = d2
        borrow = (b1 || b2) ? 1 : 0
    }
}

/// 把 64 字节小端整数规约到 mod l，返回 32 字节
func scReduce(_ input: [UInt8]) -> [UInt8] {
    let order = orderLimbs()
    var acc = [UInt64](repeating: 0, count: 5)
    for bit in stride(from: 511, through: 0, by: -1) {
        var carry = UInt64((input[bit >> 3] >> UInt8(bit & 7)) & 1)
        for i in 0..<5 {
            let next = acc[i] >> 63
            acc[i] = (acc[i] << 1) | carry
            carry = next
        }
        if geq(acc, order) { subInPlace(&acc, order) }
    }

    var out = [UInt8](repeating: 0, count: 32)
    for i in 0..<4 {
        for j in 0..<8 { out[i * 8 + j] = UInt8((acc[i] >> UInt64(8 * j)) & 0xff) }
    }
    return out
}

/// 32 字节小端标量乘 8（结果仍 32 字节，允许最高位溢出到 bit255）
func scMul8(_ scalar: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    var carry: UInt16 = 0
    for i in 0..<32 {
        let v = UInt16(scalar[i]) << 3 | carry
        out[i] = UInt8(v & 0xff)
        carry = v >> 8
    }
    return out
}

/// 32 字节小端标量加 l 的倍数（mask 位：1→+l、2→+2l、4→+4l），结果截断到 32 字节
func scAddOrderMultiples(_ scalar: [UInt8], bits: UInt8) -> [UInt8] {
    var value = scalar
    var multiple = orderBytes
    for bit in 0..<3 {
        if bits & (1 << UInt8(bit)) != 0 {
            var carry: UInt16 = 0
            for i in 0..<32 {
                let v = UInt16(value[i]) &+ UInt16(multiple[i]) &+ carry
                value[i] = UInt8(v & 0xff)
                carry = v >> 8
            }
        }
        // multiple *= 2
        var carry: UInt16 = 0
        for i in 0..<32 {
            let v = (UInt16(multiple[i]) << 1) | carry
            multiple[i] = UInt8(v & 0xff)
            carry = v >> 8
        }
    }
    return value
}
