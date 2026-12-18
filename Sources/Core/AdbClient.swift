import Foundation
import CryptoKit

// MARK: - 目标与状态

struct Endpoint: Codable, Hashable, Identifiable {
    var id: String { "\(host):\(port)" }
    let host: String
    let port: UInt16
}

/// 车机安装限制（与 Android 版 Restriction 语义一致：1=可装，0=受限）
enum InstallRestriction: String {
    case open
    case locked
    case unsupported
    case error

    var title: String {
        switch self {
        case .open: return "允许安装"
        case .locked: return "已限制安装"
        case .unsupported: return "设备不支持"
        case .error: return "读取失败"
        }
    }
}

enum InstallStep: String {
    case preparing = "准备本地文件"
    case pushing = "推送到设备"
    case verifying = "校验大小与摘要"
    case checkingRestriction = "检查安装限制"
    case installing = "执行安装"
    case cleaning = "清理临时文件"
    case done = "完成"
}

struct InstallReport {
    let packageName: String?
    let remotePath: String
    let bytes: Int
    let installed: Bool
    let output: String
}

// MARK: - 客户端

final class AdbClient {
    static let tempDir = "/data/local/tmp"
    static let tempApkPath = "/data/local/tmp/install_tmp.apk"

    let connection: AdbConnection
    let runner: CommandRunner
    private let redaction: Redaction

    init(connection: AdbConnection, runner: CommandRunner, redaction: Redaction) {
        self.connection = connection
        self.runner = runner
        self.redaction = redaction
    }

    // MARK: 属性

    func getProperty(_ name: String) async throws -> String {
        let reply = try await runner.run("getprop \(name)")
        return reply.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 写入后回读校验：车机厂商策略可能静默拒绝
    func setProperty(_ name: String, value: String) async throws -> Bool {
        let reply = try await runner.run("setprop \(name) \(value)")
        guard reply.succeeded else { return false }
        return try await getProperty(name) == value
    }

    func readRestriction() async throws -> InstallRestriction {
        let reply = try await runner.run("getprop vecentek.model")
        guard reply.succeeded else { return .error }
        switch reply.output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1": return .open
        case "0": return .locked
        default: return .unsupported
        }
    }

    func setRestriction(open: Bool) async throws -> Bool {
        try await setProperty("vecentek.model", value: open ? "1" : "0")
    }

    // MARK: 安装

    func install(apk: URL,
                 verifyOnly: Bool = false,
                 requireRestrictionCheck: Bool = false,
                 keepTempFile: Bool = false,
                 onStep: @escaping (InstallStep) -> Void,
                 onProgress: @escaping (Double) -> Void) async throws -> InstallReport {

        onStep(.preparing)
        let localData = try Data(contentsOf: apk, options: .mappedIfSafe)
        guard !localData.isEmpty else {
            throw AdbError.streamFailure("文件为空，不是有效的 APK")
        }
        let localDigest = SHA256.hash(data: localData).map { String(format: "%02x", $0) }.joined()

        // 1. 推送
        onStep(.pushing)
        let sync = try await SyncClient.open(on: connection)
        let pushed: Int
        do {
            pushed = try await sync.push(fileURL: apk, to: Self.tempApkPath) { value in
                onProgress(value)
            }
        } catch {
            await sync.quit()
            throw error
        }
        await sync.quit()

        // 2. 校验大小 + SHA-256
        onStep(.verifying)
        try await verifyRemote(size: pushed)
        if let remoteDigest = try await sha256(remotePath: Self.tempApkPath), remoteDigest != localDigest {
            try? await removeTempFile()
            throw AdbError.streamFailure("远端摘要不一致，传输可能被截断")
        }

        if verifyOnly {
            onStep(.done)
            return InstallReport(packageName: nil, remotePath: Self.tempApkPath,
                                 bytes: pushed, installed: false, output: "已投送，未安装")
        }

        // 3. 安装限制检查（只读，不改）
        if requireRestrictionCheck {
            onStep(.checkingRestriction)
            switch try await readRestriction() {
            case .open: break
            case .locked: throw AdbError.streamFailure("安装限制仍处于启用状态，已停止安装（可先点「解除限制」）")
            case .unsupported: throw AdbError.streamFailure("该设备不支持读取安装限制")
            case .error: throw AdbError.streamFailure("读取安装限制失败")
            }
        }

        // 4. 安装：补 -r（覆盖安装）与 -t（testOnly 包），否则看似成功实际失败
        onStep(.installing)
        let reply = try await runner.run("pm install -r -t \(Self.tempApkPath)", timeout: 300)
        let output = redaction.clean(reply.output)
        let installed = reply.succeeded
            && output.contains("Success")
            && !output.contains("INSTALL_FAILED_")
            && !output.contains("Failure")

        // 5. 清理
        if installed && !keepTempFile {
            onStep(.cleaning)
            try? await removeTempFile()
        }
        onStep(.done)
        return InstallReport(packageName: installed ? Self.packageName(from: apk) : nil,
                             remotePath: Self.tempApkPath,
                             bytes: pushed,
                             installed: installed,
                             output: output)
    }

    private func verifyRemote(size: Int) async throws {
        let sync = try await SyncClient.open(on: connection)
        let stat = try await sync.stat(path: Self.tempApkPath)
        await sync.quit()
        guard let stat, stat.isRegularFile, stat.size == UInt64(size) else {
            try? await removeTempFile()
            throw AdbError.streamFailure("远端文件大小不一致（期望 \(size) 字节）")
        }
    }

    /// 删除临时包并回读确认
    func removeTempFile() async throws {
        _ = try await runner.run("rm -f \(Self.tempApkPath)")
        let sync = try await SyncClient.open(on: connection)
        let stat = try await sync.stat(path: Self.tempApkPath)
        await sync.quit()
        if stat != nil { throw AdbError.streamFailure("临时文件删除失败") }
    }

    func sha256(remotePath: String) async throws -> String? {
        let reply = try await runner.run("sha256sum \(remotePath) 2>/dev/null || true")
        guard reply.succeeded else { return nil }
        let parts = reply.output.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
        guard let first = parts.first else { return nil }
        let digest = String(first)
        guard digest.count == 64 else { return nil }
        return digest.lowercased()
    }

    func runCommand(_ command: String, timeout: TimeInterval = 60) async throws -> ShellReply {
        try await runner.run(command, timeout: timeout)
    }

    private static func packageName(from url: URL) -> String? {
        var name = url.lastPathComponent
        for suffix in [".apk", ".APK"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        return name.isEmpty ? nil : name
    }
}
