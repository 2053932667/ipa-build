import Foundation

/// 本地会话。字段与 apicli.py 的 session.json 一一对应，方便两边对照排查。
struct Credentials: Codable {
    var phone: String = ""
    var communityToken: String = ""
    var carToken: String = ""
    var vin: String = ""
    var carId: String = ""
    var deviceId: String = ""
    var userId: String = ""
    /// 车厂域（iov）用户 id，来自车辆详情里的 `userId`；数字钥匙验签必须用这个，
    /// 社区账号的 `id` 是另一套（19 位数字），传错服务端直接判「签名不正确」
    var dkUserId: String? = nil
    var memberId: String = ""
    var nickname: String = ""
    var plate: String = ""
    var modelName: String = ""
    var paintId: String = "white"
    /// 车控 PIN（无钥匙驾驶才需要，留空表示未设置）
    var pin: String = ""

    var isLoggedIn: Bool { !communityToken.isEmpty }
    var hasCar: Bool { !carToken.isEmpty && !carId.isEmpty }

    /// 官方用 16 位 ANDROID_ID；这里生成 16 位 hex。
    /// 32 位会让加密明文超过 190 字节上限，实测直接 40008。
    static func makeDeviceId() -> String {
        (0..<16).map { _ in String(format: "%x", Int.random(in: 0...15)) }.joined()
    }
}

/// UserDefaults 持久化（等价 App 里的 SessionStore）
@MainActor
final class CredentialStore {
    static let shared = CredentialStore()
    private let key = "zoom.credentials.v1"
    private(set) var value: Credentials

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode(Credentials.self, from: data) {
            value = decoded
        } else {
            value = Credentials()
        }
        // deviceId 一律以 Keychain 为准：重装/换包后仍然是同一个设备，
        // 不会再触发 1005「非常用设备」要求重新登记。
        let device = DeviceIdentity.currentOrCreate()
        value.deviceId = device
        persist(value)
    }

    private func persist(_ v: Credentials) {
        if let data = try? JSONEncoder().encode(v) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func update(_ mutate: (inout Credentials) -> Void) {
        var copy = value
        mutate(&copy)
        if copy.deviceId.isEmpty {
            copy.deviceId = DeviceIdentity.currentOrCreate()
        }
        value = copy
        persist(copy)
    }

    func clear() {
        let deviceId = value.deviceId
        value = Credentials()
        value.deviceId = deviceId.isEmpty ? DeviceIdentity.currentOrCreate() : deviceId
        persist(value)
    }
}