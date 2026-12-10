import Foundation
import CommonCrypto

/// 十六进制工具。APK 里到处是 hex 字符串，这里统一转换。
enum DkHex {
    static func data(_ hex: String) -> Data? {
        let s = hex.filter { !$0.isWhitespace }
        guard s.count % 2 == 0, !s.isEmpty else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(s.count / 2)
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(idx, offsetBy: 2)
            guard let b = UInt8(s[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        return Data(out)
    }

    static func string(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }
}

/// AES-CBC/NoPadding。APK 用 `AES/CBC/NoPadding` + 0x80 填充（padForAes），不用 PKCS7。
enum DkAes {
    static func cbc(_ input: Data, key: Data, iv: Data, encrypt: Bool) -> Data? {
        guard key.count == 16, iv.count == 16, input.count % 16 == 0 else { return nil }
        var out = Data(count: input.count)
        var moved = 0
        let status: Int32 = out.withUnsafeMutableBytes { ob -> Int32 in
            input.withUnsafeBytes { ib -> Int32 in
                key.withUnsafeBytes { kb -> Int32 in
                    iv.withUnsafeBytes { vb -> Int32 in
                        CCCrypt(encrypt ? CCOperation(kCCEncrypt) : CCOperation(kCCDecrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(0),
                                kb.baseAddress, kCCKeySizeAES128,
                                vb.baseAddress,
                                ib.baseAddress, input.count,
                                ob.baseAddress, input.count, &moved)
                    }
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess), moved == input.count else { return nil }
        return out
    }
}

/// 一帧的头部解析结果（对应 APK 的 BleFrame.Head）
struct DkFrameHead {
    let direction: UInt8
    let encrypt: UInt8
    let response: UInt8
    let subpackage: UInt8
    let fsn: UInt8
    let body: Data
}

/// 帧编解码。协议全部来自 apk 的 core/blekey/BleFrame.java：
/// SOF(0x5A) + 长度(2, = body+2) + flags + fsn + body + CRC16(2)
enum DkFrame {
    static let sof: UInt8 = 0x5A
    static let dirRequest: UInt8 = 0x10
    static let dirResponse: UInt8 = 0x00
    static let encYes: UInt8 = 0x08
    static let encNo: UInt8 = 0x00
    static let subStart: UInt8 = 1
    static let subCenter: UInt8 = 2
    static let subEnd: UInt8 = 3
    static let subAll: UInt8 = 0

    static func intBytes(_ value: Int, _ size: Int) -> Data {
        var out = [UInt8](repeating: 0, count: size)
        for i in 0..<size {
            out[(size - 1) - i] = UInt8((value >> (i * 8)) & 0xFF)
        }
        return Data(out)
    }

    /// 与 BleFrame.crc16 逐行一致（初值 0xFFFF）
    static func crc16(_ data: Data) -> UInt16 {
        var crc: UInt32 = 0xFFFF
        for b in data {
            var v: UInt32 = ((crc >> 8) | (crc << 8)) & 0xFFFF
            v ^= UInt32(b)
            v ^= (v & 0xFF) >> 4
            v ^= (v << 12) & 0xFFFF
            v ^= ((v & 0xFF) << 5) & 0xFFFF
            crc = v & 0xFFFF
        }
        // Kotlin 侧只在最后一字节后取低 16 位，这里一致
        return UInt16(crc & 0xFFFF)
    }

    static func single(_ body: Data, direction: UInt8, encrypt: UInt8, subpackage: UInt8, fsn: UInt8) -> Data {
        var head = Data()
        head.append(sof)
        head.append(intBytes(body.count + 2, 2))
        head.append(direction | encrypt | subpackage)
        head.append(fsn)
        var frame = head
        frame.append(body)
        let crc = crc16(frame)
        frame.append(UInt8(crc >> 8))
        frame.append(UInt8(crc & 0xFF))
        return frame
    }

    /// 超长按 mtu-7 切片，首片 subpackage=1、中间 2、末片 3，fsn 为片序号
    static func split(_ body: Data, direction: UInt8, encrypt: UInt8, mtu: Int) -> [Data] {
        if body.count + 7 <= mtu {
            return [single(body, direction: direction, encrypt: encrypt, subpackage: subAll, fsn: 0)]
        }
        let chunk = max(mtu - 7, 1)
        var out: [Data] = []
        var offset = 0
        var index = 0
        while offset < body.count {
            let end = min(offset + chunk, body.count)
            let piece = body.subdata(in: offset..<end)
            let sub: UInt8 = index == 0 ? subStart : (end == body.count ? subEnd : subCenter)
            out.append(single(piece, direction: direction, encrypt: encrypt,
                              subpackage: sub, fsn: UInt8(index & 0xFF)))
            offset = end
            index += 1
        }
        return out
    }

    static func parse(_ raw: Data) -> DkFrameHead? {
        let bytes = [UInt8](raw)
        guard bytes.count >= 9, bytes[0] == sof else { return nil }
        let len = Int(bytes[1]) << 8 | Int(bytes[2])
        let end = len + 3
        guard end <= bytes.count, end >= 5 else { return nil }
        let flags = bytes[3]
        return DkFrameHead(direction: flags & 0x10,
                           encrypt: flags & 0x08,
                           response: flags & 0x04,
                           subpackage: flags & 0x03,
                           fsn: bytes[4],
                           body: raw.subdata(in: 5..<end))
    }

    // MARK: - TLV

    static func tlv(_ typeHex: String, _ value: Data) -> Data {
        guard let type = DkHex.data(typeHex) else { return Data() }
        return tlv(type, value)
    }

    static func tlv(_ type: Data, _ value: Data) -> Data {
        var out = type
        let n = value.count
        if n < 127 {
            out.append(UInt8(n))
        } else if n <= 255 {
            out.append(0x81)
            out.append(UInt8(n))
        } else {
            // APK 的写法：0x80 + value + 0x0000（不定长）
            out.append(0x80)
            out.append(value)
            out.append(contentsOf: [0, 0])
            return out
        }
        out.append(value)
        return out
    }

    static func parseTlv(_ typeHex: String, _ data: Data) -> (Data, Data)? {
        guard let type = DkHex.data(typeHex), data.count > type.count else { return nil }
        let bytes = [UInt8](data)
        let tBytes = [UInt8](type)
        guard Array(bytes[0..<tBytes.count]) == tBytes else { return nil }
        var i = tBytes.count
        guard i < bytes.count else { return nil }
        var len = Int(bytes[i])
        i += 1
        if len == 0x81 {
            guard i < bytes.count else { return nil }
            len = Int(bytes[i]); i += 1
        } else if len == 0x80 {
            // 不定长：直到 0x00 0x00 结束
            var j = i
            while j + 1 < bytes.count {
                if bytes[j] == 0 && bytes[j + 1] == 0 { break }
                j += 1
            }
            let value = data.subdata(in: i..<j)
            var rest = Data()
            if j + 2 <= data.count { rest = data.subdata(in: (j + 2)..<data.count) }
            return (value, rest)
        }
        guard i + len <= bytes.count else { return nil }
        let value = data.subdata(in: i..<(i + len))
        var rest = Data()
        if i + len < data.count { rest = data.subdata(in: (i + len)..<data.count) }
        return (value, rest)
    }

    /// status = tlv("00", 1 字节码)
    static func status(_ code: Int) -> Data {
        tlv("00", intBytes(code, 1))
    }

    /// 判明文是否是「0x80 + 补零」的合法填充（用于认证前加密帧的试解校验）
    static func looksPadded(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        guard let idx = data.lastIndex(where: { $0 != 0 }) else { return false }
        return data[idx] == 0x80
    }

    /// padForAes：补 0x80，再补 0x00 到 16 的整数倍
    static func pad(_ data: Data) -> Data {
        var out = data
        out.append(0x80)
        let rem = out.count % 16
        if rem != 0 {
            out.append(contentsOf: [UInt8](repeating: 0, count: 16 - rem))
        }
        return out
    }
}
