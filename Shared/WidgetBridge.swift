import Foundation

/// App ↔ 桌面小组件 的共享数据。
/// 两边是不同的进程，只能走 App Group 容器（需要付费开发者账号的 App Groups 能力）。
/// 没有 App Group 权限时这里自动退回本进程 UserDefaults：App 不受影响，小组件只是读不到数据。
enum WidgetBridge {
    static let groupID = "group.com.zoomfuel.app"
    static let widgetKind = "ZoomFuelQuick"
    private static let key = "zoom.widget.state.v1"

    static var store: UserDefaults {
        UserDefaults(suiteName: groupID) ?? .standard
    }

    /// App Group 到底通不通。
    /// 不能用 UserDefaults 写探针判断：没有 entitlement 时 UserDefaults(suiteName:)
    /// 照样返回一个对象，只是写进 App 自己的沙箱，探针永远「成功」= 假阳性（r37 就是被它骗了）。
    /// 只有签名真带了 application-groups，containerURL 才不为 nil，App 和扩展各自的判断都准。
    static var groupAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) != nil
    }

    struct Diagnosis {
        var groupAvailable = false
        var updatedAt = Date.distantPast
        var soc = 0
        var locked: Bool?
        var canControl = false
        var lastAction = ""
    }

    static func diagnose() -> Diagnosis {
        var d = Diagnosis()
        d.groupAvailable = groupAvailable
        let s = load()
        d.updatedAt = s.updatedAt
        d.soc = s.soc
        d.locked = s.locked
        d.canControl = s.canControl
        d.lastAction = s.lastAction
        return d
    }

    // MARK: - 读写

    static func load() -> WidgetCarState {
        WidgetCarState(dict: (store.dictionary(forKey: key) as? [String: Any]) ?? [:])
    }

    static func save(_ s: WidgetCarState) {
        store.set(s.dict, forKey: key)
    }

    static func clear() {
        store.removeObject(forKey: key)
    }

    /// 组件里点按键后立刻标记「执行中」，让下一次刷新能画出转圈
    static func markBusy(_ action: String) {
        var s = load()
        s.busyAction = action
        s.busyAt = action.isEmpty ? .distantPast : Date()
        save(s)
    }

    /// 正在执行的动作（超过 45 秒视为超时，避免一直转圈）
    static func busyAction() -> String {
        let s = load()
        guard !s.busyAction.isEmpty,
              Date().timeIntervalSince(s.busyAt) < 45 else { return "" }
        return s.busyAction
    }

    // MARK: - App 侧发布

    /// 每次拿到车况就写一份，顺带把控车凭据带上，小组件才能在后台直接发指令
    static func publish(soc: Int,
                        evRange: Int,
                        fuelLiters: Double,
                        fuelRange: Int,
                        locked: Bool?,
                        charging: Bool,
                        carToken: String,
                        communityToken: String,
                        carId: String,
                        vin: String,
                        phone: String,
                        deviceId: String,
                        plate: String,
                        targetTemp: Double = 24) {
        var s = load()
        s.soc = soc
        s.evRange = evRange
        s.fuelLiters = fuelLiters
        s.fuelRange = fuelRange
        s.locked = locked
        s.charging = charging
        s.targetTemp = targetTemp
        s.updatedAt = Date()
        if s.carToken != carToken {
            s.carToken = carToken
            s.carTokenAt = Date()
        }
        s.communityToken = communityToken
        s.carId = carId
        s.vin = vin
        s.phone = phone
        s.deviceId = deviceId
        s.plate = plate
        save(s)
    }

    /// 只同步凭据（还没拿到车况时）：小组件上的按钮至少能直接控车
    static func publishCredentials(carToken: String,
                                   communityToken: String,
                                   carId: String,
                                   vin: String,
                                   phone: String,
                                   deviceId: String,
                                   plate: String) {
        var s = load()
        if !carToken.isEmpty, s.carToken != carToken {
            s.carToken = carToken
            s.carTokenAt = Date()
        }
        s.communityToken = communityToken
        s.carId = carId
        s.vin = vin
        s.phone = phone
        s.deviceId = deviceId
        s.plate = plate
        save(s)
    }

    /// 小组件操作完之后回写一条结果，用来在卡片上给用户反馈
    static func markAction(_ text: String, ok: Bool) {
        var s = load()
        s.lastAction = text
        s.lastActionAt = Date()
        s.lastOK = ok
        save(s)
    }
}

/// 共享状态。故意用字典而不是 Codable：字段增删不会让老数据解码失败。
struct WidgetCarState {
    var soc: Int = 0
    var evRange: Int = 0
    var fuelLiters: Double = -1
    var fuelRange: Int = 0
    var locked: Bool?
    var charging: Bool = false
    var targetTemp: Double = 24
    var updatedAt: Date = .distantPast

    var carToken: String = ""
    var carTokenAt: Date = .distantPast
    var communityToken: String = ""
    var carId: String = ""
    var vin: String = ""
    var phone: String = ""
    var deviceId: String = ""
    var plate: String = ""

    var lastAction: String = ""
    var lastActionAt: Date = .distantPast
    var lastOK: Bool = false

    // 组件里点按钮后：先亮「转圈」，跑完再熄
    var busyAction: String = ""
    var busyAt: Date = .distantPast

    init() {}

    init(dict: [String: Any]) {
        soc = dict["soc"] as? Int ?? 0
        evRange = dict["evRange"] as? Int ?? 0
        fuelLiters = dict["fuelLiters"] as? Double ?? -1
        fuelRange = dict["fuelRange"] as? Int ?? 0
        if let v = dict["locked"] as? Bool { locked = v }
        charging = dict["charging"] as? Bool ?? false
        targetTemp = dict["targetTemp"] as? Double ?? 24
        updatedAt = Date(timeIntervalSince1970: dict["updatedAt"] as? Double ?? 0)

        carToken = dict["carToken"] as? String ?? ""
        carTokenAt = Date(timeIntervalSince1970: dict["carTokenAt"] as? Double ?? 0)
        communityToken = dict["communityToken"] as? String ?? ""
        carId = dict["carId"] as? String ?? ""
        vin = dict["vin"] as? String ?? ""
        phone = dict["phone"] as? String ?? ""
        deviceId = dict["deviceId"] as? String ?? ""
        plate = dict["plate"] as? String ?? ""

        lastAction = dict["lastAction"] as? String ?? ""
        lastActionAt = Date(timeIntervalSince1970: dict["lastActionAt"] as? Double ?? 0)
        lastOK = dict["lastOK"] as? Bool ?? false

        busyAction = dict["busyAction"] as? String ?? ""
        busyAt = Date(timeIntervalSince1970: dict["busyAt"] as? Double ?? 0)
    }

    var dict: [String: Any] {
        var d: [String: Any] = [
            "soc": soc,
            "evRange": evRange,
            "fuelLiters": fuelLiters,
            "fuelRange": fuelRange,
            "charging": charging,
            "targetTemp": targetTemp,
            "updatedAt": updatedAt.timeIntervalSince1970,
            "carToken": carToken,
            "carTokenAt": carTokenAt.timeIntervalSince1970,
            "communityToken": communityToken,
            "carId": carId,
            "vin": vin,
            "phone": phone,
            "deviceId": deviceId,
            "plate": plate,
            "lastAction": lastAction,
            "lastActionAt": lastActionAt.timeIntervalSince1970,
            "lastOK": lastOK,
            "busyAction": busyAction,
            "busyAt": busyAt.timeIntervalSince1970,
        ]
        if let v = locked { d["locked"] = v }
        return d
    }

    var fuelPercent: Int {
        guard fuelLiters > 0 else { return -1 }
        return Int((fuelLiters / 45.0 * 100).rounded())
    }

    /// 凭据够不够直接发一条云控指令
    var canControl: Bool {
        !carId.isEmpty && !communityToken.isEmpty && !vin.isEmpty
    }
}