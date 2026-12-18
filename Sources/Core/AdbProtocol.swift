import Foundation

// MARK: - 协议常量

enum AdbCommand: UInt32 {
    case cnxn = 0x4e58_4e43   // CNXN
    case auth = 0x4854_5541   // AUTH
    case open = 0x4e45_504f   // OPEN
    case okay = 0x5941_4b4f   // OKAY
    case clse = 0x4553_4c43   // CLSE
    case wrte = 0x4554_5257   // WRTE
    case stls = 0x534c_5453   // STLS

    /// magic 固定为 command 按位取反
    var magic: UInt32 { rawValue ^ 0xffff_ffff }
}

enum AdbAuthType: UInt32 {
    case token = 1
    case signature = 2
    case rsaPublicKey = 3
}

enum AdbProtocol {
    static let version: UInt32 = 0x0100_0001
    static let maxPayload: UInt32 = 256 * 1024
    /// host banner：features 决定设备愿意提供哪些服务
    static let hostBanner = "host::features=shell_v2,cmd,stat_v2,sendrecv_v2,fixed_push_mkdir,apex,abb_exec\0"
    /// sync 协议单块上限
    static let syncDataMax = 64 * 1024
}

// MARK: - 报文

struct AdbMessage {
    static let headerSize = 24

    let command: AdbCommand
    let arg0: UInt32
    let arg1: UInt32
    let payload: Data

    init(_ command: AdbCommand, _ arg0: UInt32 = 0, _ arg1: UInt32 = 0, payload: Data = Data()) {
        self.command = command
        self.arg0 = arg0
        self.arg1 = arg1
        self.payload = payload
    }

    func encoded() -> Data {
        var data = Data(capacity: Self.headerSize + payload.count)
        data.appendLE(command.rawValue)
        data.appendLE(arg0)
        data.appendLE(arg1)
        data.appendLE(UInt32(payload.count))
        data.appendLE(AdbChecksum.of(payload))
        data.appendLE(command.magic)
        data.append(payload)
        return data
    }

    /// 只解析 24 字节头，负载由调用方按 length 继续读
    static func decodeHeader(_ header: Data) throws -> (message: AdbMessage, length: Int) {
        guard header.count >= headerSize else {
            throw AdbError.protocolViolation("报文头不足 24 字节")
        }
        let commandRaw = header.readLE(at: 0)
        let magic = header.readLE(at: 20)
        guard commandRaw ^ 0xffff_ffff == magic, let command = AdbCommand(rawValue: commandRaw) else {
            throw AdbError.protocolViolation("非法报文头（magic 不匹配）")
        }
        let arg0 = header.readLE(at: 4)
        let arg1 = header.readLE(at: 8)
        let length = Int(header.readLE(at: 12))
        guard length >= 0, length <= Int(AdbProtocol.maxPayload) else {
            throw AdbError.protocolViolation("负载长度越界：\(length)")
        }
        return (AdbMessage(command, arg0, arg1), length)
    }
}

/// ADB 校验和是逐字节求和，不是 CRC32
enum AdbChecksum {
    static func of(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        for byte in data { sum = sum &+ UInt32(byte) }
        return sum
    }
}

extension Data {
    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    func readLE(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        var value: UInt32 = 0
        withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let pointer = base.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
            value = UInt32(pointer[0])
                | (UInt32(pointer[1]) << 8)
                | (UInt32(pointer[2]) << 16)
                | (UInt32(pointer[3]) << 24)
        }
        return value
    }
}

// MARK: - 错误

enum AdbError: LocalizedError {
    case notConnected
    case connectionClosed
    case protocolViolation(String)
    case authRejected
    case authTimeout
    case streamFailure(String)
    case io(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .notConnected: return "尚未连接设备"
        case .connectionClosed: return "连接已断开"
        case .protocolViolation(let text): return "协议错误：\(text)"
        case .authRejected: return "设备拒绝了本机公钥，请在设备上点「允许」后重试"
        case .authTimeout: return "等待设备授权超时，请在车机屏幕点「允许 USB 调试」"
        case .streamFailure(let text): return "操作失败：\(text)"
        case .io(let text): return "网络错误：\(text)"
        case .timeout: return "操作超时"
        }
    }
}
