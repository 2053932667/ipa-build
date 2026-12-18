import Foundation

// MARK: - shell v2 报文

/// shell v2 在流内部再套一层：id(1B) + length(4B LE) + payload
enum ShellPacketID: UInt8 {
    case stdin = 0
    case stdout = 1
    case stderr = 2
    case exit = 3
    case closeStdin = 4
    case windowSize = 5
}

struct ShellPacketDecoder {
    private var buffer: [UInt8] = []

    mutating func append(_ data: Data) -> [(ShellPacketID, Data)] {
        buffer.append(contentsOf: data)
        var packets: [(ShellPacketID, Data)] = []

        var cursor = 0
        while buffer.count - cursor >= 5 {
            let id = buffer[cursor]
            let length = Int(buffer[cursor + 1])
                | (Int(buffer[cursor + 2]) << 8)
                | (Int(buffer[cursor + 3]) << 16)
                | (Int(buffer[cursor + 4]) << 24)

            guard length >= 0, length <= Int(AdbProtocol.maxPayload) else {
                buffer.removeAll()
                return packets
            }
            guard buffer.count - cursor >= 5 + length else { break }

            let payload = Data(buffer[(cursor + 5)..<(cursor + 5 + length)])
            cursor += 5 + length
            if let packetID = ShellPacketID(rawValue: id) {
                packets.append((packetID, payload))
            }
        }
        if cursor > 0 { buffer.removeFirst(cursor) }
        return packets
    }
}

struct ShellReply {
    let output: String
    let exit: Int32

    var succeeded: Bool { exit == 0 }
}

// MARK: - 会话

/// 一条 shell 会话：交互终端与命令执行共用
final class ShellSession {
    private let stream: AdbStream
    private var decoder = ShellPacketDecoder()
    private let lock = NSLock()

    private var buffer: [UInt8] = []
    private var trimmed = 0
    private var exitCode: Int32?
    private var finished = false
    private let maxBuffer = 1 << 20

    /// 输出增量回调（终端渲染用）
    var onOutput: ((String) -> Void)?

    init(stream: AdbStream) {
        self.stream = stream
    }

    func start() {
        Task { [weak self] in
            guard let self else { return }
            do {
                for try await chunk in self.stream.chunks {
                    let packets = self.decoder.append(chunk)
                    for (id, payload) in packets {
                        switch id {
                        case .stdout, .stderr:
                            var text = ""
                            self.lock.lock()
                            self.appendLocked(payload)
                            text = String(decoding: payload, as: UTF8.self)
                            self.lock.unlock()
                            if let callback = self.onOutput { callback(text) }
                        case .exit:
                            self.lock.lock()
                            self.exitCode = payload.first.map { Int32($0) } ?? 0
                            self.lock.unlock()
                        default:
                            break
                        }
                    }
                }
            } catch {
                // 连接断开由上层状态机提示
            }
            self.lock.lock()
            self.finished = true
            self.lock.unlock()
        }
    }

    private func appendLocked(_ data: Data) {
        buffer.append(contentsOf: data)
        if buffer.count > maxBuffer {
            let drop = buffer.count - maxBuffer / 2
            buffer.removeFirst(drop)
            trimmed += drop
        }
    }

    /// 已输出的总字节数（绝对偏移）
    var totalBytes: Int {
        lock.lock()
        let value = trimmed + buffer.count
        lock.unlock()
        return value
    }

    func output(from absolute: Int) -> String {
        lock.lock()
        let start = max(0, absolute - trimmed)
        let bytes: [UInt8]
        if start < buffer.count {
            bytes = Array(buffer[start...])
        } else {
            bytes = []
        }
        lock.unlock()
        return String(decoding: bytes, as: UTF8.self)
    }

    var allOutput: String { output(from: 0) }

    var currentExitCode: Int32? {
        lock.lock()
        let value = exitCode
        lock.unlock()
        return value
    }

    var didFinish: Bool {
        lock.lock()
        let value = finished
        lock.unlock()
        return value
    }

    // MARK: 写

    func write(_ text: String) async throws {
        try await write(Data(text.utf8))
    }

    func write(_ data: Data) async throws {
        var packet = Data([ShellPacketID.stdin.rawValue])
        packet.appendLE(UInt32(data.count))
        packet.append(data)
        try await stream.write(packet)
    }

    /// 关闭 stdin，让 read/cat 类命令收到 EOF
    func closeStdin() async throws {
        var packet = Data([ShellPacketID.closeStdin.rawValue])
        packet.appendLE(0)
        try await stream.write(packet)
    }

    /// 通知远端 PTY 新窗口尺寸
    func resize(rows: UInt16, columns: UInt16) async throws {
        var payload = Data()
        var r = rows.littleEndian
        var c = columns.littleEndian
        withUnsafeBytes(of: &r) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &c) { payload.append(contentsOf: $0) }
        var packet = Data([ShellPacketID.windowSize.rawValue])
        packet.appendLE(UInt32(payload.count))
        packet.append(payload)
        try await stream.write(packet)
    }

    func waitExit(timeout: TimeInterval) async throws -> ShellReply {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let code = currentExitCode {
                return ShellReply(output: allOutput, exit: code)
            }
            if didFinish { break }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        throw AdbError.timeout
    }

    func close() { stream.close() }
}

// MARK: - 命令执行器

/// 在一条已登录的 PTY 会话里执行命令：用 echo 标记拿退出码，不依赖 shell v2 的 exit 包
///
/// 车机（如 EZ-60）的 shell 每个流都会重新要求密码，所以所有命令必须复用这条已认证会话。
final class CommandRunner {
    private let session: ShellSession
    private let redaction: Redaction

    init(session: ShellSession, redaction: Redaction) {
        self.session = session
        self.redaction = redaction
    }

    /// 关回显、清空提示符，让后续输出可直接解析
    func prepare() async {
        do {
            _ = try await run("stty -echo 2>/dev/null; PS1=; export PS1; true", timeout: 8)
        } catch {
            // 部分精简 shell 没有 stty，继续用兜底清洗
        }
    }

    func run(_ command: String, timeout: TimeInterval = 60) async throws -> ShellReply {
        let token = String(UUID().uuidString.prefix(8))
        let marker = "__WADB\(token)__"
        let start = session.totalBytes

        try await session.write(command + " 2>&1; echo " + marker + "$?\n")

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let text = session.output(from: start)
            if let parsed = Self.parse(text, marker: marker, command: command) {
                return parsed
            }
            if session.didFinish { break }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        throw AdbError.timeout
    }

    /// 在输出里找 marker+退出码，返回 marker 之前的输出
    private static func parse(_ text: String, marker: String, command: String) -> ShellReply? {
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: marker, range: searchStart..<text.endIndex) {
            var index = range.upperBound
            var digits = ""
            while index < text.endIndex, text[index].isNumber, digits.count < 4 {
                digits.append(text[index])
                index = text.index(after: index)
            }
            // 退出码后面必须是行尾；命令回显里的 "$?" 会自然不匹配
            // 注意 PTY 输出是 CRLF，Swift 里 "\r\n" 是单个 Character，必须用 isNewline 判断
            let atLineEnd = index == text.endIndex || text[index].isNewline
            if !digits.isEmpty, atLineEnd {
                let raw = String(text[..<range.lowerBound])
                return ShellReply(output: sanitize(raw, command: command),
                                  exit: Int32(digits) ?? 0)
            }
            searchStart = range.upperBound
        }
        return nil
    }

    /// 去掉回显行、提示符与多余空行
    private static func sanitize(_ text: String, command: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        let normalizedCommand = command.trimmingCharacters(in: .whitespaces)
        while let first = lines.first {
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || isPrompt(trimmed) || looksLikeEcho(trimmed, command: normalizedCommand) {
                lines.removeFirst()
                continue
            }
            break
        }
        while let last = lines.last {
            let trimmed = last.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || isPrompt(trimmed) {
                lines.removeLast()
                continue
            }
            break
        }
        return lines.joined(separator: "\n")
    }

    /// 判断某行是不是「提示符 + 命令」的回显（stty -echo 失效时的兜底）
    private static func looksLikeEcho(_ line: String, command: String) -> Bool {
        guard !line.isEmpty, !command.isEmpty else { return false }
        if line == command { return true }
        if line.hasPrefix(command) { return true }
        if line.hasSuffix(command), line.count <= command.count + 32 { return true }
        return false
    }

    private static func isPrompt(_ line: String) -> Bool {
        guard !line.isEmpty, line.count <= 64 else { return false }
        let allowed = Set("$#%>:/@._-abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return line.allSatisfy { allowed.contains($0) }
            && (line.hasSuffix("$") || line.hasSuffix("#") || line.hasSuffix(">") || line.hasSuffix("%"))
    }
}

// MARK: - 远端 shell

/// 打开 PTY、必要时自动应答车机验证密码
final class RemoteShell {
    private let connection: AdbConnection
    private let redaction: Redaction

    /// 与 Android 版一致的固定提示语
    static let passwordPrompt = "please input verify password:"
    static let passwordAccepted = "verify success!"

    init(connection: AdbConnection, redaction: Redaction) {
        self.connection = connection
        self.redaction = redaction
    }

    /// 打开一条交互 PTY 并完成认证
    func openSession(password: String?, timeout: TimeInterval = 12) async throws -> ShellSession {
        let stream = try await connection.open(service: "shell,v2,TERM=dumb,pty:")
        let session = ShellSession(stream: stream)
        session.start()
        try? await session.resize(rows: 40, columns: 120)

        if let password, !password.isEmpty {
            try await authenticate(session: session, password: password, timeout: timeout)
        } else {
            // 没有配置密码：等一会儿，若设备索要密码就明确报错，而不是让后续命令静默失败
            try await requireNoPassword(session: session, timeout: 3)
        }
        return session
    }

    private func authenticate(session: ShellSession, password: String, timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var seenPrompt = false
        var seenText = ""

        while Date() < deadline {
            seenText = session.allOutput
            if seenText.contains(Self.passwordPrompt) { seenPrompt = true; break }
            if looksReady(seenText) { return }  // 设备直接给了可用 shell
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        guard seenPrompt else {
            if looksReady(seenText) { return }
            throw AdbError.streamFailure("未出现 shell 验证提示，可能是密码错误或设备未开通 shell")
        }

        try validate(password)
        redaction.remember(password)
        let start = session.totalBytes
        try await session.write(password + "\n")

        while Date() < deadline {
            let text = session.output(from: start)
            if text.contains(Self.passwordAccepted) { return }
            if text.contains(Self.passwordPrompt) {
                throw AdbError.streamFailure("shell 验证密码错误，请检查后重试")
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        throw AdbError.streamFailure("shell 密码验证超时")
    }

    private func requireNoPassword(session: ShellSession, timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let text = session.allOutput
            if text.contains(Self.passwordPrompt) {
                throw AdbError.streamFailure("设备要求 shell 验证密码，请在连接页填写密码")
            }
            if looksReady(text) { return }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
    }

    /// 见到提示符或明显输出就认为 shell 可用
    private func looksReady(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if text.contains(Self.passwordAccepted) { return true }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.hasSuffix("$") || trimmed.hasSuffix("#") || trimmed.hasSuffix(">")
    }

    private func validate(_ password: String) throws {
        guard !password.isEmpty, password.count <= 256 else {
            throw AdbError.streamFailure("密码为空或过长")
        }
        guard password.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw AdbError.streamFailure("密码含控制字符，已拒绝发送")
        }
    }
}
