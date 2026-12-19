import Foundation

enum ControlLevel: String {
    case tap, hold, pin

    var hint: String? {
        switch self {
        case .tap: return nil
        case .hold: return "长按"
        case .pin: return "长按 + PIN"
        }
    }
}

enum ControlGroup: String, CaseIterable, Identifiable {
    case door = "车门"
    case window = "车窗 · 遮阳帘"
    case trunk = "尾门"
    case find = "寻车"
    case climate = "空调"
    case seat = "座椅 · 方向盘"
    case charge = "充电"
    case security = "安防"
    case engine = "上下电"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .door: return "lock.shield"
        case .window: return "rectangle.split.3x1"
        case .trunk: return "car.rear"
        case .find: return "light.beacon.max"
        case .climate: return "wind"
        case .seat: return "car.seat.forward.and.heat.waves"
        case .charge: return "bolt.car"
        case .security: return "eye"
        case .engine: return "power"
        }
    }
}

/// 云端指令。cloud 名同时写进 cmd 和 type；BLE 名只能用于蓝牙通道。
struct ControlCommand: Identifiable, Hashable {
    let cloud: String
    let label: String
    let group: ControlGroup
    let level: ControlLevel
    let ble: String?

    var id: String { cloud }
}

extension ControlCommand {
    static func level(of cloud: String) -> ControlLevel {
        all.first { $0.cloud == cloud }?.level ?? .tap
    }

    static let all: [ControlCommand] = [
        .init(cloud: "LockDoor", label: "锁车", group: .door, level: .tap, ble: "lockCar"),
        .init(cloud: "UnLockDoor", label: "解锁", group: .door, level: .tap, ble: "unlockCar"),
        .init(cloud: "CloseWindow", label: "关车窗", group: .window, level: .tap, ble: "raiseWindow"),
        .init(cloud: "OpenWindow", label: "开车窗", group: .window, level: .hold, ble: "downWindow"),
        .init(cloud: "WindowSlit", label: "车窗留缝", group: .window, level: .hold, ble: nil),
        .init(cloud: "CloseDormer", label: "关遮阳帘", group: .window, level: .tap, ble: nil),
        .init(cloud: "SkyWindowLiftUp", label: "开遮阳帘", group: .window, level: .tap, ble: nil),
        .init(cloud: "CloseTrunk", label: "关尾门", group: .trunk, level: .tap, ble: "closeTrunk"),
        .init(cloud: "OpenTrunk", label: "开尾门", group: .trunk, level: .hold, ble: "openTrunk"),
        .init(cloud: "RemoteSearchCar", label: "寻车", group: .find, level: .tap, ble: "searchCar"),
        .init(cloud: "FlashLight", label: "闪灯", group: .find, level: .tap, ble: nil),
        .init(cloud: "Whistle", label: "鸣笛", group: .find, level: .tap, ble: nil),
        .init(cloud: "OpenAir", label: "开空调 / 调温", group: .climate, level: .tap, ble: nil),
        .init(cloud: "CloseAir", label: "关空调", group: .climate, level: .tap, ble: nil),
        .init(cloud: "RearDefrostCtl", label: "后除霜", group: .climate, level: .tap, ble: nil),
        .init(cloud: "OpenClosePurifier", label: "空气净化", group: .climate, level: .tap, ble: nil),
        .init(cloud: "SeatHeating", label: "座椅加热", group: .seat, level: .tap, ble: nil),
        .init(cloud: "SeatVentilation", label: "座椅通风", group: .seat, level: .tap, ble: nil),
        .init(cloud: "SteeringWheelHeating", label: "方向盘加热", group: .seat, level: .tap, ble: nil),
        .init(cloud: "ReserveCycleOpenAir", label: "预约空调", group: .climate, level: .tap, ble: nil),
        .init(cloud: "CancelReserveCycleOpenAir", label: "取消预约空调", group: .climate, level: .tap, ble: nil),
        .init(cloud: "ReserveCharge", label: "预约充电", group: .charge, level: .tap, ble: nil),
        .init(cloud: "CancelReserve", label: "取消预约充电", group: .charge, level: .tap, ble: nil),
        .init(cloud: "ReservationBatteryHeating", label: "电池预热", group: .charge, level: .tap, ble: nil),
        .init(cloud: "CancelReserveBatteryHeating", label: "取消电池预热", group: .charge, level: .tap, ble: nil),
        .init(cloud: "unlockChargingGun", label: "慢充枪解锁", group: .charge, level: .hold, ble: nil),
        .init(cloud: "setSentryMode", label: "哨兵模式", group: .security, level: .tap, ble: nil),
        .init(cloud: "unlockKeyDriving", label: "无钥匙驾驶", group: .security, level: .pin, ble: nil),
        .init(cloud: "startEngine", label: "远程启动", group: .engine, level: .hold, ble: "startEngine"),
        .init(cloud: "stopEngine", label: "远程熄火", group: .engine, level: .tap, ble: "stopEngine"),
        .init(cloud: "remotePreWakeCtl", label: "预唤醒", group: .engine, level: .tap, ble: nil),
        .init(cloud: "UpCarCondition", label: "刷新车况", group: .engine, level: .tap, ble: nil),
        .init(cloud: "SetChargeSoc", label: "充电上限", group: .charge, level: .tap, ble: nil),
    ]

    /// 实测本车型不支持的指令（车端不回执，2007）
    static let unsupported: Set<String> = ["SetChargeSoc"]

    /// 参数帮助：仅列真正需要传参的指令
    var paramHint: String? {
        switch cloud {
        case "OpenAir": return "temperature=26 / frontDefrostStatus=2(开) 1(关)"
        case "RearDefrostCtl": return "openOrClose=1(开) 0(关)"
        case "OpenClosePurifier": return "airPurifierStatus=0(开) 1(关)"
        case "SteeringWheelHeating": return "steeringWheelHeating=0(开) 1(关)"
        case "SeatHeating", "SeatVentilation": return "lfSeatStatus / rfSeatStatus = 0(关) 1~3(档)"
        case "setSentryMode": return "sendSentryModeSwitchSts=1/0"
        default: return nil
        }
    }
}