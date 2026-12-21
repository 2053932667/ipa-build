import Foundation

/// 车况快照。字段名全部来自实车返回，注释里标了口径与坑。
struct VehicleSnapshot: Codable {
    var syncedAt: Date = .init()

    // 电量与续航
    var soc: Int = 0                 // socDsp，百分比
    var evRange: Int = 0             // remainedPowerMile
    var remainPower: Double = 0      // remainPower，kWh 口径（实测 soc 53% → 53.0）
    var odometer: Double = 0         // totalOdometer

    // 油量：服务端只给升数（fuelLeftover），不返回百分比；进度条按 45L 油箱反推
    var fuelLiters: Double = -1      // fuelLeftover，-1 表示未上报
    var fuelRange: Int = 0           // remainedOilMile
    var fuelPercent: Int {           // 由升数估算，-1 表示没有油量数据
        guard fuelLiters > 0 else { return -1 }
        return Int((fuelLiters / 45.0 * 100).rounded())
    }
    var estimatedFuelLiters: Int? {
        fuelLiters > 0 ? Int(fuelLiters.rounded()) : nil
    }

    // 空调
    var fanLevel: Int = 0            // airConditioningHairRatings
    var climateOn: Bool = false
    var targetTemp: Double = 22      // airConditioningSetTemperature
    var cabinTemp: Double = 0        // vehicleTemperature
    var outsideTemp: Double = 0      // environmentalTemp
    var frontDefrostOn: Bool = false // frontDefrosterSwitch
    var rearDefrostOn: Bool = false  // rearDefrosterSwitch
    var purifierOn: Bool = false     // airPurifierStatus: 0=开
    var wheelHeatOn: Bool = false    // steeringWheelHeating: 0=开

    // 座椅：0 关，1~3 档；车端关的时候报 6（Seat.OFF_RAW）
    var driverSeatHeat: Int = 0
    var passengerSeatHeat: Int = 0
    var driverSeatAir: Int = 0
    var passengerSeatAir: Int = 0

    // 门窗
    /// 四个 *DoorLock：0=锁止 1=解锁。
    /// nil 表示这次返回里根本没有锁字段（不是“已锁”）——降级请求会漏字段，
    /// 以前默认 true 导致解锁后首页永远显示“已锁”。
    var doorsLocked: Bool? = nil
    /// 任一门开着（leftFrontDoor / rightFrontDoor / leftRearDoor / rightRearDoor / driverDoor），nil=没拿到
    var doorOpen: Bool? = nil
    var windowOpen: Bool = false
    var windowSlit: Bool = false
    var trunkOpen: Bool = false
    var sunshadeOpen: Bool = false

    // 充电（口径照 APK IovSignals.Charge）
    var charging: Bool = false
    var chargeGunConnected: Bool = false
    /// kW。acPowerExternalVal 有效时直接用，否则 chargeVoltageVal * chargeCurrentVal / 1000
    var chargePower: Double = 0
    /// 预计充满所需分钟（chargDeltMins）；0 = 车端没给
    var remainChargeMin: Int = 0
    /// batteryChargeStatus 原值：0未充电 1充电中 2完成 3结束 4已插枪 5预约等待 6电池加热 7异常 8放电枪 9放电中
    /// 用 Optional 是为了旧版本落盘的缓存还能解出来（新增非可选字段会让旧缓存 decode 失败）
    var chargeStatusRaw: Int? = nil

    // 胎压 kPa
    var tyrePressures: [Double] = []
    var tyreAlarm: Bool = false

    // 动力电池组明细（来自 car/data 的嵌套数组，解析时拍平）
    var packVoltage: Double = 0        // 总电压 V（chargeSystemVoltage）
    var packCurrent: Double = 0        // 总电流 A（chargeCurrentVal）
    var cellVoltages: [Double] = []    // 单体电压 V（batteryVoltage[]，最多 114 个）
    var probeTemps: [Double] = []      // 电芯温度 ℃（probeTemperatures[]）
    var insulation: Double = 0         // 绝缘电阻 kΩ（字段名待确认，见 fieldAudit）
    var lowVoltageBattery: Double = 0  // 12V 蓄电池 V（batteryVoltage，非数组时）
    var maxAlarmLevel: Int = 0         // 0 = 无告警

    // 哨兵
    var sentryOn: Bool = false
    var sentryLevel: Int = 1

    // 位置（来自 /car/location，单独填）
    var latitude: Double = 0
    var longitude: Double = 0
    var address: String = ""
}

extension VehicleSnapshot {
    /// 解析 car/data 的 data 段
    init(_ d: JSONObject) {
        func i(_ k: String, _ fallback: Int = 0) -> Int { d.int(k) ?? fallback }
        func b(_ k: String) -> Bool { i(k) == 1 }

        soc = i("socDsp")
        evRange = i("remainedPowerMile")
        remainPower = d.dbl("remainPower") ?? 0
        odometer = d.dbl("totalOdometer") ?? 0

        // 升数优先取 fuelLeftover；万一服务端改回给百分比，就按 45L 折算成升
        if let l = d.dbl("fuelLeftover"), l > 0 {
            fuelLiters = l
        } else if let pct = d.int("remainingFuel"), pct > 0 {
            fuelLiters = Double(pct) * 45.0 / 100.0
        } else {
            fuelLiters = -1
        }
        fuelRange = i("remainedOilMile")

        fanLevel = i("airConditioningHairRatings")
        climateOn = fanLevel > 0
        targetTemp = d.dbl("airConditioningSetTemperature") ?? d.dbl("floatTemperature") ?? 22
        cabinTemp = d.dbl("vehicleTemperature") ?? 0
        outsideTemp = d.dbl("environmentalTemp") ?? 0
        frontDefrostOn = b("frontDefrosterSwitch")
        rearDefrostOn = b("rearDefrosterSwitch")
        purifierOn = i("airPurifierStatus", 1) == 0
        wheelHeatOn = i("steeringWheelHeating", 1) == 0

        func seat(_ keys: [String]) -> Int {
            for k in keys {
                if let raw = d.int(k) { return (1...3).contains(raw) ? raw : 0 }
            }
            return 0
        }
        driverSeatHeat = seat(["driverSeatHeatStatus", "lfSeatStatus"])
        passengerSeatHeat = seat(["passengerSeatHeatStatus", "rfSeatStatus"])
        driverSeatAir = seat(["driverSeatAirStatus"])
        passengerSeatAir = seat(["passengerSeatAirStatus"])

        let locks = ["leftFrontDoorLock", "rightFrontDoorLock",
                     "leftRearDoorLock", "rightRearDoorLock"].compactMap { d.int($0) }
        doorsLocked = locks.isEmpty ? nil : locks.allSatisfy { $0 == 0 }

        let doorFields = ["leftFrontDoor", "leftFrontDoorStatus", "rightFrontDoor",
                          "rightFrontDoorStatus", "leftRearDoor", "rightRearDoor",
                          "driverDoor"].compactMap { d.int($0) }
        doorOpen = doorFields.isEmpty ? nil : doorFields.contains { $0 != 0 }

        // 车窗字段在服务端有个双 r 的拼写错误（leftFrontDoorrWindow），两个都试
        let windows = ["leftFrontDoorWindow", "leftFrontDoorrWindow",
                       "rightFrontDoorWindow", "leftRearDoorWindow", "rightRearDoorWindow"]
        windowOpen = windows.contains { (d.int($0) ?? 0) > 0 }
        windowSlit = windows.contains { (d.int($0) ?? 0) > 0 && (d.int($0) ?? 0) < 30 }
        // 尾门字段同名不同值：不同车型会回 1/2/3（开）或 0（关），这里非 0 一律算开
        let trunkFields = ["trunk", "trunkDoorStatus", "trunkStatus", "trunkDoor",
                           "backDoorStatus", "tailgateStatus", "electricTailgateStatus"]
        trunkOpen = trunkFields.contains { (d.int($0) ?? 0) != 0 }
        sunshadeOpen = ["sunShadeStatus", "sunshadeStatus", "sunroofStatus",
                        "sunroof", "skyWindowStatus", "skyWindowDegree"]
            .contains { (d.int($0) ?? 0) != 0 }

        // 充电：不要用 chargeStatus，官方用的是 batteryChargeStatus（APK VehicleSnapshot.getCharging）
        // 插枪 = acChargeGunConnectionState==1 || dcChargeGunConnectionState==1 || batteryChargeStatus==4
        let acGun = i("acChargeGunConnectionState")
        let dcGun = i("dcChargeGunConnectionState")
        let bcs = d.int("batteryChargeStatus") ?? -1
        chargeStatusRaw = max(0, bcs)
        chargeGunConnected = acGun == 1 || dcGun == 1 || bcs == 4
        // 降级请求里可能没有 batteryChargeStatus，退回旧的 chargeStatus+插枪判断
        charging = bcs >= 0 ? (bcs == 1) : (i("chargeStatus") == 1 && (acGun != 0 || dcGun != 0))

        // 功率：acPowerExternalVal 是交流外部功率（kW），3276.7 是无效哨兵；否则用 U*I
        let ext = d.dbl("acPowerExternalVal") ?? 0
        if ext > 0 && ext < 3276.7 {
            chargePower = ext
        } else {
            let volt = d.dbl("chargeVoltageVal") ?? 0
            let amp = d.dbl("chargeCurrentVal") ?? 0
            chargePower = (volt > 0 && amp > 0) ? volt * amp / 1000.0 : 0
        }
        // 预计充满：chargDeltMins，0 与 8191 都是无效值
        let mins = i("chargDeltMins")
        remainChargeMin = (mins > 0 && mins < 8191) ? mins : 0

        let p = ["lfTyrePressure", "rfTyrePressure", "lrTyrePressure", "rrTyrePressure"]
            .compactMap { d.dbl($0) }.filter { $0 > 0 }
        tyrePressures = p
        tyreAlarm = p.contains { $0 < 200 }

        // 动力电池组：服务端把明细放在两个 DTO 数组里，元素 0 才是本车电池包
        let voltDto = d.arr("nevChargeSystemVoltageDtoList")?.first
        let tempDto = d.arr("nevChargeSystemTemperatureDtoList")?.first
        packVoltage = voltDto?.dbl("chargeSystemVoltage")
            ?? d.dbl("chargeSystemVoltage") ?? 0
        cellVoltages = voltDto?.nums("batteryVoltage") ?? []
        probeTemps = tempDto?.nums("probeTemperatures") ?? []
        packCurrent = d.dbl("chargeCurrentVal") ?? 0
        // 12V 蓄电池：顶层 batteryVoltage 是数字；上面数组里同名字段是单体电压，别混
        lowVoltageBattery = d.dbl("batteryVoltage") ?? 0
        // 绝缘电阻字段名没有在抓包里确认过，几个常见写法都试
        insulation = d.dbl("insulationResistance")
            ?? d.dbl("insulationResistanceValue")
            ?? d.dbl("isoResistance")
            ?? d.dbl("insulationResistor") ?? 0
        maxAlarmLevel = i("maxAlarmLevel")

        sentryOn = b("sentryModeStatus") || b("sentryModeActive")
        sentryLevel = max(1, i("sentryLv", 1))
    }

    // MARK: - 电池组派生值

    /// 单体压差（mV），例如 3.327 - 3.325 = 2mV
    var cellDeltaMV: Int {
        guard let lo = cellVoltages.min(), let hi = cellVoltages.max() else { return 0 }
        return Int(((hi - lo) * 1000).rounded())
    }

    var cellVoltageText: String {
        guard let lo = cellVoltages.min(), let hi = cellVoltages.max() else { return "—" }
        return String(format: "%.3f ~ %.3f V", lo, hi)
    }

    var probeTempText: String {
        guard let lo = probeTemps.min(), let hi = probeTemps.max() else { return "—" }
        let delta = Int((hi - lo).rounded())
        return String(format: "%.0f ~ %.0f °C（差 %d°C）", lo, hi, delta)
    }

    // MARK: - 充电派生文案

    /// 充电状态中文（照 APK IovSignals.Charge.label）
    var chargeStateText: String {
        switch chargeStatusRaw ?? 0 {
        case 1: return "充电中"
        case 2: return "充电完成"
        case 3: return "充电结束"
        case 4: return "充电枪已连接"
        case 5: return "预约等待中"
        case 6: return "电池加热中"
        case 7: return "充电异常"
        case 8: return "放电枪已连接"
        case 9: return "放电中"
        default: break
        }
        if charging { return "充电中" }
        if chargeGunConnected { return "已插枪" }
        return "未充电"
    }

    /// 功率文案：APK powerLabel，一位小数且去掉 .0；0 返回空串
    var chargePowerText: String {
        guard chargePower > 0 else { return "" }
        var s = String(format: "%.1f", chargePower)
        if s.hasSuffix(".0") { s.removeLast(2) }
        return s + " kW"
    }

    /// 剩余时间文案：APK remainLabel（<60 分钟 →「N 分钟」，否则「H 小时 M 分」）
    var remainChargeText: String {
        let m = remainChargeMin
        guard m > 0, m < 8191 else { return "" }
        if m < 60 { return "\(m) 分钟" }
        return "\(m / 60) 小时 \(m % 60) 分"
    }

    /// 紧凑写法，给首页小卡用：约 1h20m / 约 45m
    var remainChargeShortText: String {
        let m = remainChargeMin
        guard m > 0, m < 8191 else { return "" }
        return m < 60 ? "约 \(m)m" : "约 \(m / 60)h\(String(format: "%02d", m % 60))m"
    }

    /// 没有任何告警：胎压正常 且 服务端 maxAlarmLevel = 0
    var healthy: Bool { !tyreAlarm && maxAlarmLevel == 0 }

    var fuelLabel: String {
        guard let l = estimatedFuelLiters else { return "—" }
        return "\(l)L"
    }

    /// 设置页「字段自检」用：这次到底有没有拿到锁字段和油量字段，方便判断是接口没给还是解析出错
    var fieldAudit: String {
        let lock = doorsLocked == nil ? "锁字段 0/4（未返回）" : "锁字段有（\(doorsLocked == true ? "已锁" : "未锁")）"
        let fuel = fuelLiters > 0 ? String(format: "油量 %.1fL", fuelLiters)
                  : (fuelRange > 0 ? "油量未上报（仅续航 \(fuelRange)km）" : "油量未上报")
        let door = doorOpen == nil ? "门状态未返回" : (doorOpen == true ? "有门开着" : "四门关闭")
        return "\(lock)｜\(fuel)｜\(door)｜soc \(soc)%"
    }

    var seatSummary: String {
        let parts = [driverSeatHeat > 0 ? "主驾加热\(driverSeatHeat)" : nil,
                     driverSeatAir > 0 ? "主驾通风\(driverSeatAir)" : nil,
                     passengerSeatHeat > 0 ? "副驾加热\(passengerSeatHeat)" : nil,
                     passengerSeatAir > 0 ? "副驾通风\(passengerSeatAir)" : nil]
            .compactMap { $0 }
        return parts.isEmpty ? "未开启" : parts.joined(separator: " · ")
    }
}