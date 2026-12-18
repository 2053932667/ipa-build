import Foundation
import SwiftUI
import UIKit

enum LinkState: Equatable {
    case idle
    case connecting
    case connected(String)
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var state: LinkState = .idle
    @Published private(set) var restriction: InstallRestriction = .unsupported
    @Published private(set) var installStep: InstallStep?
    @Published private(set) var installProgress: Double = 0
    @Published private(set) var isBusy = false
    @Published private(set) var banner: AdbConnection.Banner?

    @Published var settings: Settings = SettingsStore.load()
    @Published var shellPassword: String = Vault.loadString(Vault.shellPassword) ?? ""
    @Published var commandOutput: String = ""
    @Published var terminalText: String = ""
    @Published var lastReport: InstallReport?
    /// 配对码（6 位），只在内存里，不落盘
    @Published var pairCode: String = ""
    @Published private(set) var pairing: String = ""      // 配对状态文案

    let log = AppLog()
    let redaction = Redaction()

    private var connection: AdbConnection?
    private var client: AdbClient?
    private var shellSession: ShellSession?
    private var terminalSession: ShellSession?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var activePairing: AdbPairingClient?

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    var statusText: String {
        switch state {
        case .idle: return "未连接"
        case .connecting: return "连接中…"
        case .connected(let model): return model
        case .failed(let message): return message
        }
    }

    // MARK: 连接

    func connect() async {
        guard !isBusy else { return }
        let host = settings.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else {
            state = .failed("请填写设备 IP")
            return
        }
        guard let port = UInt16(settings.port) else {
            state = .failed("端口不合法")
            return
        }

        disconnect(silent: true)
        state = .connecting
        isBusy = true
        redaction.remember(shellPassword)
        log.append("连接 \(host):\(port) …")
        defer { isBusy = false }

        do {
            let key = try await Blocking.run { try AdbKeyStore.loadOrCreate() }

            // 无线调试端口必须走 TLS，老式 adb tcpip 5555 是明文：
            // 先按用户选择试，失败再自动换另一种（端口猜错时不用手动拨开关）
            let modes = settings.useTls ? [true, false] : [false, true]
            var opened: (connection: AdbConnection, banner: AdbConnection.Banner)?
            var lastError: Error?
            for (index, mode) in modes.enumerated() {
                let isLast = index == modes.count - 1
                do {
                    let result = try await openChannel(host: host, port: port, key: key,
                                                       useTls: mode,
                                                       probeSeconds: isLast ? 90 : 30)
                    opened = result
                    if settings.useTls != mode {
                        settings.useTls = mode
                        log.append("已切换为\(mode ? "TLS" : "明文")通道")
                    }
                    break
                } catch {
                    lastError = error
                    if !isLast {
                        let reason = redaction.clean(error.localizedDescription)
                        log.append("\(mode ? "TLS" : "明文")通道失败（\(reason)），改用另一种通道重试…", isError: true)
                    }
                }
            }
            guard let (connection, banner) = opened else {
                throw lastError ?? AdbError.timeout
            }

            let password = shellPassword.isEmpty ? nil : shellPassword
            let shell = RemoteShell(connection: connection, redaction: redaction)
            let session = try await shell.openSession(password: password)
            let runner = CommandRunner(session: session, redaction: redaction)
            await runner.prepare()

            let client = AdbClient(connection: connection, runner: runner, redaction: redaction)
            self.connection = connection
            self.shellSession = session
            self.client = client
            self.banner = banner

            state = .connected(banner.model)
            log.append("已连接：\(banner.model)")

            if settings.rememberPassword, let password {
                Vault.saveString(password, for: Vault.shellPassword)
            }
            if settings.ezMode {
                restriction = (try? await client.readRestriction()) ?? .error
                log.append("安装限制：\(restriction.title)")
            } else {
                restriction = .unsupported
            }
        } catch {
            disconnect(silent: true)
            let message = redaction.clean(error.localizedDescription)
            state = .failed(message)
            log.append(message, isError: true)
        }
    }

    /// 建立一条通道（可选 TLS）并完成 ADB 握手，供 TLS/明文两种模式复用
    private func openChannel(host: String, port: UInt16, key: AdbKey, useTls: Bool,
                             probeSeconds: TimeInterval) async throws
        -> (connection: AdbConnection, banner: AdbConnection.Banner) {
        let credentials = try await Blocking.run { try? AdbTlsCredentials.load(for: key) }
        let channel = try await Blocking.run { () -> AdbChannel in
            if useTls, let credentials {
                return try TlsChannel(host: host, port: port,
                                      certificate: credentials.certificate,
                                      signer: credentials.signer,
                                      timeout: min(probeSeconds, 12))
            }
            return try SocketChannel(host: host, port: port, timeout: min(probeSeconds, 12))
        }
        // 最后一种模式给足时间等用户在设备上点「允许」
        channel.setReadTimeout(probeSeconds)
        let connection = AdbConnection(channel: channel)
        do {
            let banner = try await Blocking.run {
                // 明文连接也可能被设备要求就地升级 TLS（无线调试的 STLS 流程）
                try connection.handshake(authenticator: RsaAuthenticator(key: key),
                                         certificate: credentials?.certificate,
                                         signer: credentials?.signer)
            }
            channel.setReadTimeout(0)
            if connection.didUpgradeTls {
                log.append("设备要求 TLS，已在同一连接上升级")
            }
            return (connection, banner)
        } catch {
            connection.shutdown()
            throw error
        }
    }

    // MARK: 配对码配对

    /// 用户中断配对：关 socket，阻塞的读会立刻抛错
    func cancelPair() {
        activePairing?.cancel()
        pairing = "已取消配对"
        log.append("已取消配对")
    }

    /// AOSP 配对流程：TLS 1.3 + SPAKE2，成功后设备会把本机公钥写进 adb_keys
    func pair() async {
        guard !isBusy else { return }
        let host = settings.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else {
            pairing = "请先填写设备 IP"
            return
        }
        guard let pairPort = UInt16(settings.pairPort.trimmingCharacters(in: .whitespaces)) else {
            pairing = "请填写配对端口（无线调试页面里的「配对端口」）"
            return
        }
        if let connectPort = UInt16(settings.port.trimmingCharacters(in: .whitespaces)),
           connectPort == pairPort {
            pairing = "配对端口和连接端口填成同一个了。配对端口在设备「使用配对码配对设备」弹窗里显示，和无线调试主页的「IP 地址和端口」不是同一个端口，请分别填写。"
            return
        }
        let code = pairCode.trimmingCharacters(in: .whitespaces)
        guard code.count == 6, code.allSatisfy({ $0.isNumber }) else {
            pairing = "配对码是设备上显示的 6 位数字"
            return
        }

        isBusy = true
        pairing = "正在配对…（设备上出现弹窗时点允许）"
        log.append("配对 \(host):\(pairPort) …")
        defer {
            isBusy = false
            activePairing = nil
        }

        do {
            let outcome = try await Blocking.run { () -> AdbPairingClient.Outcome in
                let key = try AdbKeyStore.loadOrCreate()
                let credentials = try AdbTlsCredentials.load(for: key)
                let client = AdbPairingClient(host: host, port: pairPort, code: code,
                                              publicKeyBlob: key.blob,
                                              certificate: credentials.certificate,
                                              signer: credentials.signer)
                Task { @MainActor in self.activePairing = client }
                client.onPhase = { phase in
                    Task { @MainActor in
                        self.pairing = phase
                        self.log.append("配对·\(phase)")
                    }
                }
                defer { client.close() }
                return try client.run()
            }
            // 无线调试的连接端口会在 CNXN 后要求就地升级 TLS（STLS），
            // 不需要用户手动拨开关，这里只给个提示
            pairing = "配对成功：设备已信任本机密钥"
            log.append("配对成功（对端类型 \(outcome.peerType)，公钥 \(outcome.publicKeySize) 字节）")
            if let name = outcome.peerName, !name.isEmpty {
                log.append("设备标识：\(name)")
            }
        } catch {
            let raw = redaction.clean(error.localizedDescription)
            let hint = PairingDiagnostics.describe(error)
            pairing = "配对失败：\(hint)"
            log.append("配对失败：\(raw)", isError: true)
        }
    }

    func disconnect(silent: Bool = false) {
        terminalSession?.close()
        terminalSession = nil
        shellSession?.close()
        shellSession = nil
        connection?.shutdown()
        connection = nil
        client = nil
        banner = nil
        restriction = .unsupported
        if !silent {
            state = .idle
            log.append("已断开连接")
        } else {
            state = .idle
        }
    }

    // MARK: 安装

    /// 把用户选的文件复制进沙盒（外置文件需要安全作用域）
    func stage(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: url, to: destination)
        return destination
    }

    func install(apk: URL, verifyOnly: Bool) async {
        guard let client, !isBusy else { return }
        isBusy = true
        installProgress = 0
        installStep = .preparing
        lastReport = nil
        defer { isBusy = false }

        do {
            let report = try await client.install(
                apk: apk,
                verifyOnly: verifyOnly,
                requireRestrictionCheck: settings.ezMode,
                keepTempFile: !settings.autoClean,
                onStep: { [weak self] step in
                    Task { @MainActor in self?.installStep = step }
                },
                onProgress: { [weak self] value in
                    Task { @MainActor in self?.installProgress = value }
                }
            )
            lastReport = report
            installStep = .done
            log.append(report.installed ? "安装成功：\(report.packageName ?? "-")" : "安装未完成")
            if !report.installed, !report.output.isEmpty {
                log.append(report.output, isError: true)
            }
        } catch {
            installStep = nil
            let message = redaction.clean(error.localizedDescription)
            log.append(message, isError: true)
            lastReport = InstallReport(packageName: nil,
                                       remotePath: AdbClient.tempApkPath,
                                       bytes: 0,
                                       installed: false,
                                       output: message)
        }
    }

    func toggleRestriction(open: Bool) async {
        guard let client else { return }
        do {
            let changed = try await client.setRestriction(open: open)
            restriction = (try? await client.readRestriction()) ?? .error
            log.append(changed ? "安装限制已切换为\(open ? "允许" : "受限")" : "切换未生效（设备可能只读）")
        } catch {
            log.append(redaction.clean(error.localizedDescription), isError: true)
        }
    }

    func refreshRestriction() async {
        guard let client else { return }
        restriction = (try? await client.readRestriction()) ?? .error
    }

    // MARK: 命令

    func runCommand(_ raw: String) async {
        guard let client else { return }
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        commandOutput += "\n$ \(line)\n"
        do {
            let reply = try await client.runCommand(line, timeout: 120)
            commandOutput += reply.output.isEmpty ? "（无输出）" : reply.output
            commandOutput += "\n[exit \(reply.exit)]\n"
        } catch {
            commandOutput += "\(redaction.clean(error.localizedDescription))\n"
        }
    }

    // MARK: 终端

    func openTerminal() async {
        guard let connection, client != nil else { return }
        terminalSession?.close()
        terminalText = ""
        do {
            let shell = RemoteShell(connection: connection, redaction: redaction)
            let password = shellPassword.isEmpty ? nil : shellPassword
            let session = try await shell.openSession(password: password)
            session.onOutput = { [weak self] text in
                Task { @MainActor in self?.terminalText += text }
            }
            terminalSession = session
            terminalText = session.allOutput
        } catch {
            terminalText = "[打开终端失败] \(redaction.clean(error.localizedDescription))\n"
        }
    }

    func sendTerminal(_ text: String) async {
        guard let terminalSession else { return }
        try? await terminalSession.write(text)
    }

    func closeTerminal() {
        terminalSession?.close()
        terminalSession = nil
    }

    // MARK: 密钥

    func resetKey() {
        AdbKeyStore.reset()
        log.append("已重置 ADB 密钥，下次连接需在设备上重新点「允许」")
    }

    // MARK: 前后台

    func enterBackground() {
        guard isConnected else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "wadb.session") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    func enterForeground() {
        endBackgroundTask()
        if case .failed = state, !settings.host.isEmpty {
            Task { await connect() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
