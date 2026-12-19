import Foundation
import Security

/// deviceId 存 Keychain：重装 App / 换构建不会变，
/// 否则每次装新包都会被服务端当成新设备，控车回 1005 又要重新登记。
enum DeviceIdentity {
    private static let service = "com.zoomfuel.device"
    private static let account = "deviceId"

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let s = String(data: data, encoding: .utf8),
              !s.isEmpty else { return nil }
        return s
    }

    @discardableResult
    static func save(_ value: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let data = Data(value.utf8)
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// Python 脚本（apicli.py）在这台 PC 上算出来的设备号：md5(MAC + "|net.neet.zoom")。
    /// 服务端已经把它登记成常用设备、实车控车跑通了，所以 iOS 直接沿用同一个号，
    /// 服务端眼里就是「同一台已信任设备」，不会再走新设备的验证/控车码分支。
    static let parityId = "e776f575011f01f02cb0a86798ec467a"

    /// 优先用 Keychain 里已有的；第一次启动时对齐到 Python 的设备号
    static func currentOrCreate() -> String {
        let flag = "zoom.deviceid.parity.v1"
        if !UserDefaults.standard.bool(forKey: flag) {
            save(parityId)
            UserDefaults.standard.set(true, forKey: flag)
            return parityId
        }
        if let existing = load() { return existing }
        save(parityId)
        return parityId
    }

    /// 手动对齐到 Python 设备号（设置页按钮）
    static func useParityId() {
        save(parityId)
        UserDefaults.standard.set(true, forKey: "zoom.deviceid.parity.v1")
    }
}