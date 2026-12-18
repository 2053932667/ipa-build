import Foundation
import UIKit
import Combine
import Security

// MARK: - 日志脱敏（对标 Android 版 Redaction）

/// 抹掉密码、IP、端口，避免日志泄露车机凭据
final class Redaction {
    private var secrets: [String] = []
    private let lock = NSLock()

    private static let endpointPattern = try! NSRegularExpression(
        pattern: #"(?i)\[[0-9a-f:.]+(?:%[\w.-]+)?\](?::\d{1,5})?|\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?"#
    )
    private static let portPattern = try! NSRegularExpression(
        pattern: #"(?i)(?:\bport\b|端口)\s*[:=]?\s*\d{1,5}\b"#
    )

    func remember(_ secret: String?) {
        guard let secret, !secret.isEmpty else { return }
        lock.lock()
        if secrets.count >= 32 { secrets.removeFirst() }
        if !secrets.contains(secret) { secrets.append(secret) }
        lock.unlock()
    }

    func clean(_ text: String) -> String {
        lock.lock()
        let snapshot = secrets
        lock.unlock()

        var result = text
        for secret in snapshot.sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: secret, with: "•••")
        }
        result = Self.replace(Self.endpointPattern, in: result, with: "[address]")
        result = Self.replace(Self.portPattern, in: result, with: "[port]")
        return result
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}

// MARK: - 运行日志

struct LogLine: Identifiable {
    let id = UUID()
    let date = Date()
    let text: String
    let isError: Bool
}

@MainActor
final class AppLog: ObservableObject {
    @Published private(set) var lines: [LogLine] = []
    private let limit = 800

    func append(_ text: String, isError: Bool = false) {
        lines.append(LogLine(text: text, isError: isError))
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
    }

    func clear() { lines.removeAll() }
}

// MARK: - 设置

struct Settings: Codable, Equatable {
    var host: String = ""
    var port: String = "5555"
    /// EZ-60 车机模式：读写 vecentek.model 安装限制，并在安装前强制检查
    var ezMode: Bool = false
    /// 安装成功后清理 /data/local/tmp 临时包
    var autoClean: Bool = true
    /// 记住 shell 验证密码（Keychain）
    var rememberPassword: Bool = true
    /// 走 TLS 通道：Android 11+「无线调试」必须开；老式 adb tcpip 5555 保持关闭（与 Android 版一致）
    var useTls: Bool = false
    /// 配对端口（无线调试 → 使用配对码配对设备）
    var pairPort: String = ""
}

// MARK: - Keychain

enum Vault {
    private static let service = "online.nohao.wirelessadb"

    static func save(_ data: Data, for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func load(_ account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func saveString(_ value: String, for account: String) {
        save(Data(value.utf8), for: account)
    }

    static func loadString(_ account: String) -> String? {
        load(account).map { String(decoding: $0, as: UTF8.self) }
    }

    static let shellPassword = "shell.password"
}

// MARK: - 持久化设置

enum SettingsStore {
    private static let key = "wirelessadb.settings.v1"

    static func load() -> Settings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(Settings.self, from: data) else {
            return Settings()
        }
        return decoded
    }

    static func save(_ settings: Settings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

// MARK: - 小工具

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

// MARK: - 键盘

enum Keyboard {
    /// 收起当前第一响应者（TextField/TextEditor）
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }
}
