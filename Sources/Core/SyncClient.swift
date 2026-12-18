import Foundation

/// 把异步流包装成"按字节精确读"的读取器（sync 子协议需要）
final class StreamReader {
    private var buffer = Data()
    private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator

    init(_ stream: AsyncThrowingStream<Data, Error>) {
        iterator = stream.makeAsyncIterator()
    }

    func readExact(_ count: Int) async throws -> Data {
        while buffer.count < count {
            guard let next = try await iterator.next() else { throw AdbError.connectionClosed }
            buffer.append(next)
        }
        let result = buffer.prefix(count)
        buffer.removeFirst(count)
        return Data(result)
    }

    func readUInt32() async throws -> UInt32 {
        try await readExact(4).readLE(at: 0)
    }
}

struct RemoteStat {
    let mode: UInt32
    let size: UInt64
    let mtime: UInt32

    var isRegularFile: Bool { (mode & 0o170000) == 0o100000 }
    var isDirectory: Bool { (mode & 0o170000) == 0o040000 }
}

/// sync 子协议：SEND / STAT / QUIT
final class SyncClient {
    private let stream: AdbStream
    private let reader: StreamReader

    // 注意：sync 的四个字节是 ASCII 原文（"SEND"），不是主机字节序的整数
    private static let idSend = Data("SEND".utf8)
    private static let idData = Data("DATA".utf8)
    private static let idDone = Data("DONE".utf8)
    private static let idOkay = Data("OKAY".utf8)
    private static let idFail = Data("FAIL".utf8)
    private static let idStat = Data("STAT".utf8)
    private static let idQuit = Data("QUIT".utf8)

    init(stream: AdbStream) {
        self.stream = stream
        self.reader = StreamReader(stream.chunks)
    }

    static func open(on connection: AdbConnection) async throws -> SyncClient {
        SyncClient(stream: try await connection.open(service: "sync:"))
    }

    /// 远端 stat；文件不存在返回 nil
    func stat(path: String) async throws -> RemoteStat? {
        var request = Data()
        request.append(Self.idStat)
        request.appendLE(UInt32(path.utf8.count))
        request.append(Data(path.utf8))
        try await stream.write(request)

        let id = try await readID()
        if id == Self.idFail {
            _ = try await readFailureMessage()
            return nil
        }
        guard id == Self.idStat else { throw AdbError.protocolViolation("STAT 应答异常") }

        let mode = try await reader.readUInt32()
        let size = try await reader.readUInt32()
        let mtime = try await reader.readUInt32()
        return RemoteStat(mode: mode, size: UInt64(size), mtime: mtime)
    }

    /// 推送本地文件到远端路径，返回实际写入字节数
    func push(fileURL: URL,
              to remotePath: String,
              progress: ((Double) -> Void)? = nil) async throws -> Int {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var request = Data()
        request.append(Self.idSend)
        request.appendLE(UInt32(remotePath.utf8.count))
        request.append(Data(remotePath.utf8))
        try await stream.write(request)

        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let total = max(1, (attributes?[.size] as? NSNumber)?.intValue ?? 0)
        var sent = 0

        while true {
            let chunk = try handle.read(upToCount: AdbProtocol.syncDataMax) ?? Data()
            if chunk.isEmpty { break }

            var packet = Data()
            packet.append(Self.idData)
            packet.appendLE(UInt32(chunk.count))
            packet.append(chunk)
            try await stream.write(packet)

            sent += chunk.count
            progress?(Double(sent) / Double(total))
        }

        var done = Data()
        done.append(Self.idDone)
        done.appendLE(UInt32(Date().timeIntervalSince1970))
        try await stream.write(done)

        let id = try await readID()
        if id == Self.idFail {
            let message = try await readFailureMessage()
            throw AdbError.streamFailure("推送失败：\(message)")
        }
        guard id == Self.idOkay else { throw AdbError.protocolViolation("SEND 应答异常") }
        return sent
    }

    func quit() async {
        var request = Data()
        request.append(Self.idQuit)
        try? await stream.write(request)
        stream.close()
    }

    private func readID() async throws -> Data {
        try await reader.readExact(4)
    }

    private func readFailureMessage() async throws -> String {
        let length = try await reader.readUInt32()
        guard length > 0, length < 8192 else { return "" }
        let data = try await reader.readExact(Int(length))
        return String(decoding: data, as: UTF8.self)
    }
}
