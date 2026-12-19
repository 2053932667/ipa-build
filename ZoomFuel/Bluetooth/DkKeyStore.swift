import Foundation
import Security

/// 本地数字钥匙材料。对应 APK 的 BleKeyStore（SharedPreferences）+ DkCrypto（AndroidKeyStore）。
/// iOS 侧：密文与 mac 存 Keychain；RSA-2048 私钥也放 Keychain（kSecAttrIsPermanent）。
final class DkKeyStore {
    static let shared = DkKeyStore()

    private let service = "com.zoomfuel.blekey"
    private let keyTag = "com.zoomfuel.blekey2048"
    private let offlineKey = "zoom.blekey.offline"

    /// 每车一份
    struct Stored: Codable {
        var carId: String
        var mac: String
        var keyId: String
        var cardInfoEnc: String
        var dkeyEnc: String
    }

    // MARK: - 密文存取

    func load(carId: String) -> Stored? {
        guard !carId.isEmpty, let data = keychainRead(account: "material"),
              let list = try? JSONDecoder().decode([Stored].self, from: data) else { return nil }
        return list.first { $0.carId == carId }
    }

    func save(_ s: Stored) {
        var list: [Stored] = []
        if let data = keychainRead(account: "material"),
           let old = try? JSONDecoder().decode([Stored].self, from: data) {
            list = old.filter { $0.carId != s.carId }
        }
        list.append(s)
        if let data = try? JSONEncoder().encode(list) {
            keychainWrite(account: "material", data: data)
        }
    }

    func clear(carId: String) {
        guard let data = keychainRead(account: "material"),
              let list = try? JSONDecoder().decode([Stored].self, from: data) else { return }
        let kept = list.filter { $0.carId != carId }
        if let d = try? JSONEncoder().encode(kept) { keychainWrite(account: "material", data: d) }
    }

    var carMac: String { load(carId: lastCarId)?.mac ?? "" }
    private var lastCarId: String { UserDefaults.standard.string(forKey: "zoom.blekey.lastcar") ?? "" }

    func remember(carId: String) {
        UserDefaults.standard.set(carId, forKey: "zoom.blekey.lastcar")
    }

    func hasMaterial(carId: String) -> Bool {
        guard let s = load(carId: carId), !s.cardInfoEnc.isEmpty, !s.dkeyEnc.isEmpty else { return false }
        return material(carId: carId) != nil
    }

    /// 解出可用的 DkKeyMaterial（失败返回 nil，调用方提示「钥匙未下载」）
    func material(carId: String) -> DkKeyMaterial? {
        guard let s = load(carId: carId), let priv = privateKey() else { return nil }
        guard let info = DkCrypto.decryptHex(s.cardInfoEnc, key: priv),
              let dkey = DkCrypto.decryptHex(s.dkeyEnc, key: priv),
              info.count >= 16, dkey.count == 16 else { return nil }
        return DkKeyMaterial(cardSeidHex: DkCrypto.cardSeid(deviceId: DeviceIdentity.currentOrCreate()),
                             cardId: Data(info.prefix(16)),
                             cardInfo: info,
                             dKey: dkey)
    }

    // MARK: - 离线次数（APK: offline_count 默认 50，每发一次 RKE 减一）

    var offlineLeft: Int {
        if let v = UserDefaults.standard.object(forKey: offlineKey) as? Int { return v }
        return 50
    }

    func resetOffline() { UserDefaults.standard.set(50, forKey: offlineKey) }
    func decrementOffline() { UserDefaults.standard.set(max(offlineLeft - 1, 0), forKey: offlineKey) }

    // MARK: - Keychain 基元

    private func keychainRead(account: String) -> Data? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private func keychainWrite(account: String, data: Data) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        _ = SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        _ = SecItemAdd(add as CFDictionary, nil)
    }

    // MARK: - RSA 密钥对

    func privateKey() -> SecKey? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: keyTag,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecReturnRef as String: true,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess {
            return (item as! SecKey)
        }
        // 首次：生成并落 Keychain
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: keyTag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            ],
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else { return nil }
        return key
    }

    func publicKey() -> SecKey? {
        guard let priv = privateKey() else { return nil }
        return SecKeyCopyPublicKey(priv)
    }

    /// X.509 SubjectPublicKeyInfo 原始字节（APK 的 publicKeyBytes 就是它）
    func publicKeySPKI() -> Data? {
        guard let pub = publicKey(),
              let raw = SecKeyCopyExternalRepresentation(pub, nil) else { return nil }
        return DkCrypto.spki(fromPKCS1: raw as Data)
    }

    /// SubjectPublicKeyInfo 的 base64（服务端 register 要的就是这个，带 PEM 头尾也能识别）
    func publicKeyBase64() -> String? {
        publicKeySPKI()?.base64EncodedString()
    }

    /// APK 的 publicKeyFingerprint：md5(SPKI)[8..24]
    func publicKeyFingerprint() -> String? {
        guard let spki = publicKeySPKI() else { return nil }
        return DkCrypto.publicKeyFingerprint(spki)
    }
}
