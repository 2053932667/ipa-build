import Foundation

/// 把阻塞式调用挪到普通线程，避免占满 Swift 并发的协作线程池
enum Blocking {
    static func run<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try body())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - 连接

/// 一条到 adbd 的连接，握手成功后可在同一连接上开多个服务流
final class AdbConnection {
    struct Banner {
        let raw: String
        let features: Set<String>
        let properties: [String: String]

        var model: String {
            properties["ro.product.model"]
                ?? properties["ro.product.device"]
                ?? properties["device"]
                ?? "Android 设备"
        }
    }

    private var channel: AdbChannel
    private let readQueue = DispatchQueue(label: "wadb.connection.read")
    private let stateLock = NSLock()
    private let writeLock = NSLock()

    private var nextLocalID: UInt32 = 1
    private var streams: [UInt32: StreamBox] = [:]
    private var opening: [UInt32: CheckedContinuation<UInt32, Error>] = [:]
    private var acks: [UInt32: CheckedContinuation<Void, Error>] = [:]
    private var closed = false

    private(set) var banner: Banner?
    /// 握手过程中是否发生过 STLS 升级（供界面提示）
    private(set) var didUpgradeTls = false
    private var upgradedToTls = false

    init(channel: AdbChannel) {
        self.channel = channel
    }

    var isClosed: Bool {
        stateLock.lock()
        let value = closed
        stateLock.unlock()
        return value
    }

    // MARK: 握手

    func handshake(authenticator: AdbAuthenticator?,
                   certificate: Data? = nil,
                   signer: RsaRawSigner? = nil) throws -> Banner {
        try send(AdbMessage(.cnxn, AdbProtocol.version, AdbProtocol.maxPayload,
                            payload: Data(AdbProtocol.hostBanner.utf8)))

        var rounds = 0
        while true {
            let (message, payload) = try readMessage()
            switch message.command {
            case .cnxn:
                let parsed = Self.parseBanner(String(decoding: payload, as: UTF8.self))
                banner = parsed
                startReadLoop()
                return parsed

            case .auth:
                rounds += 1
                guard rounds <= 6 else { throw AdbError.authRejected }
                guard let authenticator else { throw AdbError.authRejected }
                let reply = try authenticator.challenge(type: message.arg0, token: payload)
                try send(reply)

            case .stls:
                // Android 11+ 无线调试：明文 CNXN → 设备回 A_STLS → 在同一条连接上升级 TLS
                guard let certificate, let signer else {
                    throw AdbError.protocolViolation("设备要求 TLS 升级，但本机没有可用证书")
                }
                guard !upgradedToTls else {
                    throw AdbError.protocolViolation("设备重复要求 TLS 升级")
                }
                let tls = Tls13Client(channel: channel, certificate: certificate, signer: signer)
                try tls.handshake()
                channel = tls
                upgradedToTls = true
                didUpgradeTls = true
                // 升级后必须重新发一次 CNXN，设备才会回自己的 banner
                try send(AdbMessage(.cnxn, AdbProtocol.version, AdbProtocol.maxPayload,
                                    payload: Data(AdbProtocol.hostBanner.utf8)))

            default:
                throw AdbError.protocolViolation("握手阶段收到未知报文")
            }
        }
    }

    private static func parseBanner(_ text: String) -> Banner {
        var properties: [String: String] = [:]
        var features: Set<String> = []
        for field in text.split(separator: ";") {
            // 有些设备/中继在 banner 前面带 "device::" 前缀
            let field = field.hasPrefix("device::") ? field.dropFirst("device::".count) : field
            if field.hasPrefix("features=") {
                features = Set(field.dropFirst("features=".count).split(separator: ",").map(String.init))
            } else if let index = field.firstIndex(of: "=") {
                let key = String(field[field.startIndex..<index])
                let value = String(field[field.index(after: index)...])
                properties[key] = value
            }
        }
        return Banner(raw: text, features: features, properties: properties)
    }

    // MARK: 发送

    func send(_ message: AdbMessage) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        try channel.write(message.encoded())
    }

    // MARK: 开流

    func open(service: String) async throws -> AdbStream {
        let localID: UInt32 = stateLock.lockAndReturn {
            let id = nextLocalID
            nextLocalID += 2
            return id
        }

        let payload = Data((service + "\0").utf8)
        let remoteID: UInt32 = try await withCheckedThrowingContinuation { continuation in
            stateLock.lock()
            if closed {
                stateLock.unlock()
                continuation.resume(throwing: AdbError.connectionClosed)
                return
            }
            opening[localID] = continuation
            stateLock.unlock()

            do {
                try send(AdbMessage(.open, localID, 0, payload: payload))
            } catch {
                stateLock.lock()
                opening.removeValue(forKey: localID)
                stateLock.unlock()
                continuation.resume(throwing: error)
            }
        }

        return AdbStream(connection: self, localID: localID, remoteID: remoteID)
    }

    // MARK: 流数据写入（分块 + 逐块等 OKAY）

    func writeChunked(_ data: Data, localID: UInt32, remoteID: UInt32) async throws {
        var offset = 0
        while offset < data.count {
            let end = min(offset + Int(AdbProtocol.maxPayload), data.count)
            let chunk = data.subdata(in: offset..<end)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                stateLock.lock()
                if closed {
                    stateLock.unlock()
                    continuation.resume(throwing: AdbError.connectionClosed)
                    return
                }
                // 先登记再发：设备回 OKAY 可能比登记更快
                acks[localID] = continuation
                stateLock.unlock()

                do {
                    try send(AdbMessage(.wrte, localID, remoteID, payload: chunk))
                } catch {
                    stateLock.lock()
                    acks.removeValue(forKey: localID)
                    stateLock.unlock()
                    continuation.resume(throwing: error)
                }
            }
            offset = end
        }
    }

    // MARK: 读循环

    private func startReadLoop() {
        readQueue.async { [weak self] in
            guard let self else { return }
            while true {
                do {
                    let (message, payload) = try self.readMessage()
                    try self.dispatch(message, payload: payload)
                } catch {
                    self.failAll(error)
                    return
                }
            }
        }
    }

    private func readMessage() throws -> (AdbMessage, Data) {
        var header = Data(capacity: AdbMessage.headerSize)
        while header.count < AdbMessage.headerSize {
            let chunk = try channel.read(max: AdbMessage.headerSize - header.count)
            if chunk.isEmpty { throw AdbError.connectionClosed }
            header.append(chunk)
        }
        let (message, length) = try AdbMessage.decodeHeader(header)

        var payload = Data(capacity: length)
        while payload.count < length {
            let chunk = try channel.read(max: length - payload.count)
            if chunk.isEmpty { throw AdbError.connectionClosed }
            payload.append(chunk)
        }
        return (message, payload)
    }

    private func dispatch(_ message: AdbMessage, payload: Data) throws {
        switch message.command {
        case .okay:
            // 开流：arg0=对端 id、arg1=本端 id；数据确认同理
            let localID = message.arg1
            var openContinuation: CheckedContinuation<UInt32, Error>?
            var ackContinuation: CheckedContinuation<Void, Error>?
            stateLock.lock()
            if let pending = opening.removeValue(forKey: localID) {
                openContinuation = pending
            } else {
                ackContinuation = acks.removeValue(forKey: localID)
            }
            stateLock.unlock()
            openContinuation?.resume(returning: message.arg0)
            ackContinuation?.resume()

        case .wrte:
            let localID = message.arg1
            stateLock.lock()
            let box = streams[localID]
            stateLock.unlock()
            box?.deliver(payload)
            // 收到数据必须立刻回 OKAY，arg0 用对方 id
            try send(AdbMessage(.okay, message.arg0, localID))

        case .clse:
            let localID = message.arg1
            stateLock.lock()
            let box = streams.removeValue(forKey: localID)
            stateLock.unlock()
            box?.finish(nil)

        default:
            break
        }
    }

    private func failAll(_ error: Error) {
        stateLock.lock()
        if closed {
            stateLock.unlock()
            return
        }
        closed = true
        let allStreams = streams
        let allOpening = opening
        let allAcks = acks
        streams.removeAll()
        opening.removeAll()
        acks.removeAll()
        stateLock.unlock()

        for (_, box) in allStreams { box.finish(error) }
        for (_, continuation) in allOpening { continuation.resume(throwing: error) }
        for (_, continuation) in allAcks { continuation.resume(throwing: error) }
    }

    // MARK: 供 AdbStream 调用

    fileprivate func register(_ box: StreamBox, localID: UInt32) {
        stateLock.lock()
        streams[localID] = box
        stateLock.unlock()
    }

    fileprivate func closeStream(localID: UInt32, remoteID: UInt32) {
        try? send(AdbMessage(.clse, localID, remoteID))
        stateLock.lock()
        let box = streams.removeValue(forKey: localID)
        stateLock.unlock()
        box?.finish(nil)
    }

    func shutdown() {
        channel.close()
        failAll(AdbError.connectionClosed)
    }
}

// MARK: - 流

final class AdbStream {
    private let connection: AdbConnection
    let localID: UInt32
    let remoteID: UInt32
    private let box = StreamBox()

    init(connection: AdbConnection, localID: UInt32, remoteID: UInt32) {
        self.connection = connection
        self.localID = localID
        self.remoteID = remoteID
        connection.register(box, localID: localID)
    }

    /// 只允许一个消费者
    var chunks: AsyncThrowingStream<Data, Error> { box.stream }

    func write(_ data: Data) async throws {
        try await connection.writeChunked(data, localID: localID, remoteID: remoteID)
    }

    func close() {
        connection.closeStream(localID: localID, remoteID: remoteID)
    }
}

/// 承接读循环投递的数据
final class StreamBox {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    let stream: AsyncThrowingStream<Data, Error>

    init() {
        var captured: AsyncThrowingStream<Data, Error>.Continuation?
        stream = AsyncThrowingStream<Data, Error> { captured = $0 }
        continuation = captured
    }

    func deliver(_ data: Data) {
        lock.lock()
        let target = continuation
        lock.unlock()
        target?.yield(data)
    }

    func finish(_ error: Error?) {
        lock.lock()
        let target = continuation
        continuation = nil
        lock.unlock()
        target?.finish(throwing: error)
    }
}

// MARK: - 认证

/// legacy TCP 连接的身份校验策略（RSA 挑战应答）
protocol AdbAuthenticator {
    func challenge(type: UInt32, token: Data) throws -> AdbMessage
}

extension NSLock {
    func lockAndReturn<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
