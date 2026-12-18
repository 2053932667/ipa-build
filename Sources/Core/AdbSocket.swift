import Foundation

// MARK: - 传输层

/// 传输抽象：上层协议不关心是裸 TCP 还是别的通道
protocol AdbChannel: AnyObject {
    func read(max: Int) throws -> Data
    func write(_ data: Data) throws
    func close()
    /// 握手阶段临时设置读超时（0 = 无限等待）
    func setReadTimeout(_ seconds: TimeInterval)
}

extension AdbChannel {
    func setReadTimeout(_ seconds: TimeInterval) {}
}

/// BSD socket 通道。比 Network.framework 更省事：读写都是同步阻塞、可被 close() 打断
final class SocketChannel: AdbChannel {
    private var fd: Int32 = -1
    private let lock = NSLock()

    init(host: String, port: UInt16, timeout: TimeInterval = 8) throws {
        // 逐字段赋值：Linux 与 Darwin 的 addrinfo 字段顺序不同，避免位置参数踩坑
        var hints = addrinfo()
        hints.ai_flags = 0
        hints.ai_family = AF_UNSPEC
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_STREAM
        #else
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #endif
        hints.ai_protocol = 0
        hints.ai_addrlen = 0
        hints.ai_addr = nil
        hints.ai_canonname = nil
        hints.ai_next = nil
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let list = result else {
            throw AdbError.io("无法解析地址 \(host)")
        }
        defer { freeaddrinfo(result) }

        var lastError = "连接被拒绝"
        var cursor: UnsafeMutablePointer<addrinfo>? = list
        while let info = cursor {
            let sock = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if sock >= 0 {
                var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
                setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

                if connect(sock, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 {
                    var noSigPipe: Int32 = 1
                    setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe,
                               socklen_t(MemoryLayout<Int32>.size))
                    // 连接建立后清掉超时，交给上层用 close() 打断
                    var zero = timeval(tv_sec: 0, tv_usec: 0)
                    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &zero, socklen_t(MemoryLayout<timeval>.size))
                    setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &zero, socklen_t(MemoryLayout<timeval>.size))
                    lock.lock(); fd = sock; lock.unlock()
                    return
                }
                lastError = String(cString: strerror(errno))
                Darwin.close(sock)
            }
            cursor = info.pointee.ai_next
        }
        throw AdbError.io(lastError)
    }

    func read(max: Int) throws -> Data {
        guard max > 0 else { return Data() }
        var buffer = [UInt8](repeating: 0, count: max)
        let descriptor = fd
        guard descriptor >= 0 else { throw AdbError.connectionClosed }
        let count = recv(descriptor, &buffer, max, 0)
        if count == 0 { throw AdbError.connectionClosed }
        if count < 0 {
            if errno == EAGAIN || errno == EWOULDBLOCK { throw AdbError.timeout }
            throw AdbError.io(String(cString: strerror(errno)))
        }
        return Data(buffer[0..<count])
    }

    func write(_ data: Data) throws {
        guard !data.isEmpty else { return }
        let descriptor = fd
        guard descriptor >= 0 else { throw AdbError.connectionClosed }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let count = send(descriptor, base.advanced(by: sent), raw.count - sent, 0)
                if count <= 0 {
                    if errno == EINTR { continue }
                    throw AdbError.io(String(cString: strerror(errno)))
                }
                sent += count
            }
        }
    }

    func close() {
        lock.lock()
        let descriptor = fd
        fd = -1
        lock.unlock()
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

    /// 握手阶段给读操作设超时（0 表示无限等待），避免等用户点授权时永久卡住
    func setReadTimeout(_ seconds: TimeInterval) {
        let descriptor = fd
        guard descriptor >= 0 else { return }
        var tv = timeval(tv_sec: Int(seconds), tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit { close() }
}
