import Foundation
import SwiftUI
import Combine
import WidgetKit

/// 跨 actor 传 token 的小容器（ApiClient 在 actor 里，不能碰 @MainActor 的 State）
final class TokenBag: @unchecked Sendable {
    private let lock = NSLock()
    private var community = ""
    private var car = ""

    func set(community: String? = nil, car: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let community { self.community = community }
        if let car { self.car = car }
    }

    func token(for host: ApiClient.Host) -> String? {
        lock.lock(); defer { lock.unlock() }
        let v = host == .iov ? car : community
        return v.isEmpty ? nil : v
    }
}

/// 全局状态：会话、车况、场景运行、提示
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var creds: Credentials = CredentialStore.shared.value
    @Published var vehicle: VehicleSnapshot?
    @Published var lastSync: Date?
    @Published var lastSyncFailedAt: Date?
    /// 上次同步是因为没网失败：界面切成「离线 · 显示缓存车况」
    @Published var offline = false
    /// 锁止状态不可信（离线太久 / 蓝牙刚连上还没同步过）：界面不猜「已锁」，动作默认给解锁
    @Published var lockUncertain = false
    /// 最近一次车况同步的原始错误（domain + code + 走到的路径），设置页可查
    @Published var lastSyncDebug = ""
    @Published var syncing = false
    @Published var toast: (text: String, ok: Bool)?
    @Published var sceneRun: [String: SceneRunState] = [:]
    @Published var customScenes: [ZoomScene] = []
    @Published var signedToday = false
    @Published var points: Int?
    @Published var loginBusy = false
    @Published var ota: VehicleService.OtaInfo?
    /// 设备未登记时弹出绑定面板；type 用服务端要求的值
    @Published var bindPrompt: BindPrompt?
    @Published var bindSending = false
    /// 服务端要求控车密码时弹出数字键盘；输入后带 pin 重发同一条指令
    @Published var pinPrompt: PinPrompt?
    /// 最近一次车控的原始返回，设置页可查，方便和 Python 脚本对照
    @Published var lastControlDebug = ""
    /// 最近一次 /car/data 的原始 data 段（pretty JSON），设置页可查可复制
    @Published var lastRawStatus = ""
    /// 这次到底请求了哪些 keys、服务端回了多少个字段
    @Published var lastRawMeta = ""
    /// 本地累积的行程（APK 同样本地存）
    @Published var trips: [Trip] = []

    /// 中转服务器（小组件的数据源）最近一次推送结果
    @Published var relayLast: Date?
    @Published var relayLog = ""

    let bag = TokenBag()
    /// 近场蓝牙（数字钥匙）。页面通过它读连接/认证状态
    let ble = BleControl.shared
    /// 云端指令优先走路边蓝牙（连接并认证成功后才有意义）
    @Published var blePreferred = false
    let community = CommunityService()
    private let auth = AuthService()
    private let vehicleSvc = VehicleService()
    private let control = ControlService()
    private var bleCancellable: AnyCancellable?
    private var bleWasReady = false

    var scenes: [ZoomScene] { ZoomScene.presets + customScenes }
    /// 没登录也能看首页（车况靠已有 token 缓存）
    var tokenless: Bool { !creds.isLoggedIn }

    private init() {
        creds = CredentialStore.shared.value
        bag.set(community: creds.communityToken, car: creds.carToken)
        loadScenes()
        loadTrips()
        restoreSnapshot()
        // 蓝牙连上/断开都会改变「车是不是已经自动落锁」的判断
        bleCancellable = ble.$ready
            .receive(on: RunLoop.main)
            .sink { [weak self] ready in
                guard let self else { return }
                if ready { self.onBleReady() } else { self.onBleLost() }
            }
        Task { await wire() }
    }

    private func wire() async {
        await ApiClient.shared.configure(
            tokenProvider: { [bag] host in bag.token(for: host) },
            refresh: { [weak self] host in
                guard let self else { return false }
                return await self.refreshToken(for: host)
            }
        )
    }

    // MARK: - 账号

    func sendSms(_ phone: String) async {
        loginBusy = true; defer { loginBusy = false }
        // 第一次请求有可能正好撞上系统「是否允许使用网络」的弹窗，
        // 用户点允许之前请求是被直接失败掉的，所以失败后等一下自动重发一次
        for attempt in 0..<2 {
            do {
                try await auth.sendSms(phone: phone)
                show("验证码已发送", ok: true)
                CredentialStore.shared.update { $0.phone = phone }
                creds.phone = phone
                return
            } catch {
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                show("发送失败：\(error.localizedDescription)。若刚才弹了「允许使用网络/无线数据」，点允许后再发一次即可", ok: false)
            }
        }
    }

    func login(phone: String, code: String) async {
        loginBusy = true; defer { loginBusy = false }
        do {
            let token = try await auth.login(phone: phone, code: code)
            CredentialStore.shared.update {
                $0.phone = phone
                $0.communityToken = token
            }
            creds = CredentialStore.shared.value
            bag.set(community: token)
            await loadProfile()
            show("登录成功", ok: true)
        } catch {
            show("登录失败：\(error.localizedDescription)", ok: false)
        }
    }

    /// 拉资料 + 换车控 token + 取 carId
    func loadProfile() async {
        do {
            let user = try await auth.currentUser()
            var vin = user.str("vin") ?? ""
            if vin.isEmpty,
               let rel = (user["vehicleUserRelations"] as? [JSONObject])?.first,
               let v = rel.str("vin") {
                vin = v
            }
            let memberId = user.str("memberId") ?? ""
            let userId = user.str("id") ?? ""
            let nickname = user.str("nickname") ?? user.str("wxNickname") ?? ""
            var plate = ""
            if let rel = (user["vehicleUserRelations"] as? [JSONObject])?.first {
                plate = rel.str("licensePlateNumber") ?? ""
            }
            let modelName = (user["vehicleUserRelations"] as? [JSONObject])?.first?.str("modelName") ?? ""

            CredentialStore.shared.update {
                $0.vin = vin
                $0.memberId = memberId
                $0.userId = userId
                $0.nickname = nickname
                $0.plate = plate
                $0.modelName = modelName
            }
            creds = CredentialStore.shared.value

            guard !vin.isEmpty else { return }
            let carToken = try await auth.carToken(vin: vin)
            bag.set(car: carToken)
            CredentialStore.shared.update { $0.carToken = carToken }
            creds = CredentialStore.shared.value

            let detail = try await vehicleSvc.detail(token: carToken, vin: vin)
            if let cid = detail.str("carId") ?? detail.str("carID") {
                CredentialStore.shared.update { $0.carId = cid }
            }
            // iov 域的 userId（32 位 hex）与社区 id 不是一回事，数字钥匙签名用它
            if let du = detail.str("userId") ?? detail.str("id"), !du.isEmpty {
                CredentialStore.shared.update { $0.dkUserId = du }
            }
            creds = CredentialStore.shared.value
            await refreshVehicle()
            await refreshSignin()
            await refreshPoints()
            await autoSignIfNeeded()
            await loadOta()
        } catch {
            show("同步资料失败：\(error.localizedDescription)", ok: false)
        }
    }

    /// token 过期自动续：车控 token 只有 2 小时
    func refreshToken(for host: ApiClient.Host) async -> Bool {
        if host == .iov, !creds.vin.isEmpty {
            if let t = try? await auth.carToken(vin: creds.vin) {
                bag.set(car: t)
                CredentialStore.shared.update { $0.carToken = t }
                creds = CredentialStore.shared.value
                return true
            }
        }
        return false
    }

    func logout() {
        CredentialStore.shared.clear()
        creds = CredentialStore.shared.value
        bag.set(community: "", car: "")
        vehicle = nil
        // 登出后小组件不能再拿着旧 token 控车
        WidgetBridge.clear()
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.widgetKind)
    }

    // MARK: - 车况

    /// 正在进行的车况同步（不受下拉手势取消影响，避免 -999）
    private var inflightRefresh: Task<Void, Never>?

    /// - Parameter silent: 定时/后台同步传 true，没网时不弹 toast（否则每 12s 弹一次）
    func refreshVehicle(silent: Bool = false) async {
        // 关键：把真正的请求放进一个「不受调用方取消影响」的任务里。
        // 下拉刷新手势、切 Tab、App 进后台都会 cancel 调用方的 Task，
        // URLSession 随之抛 -999，界面就一直看到 "NSURLErrorDomain -999 cancelled"。
        if let running = inflightRefresh {
            await running.value
            return
        }
        let job = Task { await self.performRefresh(silent: silent) }
        inflightRefresh = job
        await job.value
        inflightRefresh = nil
    }

    private func performRefresh(silent: Bool = false) async {
        guard !creds.carId.isEmpty, !creds.carToken.isEmpty else { return }
        // 已经在同步：再来一次没意义，而且下拉手势会把上一个请求 cancel 掉（-999）
        guard !syncing else { return }
        syncing = true; defer { syncing = false }
        do {
            var data: JSONObject
            var usedKeys = "*"
            do {
                data = try await vehicleSvc.status(token: creds.carToken, carId: creds.carId, keys: "*")
            } catch {
                // 被系统取消（-999 / CancellationError）说明这次同步已经作废，
                // 别再发降级请求，否则又是一条 -999 糊在诊断卡上
                if Self.isCancellation(error) { throw error }
                // 全量 242 字段偶发拉不下来（服务端等车端唤醒 / 网关限流），退一步只要基础字段
                usedKeys = "fallback"
                data = try await vehicleSvc.status(token: creds.carToken, carId: creds.carId,
                                                   keys: "socDsp,remainPower,remainedPowerMile,totalOdometer,fuelLeftover,remainingFuel,remainedOilMile,airConditioningHairRatings,leftFrontDoorLock,rightFrontDoorLock,leftRearDoorLock,rightRearDoorLock,leftFrontDoor,rightFrontDoor,leftRearDoor,rightRearDoor,leftFrontDoorWindow,rightFrontDoorWindow,leftRearDoorWindow,rightRearDoorWindow,trunkDoorStatus,chargeStatus,acChargeGunConnectionState")
            }
            // 原始返回留一份，设置页可以看、可以复制（只留 data 段，不含 token）
            captureRawStatus(data, keys: usedKeys)
            var snap = VehicleSnapshot(data)
            // 服务端这次没带锁字段（降级请求/车端没上报）时沿用上一次已知值，
            // 别把「解锁成功」的界面又打回「未上报」
            if snap.doorsLocked == nil { snap.doorsLocked = vehicle?.doorsLocked }
            if snap.doorOpen == nil { snap.doorOpen = vehicle?.doorOpen }
            if let loc = try? await vehicleSvc.location(token: creds.carToken, carId: creds.carId) {
                snap.latitude = loc.lat
                snap.longitude = loc.lon
                snap.address = loc.address
            }
            vehicle = snap
            lastSync = Date()
            lastSyncFailedAt = nil
            offline = false
            lockUncertain = false
            // 成功一次就把上次的报错清掉，诊断卡不会一直挂着旧错误
            lastSyncDebug = ""
            recordTrip(with: snap)
            persistSnapshot(snap)
            pushWidget(snap)
        } catch {
            // 下拉刷新被系统取消（-999）：静默，不当失败，也不写诊断
            if Self.isCancellation(error) { return }
            let ns = error as NSError
            lastSyncDebug = "\(ns.domain) \(ns.code)｜\(error.localizedDescription)"
            // 同步失败时保留上一份车况，不要把首页清空
            lastSyncFailedAt = Date()
            // 没网/断网：切到「离线 + 缓存车况」，静默同步不再弹提示
            if Self.isOfflineError(error) {
                offline = true
                if !silent { show("没网了，显示 \(syncClock) 的车况，蓝牙仍可控车", ok: false) }
            } else if !silent {
                show("车况同步失败：\(friendly(error))", ok: false)
            }
        }
    }

    // MARK: - 蓝牙连接对锁止判断的影响

    /// 蓝牙一认证上，说明人已到车边：老缓存的车况（可能是一天前的「未锁」）不再可信
    private func onBleReady() {
        bleWasReady = true
        let stale = lastSync.map { Date().timeIntervalSince($0) > 90 } ?? true
        if offline || stale { lockUncertain = true }
        // 顺手用可用网络校正一次（没网时是静默失败）
        Task { await refreshVehicle(silent: true) }
    }

    /// 钥匙断开后车辆会自动落锁（实测）：界面先按已锁显示，别第二天还写着「未锁车」
    private func onBleLost() {
        guard bleWasReady else { return }
        bleWasReady = false
        guard var snap = vehicle else { return }
        snap.doorsLocked = true
        vehicle = snap
        persistSnapshot(snap)
        lockUncertain = false
    }

    /// 真正的离线：连不上网 / 找不到主机 / 连不上服务器
    static func isOfflineError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
                    NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                    NSURLErrorDNSLookupFailed, NSURLErrorTimedOut].contains(ns.code)
        }
        return false
    }

    /// 上一次同步时间的 HH:mm:ss
    var syncClock: String {
        guard let lastSync else { return "—" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: lastSync)
    }

    // MARK: - 车况本地缓存（没网也能看到上次状态）

    private static let snapshotKey = "zoom.lastSnapshotCache"

    private func persistSnapshot(_ snap: VehicleSnapshot) {
        guard let data = try? JSONEncoder().encode(snap) else { return }
        UserDefaults.standard.set(data, forKey: Self.snapshotKey)
    }

    private func restoreSnapshot() {
        guard let data = UserDefaults.standard.data(forKey: Self.snapshotKey),
              let snap = try? JSONDecoder().decode(VehicleSnapshot.self, from: data) else { return }
        vehicle = snap
        if lastSync == nil { lastSync = snap.syncedAt }
    }

    /// 是否已有车况（缓存或刚拉到）
    var hasSnapshot: Bool { vehicle != nil }

    /// 是否是「任务被取消」这一类错误（NSURLError -999 或 Swift 的 CancellationError）
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    /// 把 /car/data 的 data 段存成可读 JSON，设置页「车况原始数据」卡直接展示/复制。
    /// 只存 data 段，token 不会出现在这里。
    private func captureRawStatus(_ data: JSONObject, keys: String) {
        lastRawMeta = "\(keys == "*" ? "keys=* 全量" : "keys=降级基础字段")｜"
            + "字段 \(data.count) 个｜\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium))"
        guard
            let raw = try? JSONSerialization.data(withJSONObject: data,
                                                 options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
            let text = String(data: raw, encoding: .utf8)
        else {
            lastRawStatus = "（本次返回无法序列化成 JSON）"
            return
        }
        lastRawStatus = String(text.prefix(30_000))
    }

    /// 把网络层错误翻成人话，并保留原始 code 方便排查
    private func friendly(_ error: Error) -> String {
        if let e = error as? ApiError { return e.message }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            let tail = "（\(ns.code)）"
            switch ns.code {
            case NSURLErrorTimedOut: return "请求超时\(tail)，车在休眠时服务端要等车端唤醒"
            case NSURLErrorNotConnectedToInternet: return "手机没有网络\(tail)"
            case NSURLErrorNetworkConnectionLost: return "网络中断\(tail)，切蜂窝/切后台常出现"
            case NSURLErrorCannotFindHost: return "DNS 解析不到车厂域名\(tail)"
            case NSURLErrorCannotConnectToHost: return "连不上车厂服务器\(tail)"
            case NSURLErrorSecureConnectionFailed: return "TLS 握手失败\(tail)"
            case NSURLErrorCancelled: return "请求被中断\(tail)"
            default: return "网络错误\(tail) \(ns.localizedDescription)"
            }
        }
        return "\(ns.domain) \(ns.code): \(error.localizedDescription)"
    }

    // MARK: - 行程（本地累积，口径同 APK TripEntity）

    private func recordTrip(with snap: VehicleSnapshot) {
        guard snap.odometer > 0 else { return }
        let ud = UserDefaults.standard
        let prevOdo = ud.double(forKey: "zoom.lastOdo")
        let prevSoc = ud.integer(forKey: "zoom.lastSoc")
        let prevAt = ud.object(forKey: "zoom.lastSyncAt") as? Date ?? Date()
        defer {
            ud.set(snap.odometer, forKey: "zoom.lastOdo")
            ud.set(snap.soc, forKey: "zoom.lastSoc")
            ud.set(Date(), forKey: "zoom.lastSyncAt")
        }
        // 首次同步只立锚点，不产生行程
        guard prevOdo > 0, snap.odometer - prevOdo >= 0.5 else { return }
        let trip = Trip(start: prevAt, end: Date(),
                        km: snap.odometer - prevOdo,
                        startSoc: prevSoc, endSoc: snap.soc)
        trips.insert(trip, at: 0)
        if trips.count > 200 { trips.removeLast(trips.count - 200) }
        persistTrips()
    }

    private func persistTrips() {
        if let data = try? JSONEncoder().encode(trips) {
            UserDefaults.standard.set(data, forKey: "zoom.trips")
        }
    }

    private func loadTrips() {
        guard let data = UserDefaults.standard.data(forKey: "zoom.trips"),
              let list = try? JSONDecoder().decode([Trip].self, from: data) else { return }
        trips = list
    }

    func clearTrips() {
        trips = []
        UserDefaults.standard.removeObject(forKey: "zoom.trips")
    }

    /// 本月汇总
    var tripsThisMonth: (km: Double, count: Int, kwh: Double) {
        let cal = Calendar.current
        let now = Date()
        let list = trips.filter { cal.isDate($0.start, equalTo: now, toGranularity: .month) }
        let km = list.reduce(0) { $0 + $1.km }
        let kwh = list.reduce(0) { $0 + (($1.kwhPer100 ?? 0) * $1.km / 100) }
        return (km, list.count, kwh)
    }

    // MARK: - 车控

    /// 正在下发的指令（cloud 名）。按钮据此转圈，同时全局只允许一条在途，
    /// 服务端并发会回 999「上一条指令尚未执行完成」。
    @Published private(set) var runningCloud: String?

    var controlBusy: Bool { runningCloud != nil }

    /// 这些指令车端执行完到状态回传有延迟，同步前多等几秒
    static let slowSyncCommands: Set<String> = [
        "LockDoor", "UnLockDoor", "OpenWindow", "CloseWindow", "WindowSlit",
        "OpenTrunk", "CloseTrunk", "TrunkUp", "TrunkDown",
        "SkyWindowLiftUp", "CloseDormer", "SunshadeOpen", "SunshadeClose",
    ]

    // MARK: - 蓝牙控车

    /// 数字钥匙（DK）签名要用的用户 id：优先 iov 域的 32 位 userId，
    /// 缺失时才退回社区 id（老账号没重新拉过车辆详情时会走这条路）
    var dkUserId: String {
        if let v = creds.dkUserId, !v.isEmpty { return v }
        return creds.userId
    }

    /// 走近场蓝牙通道发一条 RKE。成功同样触发一次车况刷新。
    func blePerform(_ bleName: String, label: String) async {
        guard creds.hasCar else {
            show("请先登录并同步车辆", ok: false)
            return
        }
        if ble.busy {
            show("上一条蓝牙指令还在执行", ok: false)
            return
        }
        show("正在通过蓝牙下发「\(label)」…", ok: true)
        lastControlChannel = "蓝牙"
        let r = await ble.send(bleName: bleName,
                               token: creds.carToken,
                               carId: creds.carId,
                               userId: dkUserId)
        show(r.0 ? "「\(label)」已执行" : r.1, ok: r.0)
        if r.0 {
            optimisticApply(bleName: bleName)
            // 车端执行完到状态回传有延迟：连拉几次，界面不用等用户手动下拉
            await refreshSoon([1.0, 2.5, 5.0, 8.0])
        }
    }

    // MARK: - 桌面小组件 / 外部深链
    /// zoomfuel://quick?do=lock|unlock|find|climate
    /// 从桌面小组件点进来就立刻下发，不再让用户点第二次；
    /// 在车旁已认证蓝牙就走近场通道，否则走云端（perform 内部自己选）。
    func handleDeepLink(_ url: URL) {
        guard url.scheme == "zoomfuel" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let key = items.first(where: { $0.name == "do" })?.value else { return }
        Task { @MainActor in
            // 冷启动时登录态/车辆资料可能还没回来，最多等 3s
            for _ in 0..<10 where !creds.hasCar {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            switch key {
            case "lock":
                await perform("LockDoor")
            case "unlock":
                await perform("UnLockDoor")
            case "find":
                await perform("RemoteSearchCar")
            case "climate":
                // 空调要带温度：开着取车端设定，关着取上次用过的温度
                let t = climateTarget(vehicle)
                await perform("OpenAir", params: ["temperature": "\(Int(t))"])
            case "window":
                await perform("CloseWindow")
            default:
                break
            }
        }
    }

    /// 最近一次车控走的通道（蓝牙/云端），首页和提示里显示
    @Published var lastControlChannel = ""

    // MARK: - 小组件同步

    private var lastWidgetPush: Date = .distantPast
    private var lastWidgetLocked: Bool?

    /// 把车况和控车凭据写进 App Group，小组件进程才能显示数据、直接发指令
    private func pushWidget(_ snap: VehicleSnapshot) {
        WidgetBridge.publish(soc: snap.soc,
                             evRange: snap.evRange,
                             fuelLiters: snap.fuelLiters,
                             fuelRange: snap.fuelRange,
                             locked: snap.doorsLocked,
                             charging: snap.charging,
                             carToken: creds.carToken,
                             communityToken: creds.communityToken,
                             carId: creds.carId,
                             vin: creds.vin,
                             phone: creds.phone,
                             deviceId: creds.deviceId,
                             plate: creds.plate,
                             targetTemp: climateTarget(snap))
        relayPush(snap)
        // 锁状态变了立刻刷，其余最多 30 秒刷一次，让小组件跟得上
        let changed = lastWidgetLocked != snap.doorsLocked
        if changed || Date().timeIntervalSince(lastWidgetPush) > 30 {
            lastWidgetPush = Date()
            lastWidgetLocked = snap.doorsLocked
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.widgetKind)
        }
    }

    // MARK: - 中转服务器（小组件主数据源）

    private var lastRelayPush: Date = .distantPast

    private func relayPush(_ snap: VehicleSnapshot) {
        guard creds.hasCar else { return }
        // 控车后锁状态变了要立刻推，平时 20 秒一次
        let changed = lastWidgetLocked != snap.doorsLocked
        guard changed || Date().timeIntervalSince(lastRelayPush) > 20 else { return }
        lastRelayPush = Date()
        let body = Relay.payload(soc: snap.soc,
                                 evRange: snap.evRange,
                                 fuelLiters: snap.fuelLiters,
                                 fuelRange: snap.fuelRange,
                                 locked: snap.doorsLocked,
                                 charging: snap.charging,
                                 targetTemp: climateTarget(snap),
                                 plate: creds.plate,
                                 carToken: creds.carToken,
                                 communityToken: creds.communityToken,
                                 carId: creds.carId,
                                 vin: creds.vin,
                                 phone: creds.phone,
                                 pin: PinVault.load() ?? "")
        Task { @MainActor in
            let ok = await Relay.push(body)
            self.relayLast = Date()
            self.relayLog = ok ? "已同步到中转服务器" : "中转服务器连不上（\(Relay.base)）"
        }
    }

    /// 空调设定温度：开着以车端为准，关着用上一次设置的温度，别每次退回 32°
    private func climateTarget(_ snap: VehicleSnapshot?) -> Double {
        guard let snap else { return UserDefaults.standard.object(forKey: "climate.lastTemp") as? Double ?? 26 }
        if snap.climateOn, (18...32).contains(snap.targetTemp) { return snap.targetTemp }
        if let last = UserDefaults.standard.object(forKey: "climate.lastTemp") as? Double,
           (18...32).contains(last) { return last }
        return (18...32).contains(snap.targetTemp) ? snap.targetTemp : 26
    }

    /// 设置页手动推一次（不节流，也不要求刚同步过）
    func pushRelayNow() {
        guard let v = vehicle, creds.hasCar else {
            relayLog = "还没有车况数据，先刷新一次"
            return
        }
        lastRelayPush = .distantPast
        relayPush(v)
        reloadWidgets()
    }

    /// 设置页「刷新小组件」按钮：不节流，立刻让小组件重读数据
    func reloadWidgets() {
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 回到前台/首屏出现时补发一次：哪怕车况是缓存的，也要确保小组件有数据
    func publishWidgetFromCache() {
        // 先把凭据写进去：即使还没拉到车况，小组件上的按钮也能直接控车
        if creds.hasCar {
            WidgetBridge.publishCredentials(carToken: creds.carToken,
                                            communityToken: creds.communityToken,
                                            carId: creds.carId,
                                            vin: creds.vin,
                                            phone: creds.phone,
                                            deviceId: creds.deviceId,
                                            plate: creds.plate)
        }
        guard let v = vehicle else {
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        WidgetBridge.publish(soc: v.soc,
                             evRange: v.evRange,
                             fuelLiters: v.fuelLiters,
                             fuelRange: v.fuelRange,
                             locked: v.doorsLocked,
                             charging: v.charging,
                             carToken: creds.carToken,
                             communityToken: creds.communityToken,
                             carId: creds.carId,
                             vin: creds.vin,
                             phone: creds.phone,
                             deviceId: creds.deviceId,
                             plate: creds.plate,
                             targetTemp: v.targetTemp)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.widgetKind)
    }

    /// 连续补拉车况：控车之后立刻拉通常还是旧状态，隔几秒各拉一次
    func refreshSoon(_ delays: [Double] = [1.0, 3.0, 6.0]) async {
        for d in delays {
            try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000))
            await refreshVehicle()
        }
    }

    // MARK: - 定时刷新（前台每 12s 一次，保证状态不滞后）

    private var syncLoop: Task<Void, Never>?

    func startAutoSync(interval: TimeInterval = 12) {
        guard syncLoop == nil else { return }
        syncLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.refreshVehicle(silent: true)
            }
        }
    }

    func stopAutoSync() {
        syncLoop?.cancel()
        syncLoop = nil
    }

    func isRunning(_ cloud: String) -> Bool { runningCloud == cloud }

    func label(of cloud: String) -> String {
        ControlCommand.all.first { $0.cloud == cloud }?.label ?? cloud
    }

    @discardableResult
    func perform(_ cloud: String,
                 params: [String: String] = [:],
                 jsonParams: [String: Any] = [:],
                 pin: String? = nil,
                 waitForResult: Bool = true) async -> ControlOutcome? {
        guard creds.hasCar else {
            show("请先登录并同步车辆", ok: false)
            return nil
        }
        if ControlCommand.unsupported.contains(cloud) {
            show("该车型不支持此指令（实测车端不回执）", ok: false)
            return nil
        }
        // 优先蓝牙：已连上并完成钥匙认证、且这条指令有蓝牙码，就走近场通道
        if blePreferred, ble.ready,
           let name = ControlCommand.all.first(where: { $0.cloud == cloud })?.ble {
            await blePerform(name, label: label(of: cloud))
            return nil
        }
        // 没网又没连上蓝牙：云端一定失败，直接说明，省得等超时
        if offline, !(blePreferred && ble.ready) {
            show("手机没网，蓝牙也没连上车，这条指令发不出去", ok: false)
            return nil
        }
        // 防重复点击：上一条还没回来就再点，直接拦掉，不发给服务端
        if let busy = runningCloud {
            show("「\(label(of: busy))」还在执行，等它回来再点", ok: false)
            return nil
        }
        runningCloud = cloud
        defer { runningCloud = nil }
        show("正在下发「\(label(of: cloud))」…", ok: true)
        do {
            var usedPin = pin
            // Pin 级指令（无钥匙驾驶）如果本地记住过密码，直接带上，少一次往返
            if usedPin == nil, ControlCommand.level(of: cloud) == .pin {
                usedPin = PinVault.load()
            }

            func send(_ p: String?) async throws -> ControlOutcome {
                try await control.send(
                    cloud: cloud, params: params, jsonParams: jsonParams, pin: p,
                    token: creds.carToken, carId: creds.carId,
                    phone: creds.phone, deviceId: creds.deviceId
                )
            }

            var sent = try await send(usedPin)
            recordDebug(cloud, sent, pin: usedPin)

            // 服务端要控车密码（code=3 / msg 含 PIN、鉴权、控车码、密码）→ 先拿记住的密码重试
            if !sent.ok, needsPin(sent) {
                let cached = PinVault.load()
                if usedPin == nil, let cached, !cached.isEmpty {
                    usedPin = cached
                    sent = try await send(cached)
                    recordDebug(cloud, sent, pin: cached)
                }
                if !sent.ok, needsPin(sent) {
                    if sent.code == "5" || sent.message.contains("未设置") || sent.message.contains("未绑定") {
                        show("这个账号还没设置控车密码，只能先去官方 App 设一次 6 位数", ok: false)
                    } else {
                        // 弹数字键盘，不覆盖用户正在看的页面（jsonParams 必须一起带回去重发）
                        pinPrompt = PinPrompt(command: cloud, params: params, jsonParams: jsonParams,
                                              message: sent.message.isEmpty ? "请输入 6 位控车密码" : sent.message)
                    }
                    return sent
                }
            }

            guard sent.ok, let tid = sent.taskId else {
                // 1005 非用户常用设备 / 1004 其他设备风控：走一次短信登记再重试
                if sent.code == "1005" || sent.code == "1004" {
                    bindPrompt = BindPrompt(type: sent.code == "1005" ? "1" : "0",
                                            originCode: sent.code,
                                            command: cloud)
                    show("这台设备还没登记，先验证一下", ok: false)
                    return sent
                }
                let codeText = sent.code.isEmpty ? "空" : sent.code
                let failText = sent.message.isEmpty ? ("下发失败 code=" + codeText) : sent.message
                show(failText, ok: false)
                return sent
            }
            guard waitForResult else {
                show("「\(label(of: cloud))」已下发", ok: true)
                return sent
            }
            let r = await control.waitResult(taskId: tid, token: creds.carToken, carId: creds.carId)
            let ok = r.ok || r.code == "1015"
            let text = ok
                ? (r.message.isEmpty ? "「\(label(of: cloud))」执行成功" : r.message)
                : "执行失败 \(r.status) \(r.code) \(r.message)"
            show(text, ok: ok)
            // 结果已到手，先放开按钮再刷车况，别让转圈拖到同步结束
            runningCloud = nil
            lastControlChannel = "云端"
            optimisticApply(cloud)
            // 车门/车窗/尾门类指令车端执行有 1~3s 延迟，立刻拉还是旧状态，隔几秒多拉几次
            if Self.slowSyncCommands.contains(cloud) {
                await refreshSoon([2.0, 4.5, 7.0, 10.0])

            } else {
                await refreshSoon([1.0, 3.0])
            }
            return r
        } catch {
            // 异常也要留下痕迹并回给调用方：以前返回 nil，预约空调页只能显示
            // 「没拿到回包」，真正的报错（如 OAEP 超长）被吞掉了
            let fail = ControlOutcome(ok: false, taskId: nil, status: "",
                                      code: "EX", message: error.localizedDescription,
                                      raw: "本地异常（未收到服务端回包）：\(error)")
            recordDebug(cloud, fail, pin: pin)
            show("下发异常：\(error.localizedDescription)", ok: false)
            return fail
        }
    }

    /// 把这次 execute 的返回记下来（设置页展示，失败时能直接看到服务端原文）
    private func recordDebug(_ cloud: String, _ r: ControlOutcome, pin: String?) {
        let t = DateFormatter()
        t.dateFormat = "HH:mm:ss"
        lastControlDebug = """
        \(t.string(from: Date()))  cmd=\(cloud)
        deviceId=\(creds.deviceId)
        pin=\(pin == nil ? "无" : "已带(\(pin!.count)位)")
        ok=\(r.ok) code=\(r.code.isEmpty ? "空" : r.code) task=\(r.taskId ?? "-")
        msg=\(r.message)
        raw=\(r.raw.isEmpty ? "-" : r.raw)
        """
    }

    /// 指令成功后先把本地状态改掉（车端回传有 1~6s 延迟，界面不用干等）
    private func optimisticApply(_ cloud: String) {
        guard var snap = vehicle else { return }
        switch cloud {
        case "OpenTrunk", "TrunkUp":
            snap.trunkOpen = true
        case "CloseTrunk", "TrunkDown":
            snap.trunkOpen = false
        case "LockDoor":
            snap.doorsLocked = true
        case "UnLockDoor":
            snap.doorsLocked = false
        case "OpenWindow", "WindowSlit":
            snap.windowOpen = true
        case "CloseWindow":
            snap.windowOpen = false
        case "SunshadeOpen", "SkyWindowLiftUp":
            snap.sunshadeOpen = true
        case "SunshadeClose", "CloseDormer":
            snap.sunshadeOpen = false
        case "OpenAir":
            snap.climateOn = true
        case "CloseAir":
            snap.climateOn = false
        default:
            return
        }
        vehicle = snap
        publishWidgetFromCache()
    }

    private func optimisticApply(bleName: String) {
        switch bleName {
        case "openTrunk": optimisticApply("OpenTrunk")
        case "closeTrunk": optimisticApply("CloseTrunk")
        case "lockCar": optimisticApply("LockDoor")
        case "unlockCar": optimisticApply("UnLockDoor")
        case "openWindow": optimisticApply("OpenWindow")
        case "closeWindow": optimisticApply("CloseWindow")
        default: break
        }
    }

    /// 服务端这次是不是在要控车密码
    private func needsPin(_ r: ControlOutcome) -> Bool {
        if r.code == "3" || r.code == "5" { return true }
        let m = r.message
        if m.isEmpty { return false }
        return ["PIN", "pin", "鉴权", "控车码", "控车密码", "密码"].contains { m.contains($0) }
    }

    /// 用户输完 6 位密码：带 pin 重发同一条指令，成功就记住
    @discardableResult
    func submitPin(_ pin: String) async -> Bool {
        guard let prompt = pinPrompt else { return false }
        pinPrompt = nil
        let r = await perform(prompt.command, params: prompt.params,
                              jsonParams: prompt.jsonParams, pin: pin)
        guard let r else { return false }
        if r.ok {
            PinVault.save(pin)
            return true
        }
        if needsPin(r) {
            pinPrompt = PinPrompt(command: prompt.command, params: prompt.params,
                                  jsonParams: prompt.jsonParams,
                                  message: r.message.isEmpty ? "控车密码不正确" : r.message)
            show("控车密码不正确", ok: false)
            return false
        }
        return true
    }

    // MARK: - 场景

    func runScene(_ scene: ZoomScene) async {
        sceneRun[scene.key] = .running(step: 0)
        for (i, step) in scene.steps.enumerated() {
            sceneRun[scene.key] = .running(step: i)
            let r = await perform(step.command, params: step.params)
            // EX=本地异常（r60 起不再返回 nil），与旧版 nil 同样中止场景
            if r == nil || r?.code == "EX" {
                sceneRun[scene.key] = .failed("第 \(i + 1) 步下发失败")
                return
            }
            if step.wait > 0 {
                // 服务端要求两条指令间隔 3~4 秒，短延时也补到 3.5 秒
                try? await Task.sleep(nanoseconds: UInt64(max(step.wait, 4)) * 1_000_000_000)
            } else {
                try? await Task.sleep(nanoseconds: 3_500_000_000)
            }
        }
        sceneRun[scene.key] = .done
    }

    func saveScene(_ scene: ZoomScene) {
        if let idx = customScenes.firstIndex(where: { $0.key == scene.key }) {
            customScenes[idx] = scene
        } else {
            customScenes.append(scene)
        }
        persistScenes()
    }

    func deleteScene(_ scene: ZoomScene) {
        customScenes.removeAll { $0.key == scene.key }
        persistScenes()
    }

    private func persistScenes() {
        if let data = try? JSONEncoder().encode(customScenes) {
            UserDefaults.standard.set(data, forKey: "zoom.scenes")
        }
    }

    private func loadScenes() {
        guard let data = UserDefaults.standard.data(forKey: "zoom.scenes"),
              let list = try? JSONDecoder().decode([ZoomScene].self, from: data) else { return }
        customScenes = list
    }

    // MARK: - 提示

    func show(_ text: String, ok: Bool) {
        toast = (text, ok)
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if toast?.text == text { toast = nil }
        }
    }

    func setPaint(_ id: String) {
        CredentialStore.shared.update { $0.paintId = id }
        creds = CredentialStore.shared.value
    }

    /// 手动把 deviceId 换成 Python 那台机器的号后刷新本地会话
    func resetDeviceId() {
        CredentialStore.shared.update { $0.deviceId = DeviceIdentity.currentOrCreate() }
        creds = CredentialStore.shared.value
        show("设备号已对齐：\(creds.deviceId)", ok: true)
    }

    var paint: Paint { Paint(rawValue: creds.paintId) ?? .white }

    // MARK: - 设备登记

    /// 发控车风险短信（1005/1004 之后的第一步）
    func sendBindSms() async {
        guard creds.hasCar, !creds.phone.isEmpty else {
            show("缺少车辆或手机号，先重新登录", ok: false)
            return
        }
        bindSending = true; defer { bindSending = false }
        do {
            let resp = try await control.sendBindSms(token: creds.carToken,
                                                     carId: creds.carId,
                                                     phone: creds.phone)
            let code = codeString(resp)
            if code == "0" || code == "200" {
                show("验证码已发送，5 分钟内有效", ok: true)
            } else {
                show(resp.str("msg") ?? "发送失败 code=\(code)", ok: false)
            }
        } catch {
            show("发送失败：\(error.localizedDescription)", ok: false)
        }
    }

    /// 提交验证码完成登记，成功后自动重放刚被拦下的那条指令
    func submitBind(code: String) async {
        guard let prompt = bindPrompt else { return }
        guard code.count >= 4 else {
            show("请输入完整的验证码", ok: false)
            return
        }
        bindSending = true; defer { bindSending = false }
        do {
            let r = try await control.bindDevice(token: creds.carToken,
                                                 carId: creds.carId,
                                                 phone: creds.phone,
                                                 code: code,
                                                 deviceId: creds.deviceId,
                                                 type: prompt.type)
            guard r.ok else {
                show(r.message.isEmpty ? "登记失败 code=\(r.code)" : r.message, ok: false)
                return
            }
            bindPrompt = nil
            show("设备已登记，重新下发指令", ok: true)
            if !prompt.command.isEmpty {
                await perform(prompt.command)
            }
        } catch {
            show("登记失败：\(error.localizedDescription)", ok: false)
        }
    }

    // MARK: - 社区 / OTA

    func refreshPoints() async {
        guard !creds.memberId.isEmpty else { return }
        do {
            let rows = try await community.points(memberId: creds.memberId)
            // 返回是数组，取 totalPoint / point 里的第一个数值字段
            for row in rows {
                if let n = row.int("totalPoint") ?? row.int("point") ?? row.int("points") {
                    points = n
                    return
                }
            }
        } catch {
            // 积分失败不打扰用户
        }
    }

    func refreshSignin() async {
        guard !creds.userId.isEmpty else { return }
        signedToday = (try? await community.signedToday(userId: creds.userId)) ?? false
    }

    /// 对应 APK 的 DailySignWorker：每次进 App 补一次签到，同一天只补一次
    func autoSignIfNeeded() async {
        guard !creds.userId.isEmpty else { return }
        await refreshSignin()
        guard !signedToday else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date())
        guard UserDefaults.standard.string(forKey: "zoom.lastAutoSign") != today else { return }
        if (try? await community.sign(userId: creds.userId)) != nil {
            UserDefaults.standard.set(today, forKey: "zoom.lastAutoSign")
            signedToday = true
            await refreshPoints()
        }
    }

    func loadOta() async {
        guard creds.hasCar else { return }
        ota = try? await vehicleSvc.ota(token: creds.carToken, carId: creds.carId)
    }

    /// OTA 升级进度（必须带 taskId，没有任务就查不到）
    func refreshOtaProgress() async {
        guard let info = ota, !info.taskId.isEmpty else { return }
        let p = (try? await vehicleSvc.otaProgress(taskId: info.taskId,
                                                   token: creds.carToken,
                                                   carId: creds.carId)) ?? -1
        ota?.progress = p
    }

    func manuals() async -> [VehicleService.ManualDoc] {
        guard creds.hasCar else { return [] }
        return (try? await vehicleSvc.manuals(token: creds.carToken, carId: creds.carId)) ?? []
    }

    /// kind: charge / battery-heating / air
    /// 注意：服务端会把已取消的预约也留在列表里（active=false），
    /// 这里不做过滤——充电、预热要能显示「已停用」，需要过滤的地方用 activeTasks / activeFirst。
    func taskList(_ kind: String) async -> [JSONObject] {
        guard creds.hasCar else { return [] }
        return (try? await vehicleSvc.tasks(kind: kind, token: creds.carToken, carId: creds.carId)) ?? []
    }

    /// 只看还在生效的预约（active 缺省视为生效）
    static func isTaskActive(_ t: JSONObject) -> Bool {
        guard let a = t.str("active")?.lowercased() else { return true }
        return !(a == "false" || a == "0" || a == "disable")
    }

    func activeTasks(_ kind: String) async -> [JSONObject] {
        let rows = await taskList(kind)
        return rows.filter { Self.isTaskActive($0) }
    }
}