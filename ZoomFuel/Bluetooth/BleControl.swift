import Foundation
import Combine

/// APK BleKeyGatewayKt.RKE_CODES：蓝牙指令名 → 24 位码
enum RkeCodes {
    static let map: [String: Int64] = [
        "unlockCar": 16908544,
        "lockCar": 16908800,
        "openTrunk": 16843008,
        "closeTrunk": 16843264,
        "downWindow": 16974848,
        "raiseWindow": 16974592,
        "searchCar": 17039616,
        "openTail": 17236224,
        "closeTail": 17236480,
        "startEngine": 17105152,
        "stopEngine": 17105408,
    ]

    static func code(_ name: String) -> Int64? { map[name] }
}

/// 近场蓝牙控车。把 BleKeyLink（GATT）+ DkAuthSession（钥匙握手）+ RKE 串起来，
/// 对外只暴露「连接 / 认证状态 / 发一条指令」。
@MainActor
final class BleControl: ObservableObject {
    static let shared = BleControl()

    @Published private(set) var linkState: BleKeyLink.LinkState = .idle
    @Published private(set) var peers: [BleKeyLink.Peer] = []
    @Published private(set) var authText = "未认证"
    @Published private(set) var ready = false
    @Published private(set) var logText = ""
    @Published private(set) var keyMac = ""
    @Published private(set) var offlineLeft = 50
    @Published var busy = false

    private let link = BleKeyLink()
    private var session: DkAuthSession?
    private var material: DkKeyMaterial?
    private var pendingRke: Int?
    private var authTimer: Task<Void, Never>?
    private var authProbe: Task<Void, Never>?
    /// 每次 beginAuth 自增，用来作废旧连接留下的定时器
    private var authSeq = 0
    private var provisioning = false
    /// 首页自动接管：开着就允许失败/掉线后自动重扫
    private var autoMode = false
    private var autoAttempts = 0
    private var retryTask: Task<Void, Never>?
    private var didHardReset = false

    private let peerKey = "zoom.ble.peerid"
    private let peerNameKey = "zoom.ble.peername"
    /// 本车 BLE 名 = CA + VIN 后 14 位，由首页传入，用来在扫描时精准认车
    private var expectedName = ""
    /// 上一次是否认证成功过：成功过的车掉线后 0.3s 内立刻回连，做到「靠近秒连」
    private var wasReady = false

    init() {
        link.onState = { [weak self] s in
            Task { @MainActor in self?.applyLinkState(s) }
        }
        link.onPeers = { [weak self] list in
            Task { @MainActor in
                guard let self else { return }
                self.peers = list
                // 扫到的车里，名字和记住的车一致就直接连，不用手动点
                guard self.autoMode, !self.isConnected,
                      case .scanning = self.linkState else { return }
                let saved = self.savedPeerName
                let expected = self.expectedName
                let names = [saved, expected].filter { !$0.isEmpty }
                let caOnly = list.filter { $0.name.hasPrefix("CA") }
                let hit = names.isEmpty
                    ? (caOnly.count == 1 ? caOnly[0] : nil)   // 没有记住名字时只认唯一一台，避免连到旁边那台车
                    : list.first { p in names.contains(p.name) }
                if let hit {
                    self.appendLog("扫到 \(hit.name)，自动连接")
                    self.connect(hit)
                }
            }
        }
        link.onFrame = { [weak self] data in
            Task { @MainActor in self?.handleFrame(data) }
        }
        link.onLog = { [weak self] text in
            Task { @MainActor in self?.appendLog(text) }
        }
        link.onDisconnect = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.session = nil
                self.ready = false
                self.authText = "连接已断开"
                // 认证过的车：立刻回连（不扫描、不退避），用户靠近就该是秒连
                if self.wasReady {
                    self.appendLog("已认证连接断开，立即回连")
                    self.retryTask?.cancel()
                    self.retryTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        guard let self, self.autoMode, !self.isConnected else { return }
                        await self.openLink()
                    }
                } else {
                    self.scheduleRetryScan(after: 2)
                }
            }
        }
        offlineLeft = DkKeyStore.shared.offlineLeft
        keyMac = DkKeyStore.shared.carMac
    }

    // MARK: - 连接

    func scan() {
        link.scan()
    }

    func connect(_ peer: BleKeyLink.Peer) {
        UserDefaults.standard.set(peer.id.uuidString, forKey: peerKey)
        UserDefaults.standard.set(peer.name, forKey: peerNameKey)
        link.connect(peer.id)
    }

    /// 记住的车辆名（连接状态条和蓝牙页用来显示「我的车」）
    var savedPeerName: String {
        UserDefaults.standard.string(forKey: peerNameKey) ?? ""
    }

    func reconnectSaved() {
        guard let s = UserDefaults.standard.string(forKey: peerKey),
              let id = UUID(uuidString: s) else { return }
        link.connect(id)
    }

    var isConnected: Bool {
        if case .connected = linkState { return true }
        return false
    }

    /// 首页/冷启动自动接管：先备好钥匙，有记忆车辆就直连，没有就扫描。
    /// 失败或掉线后按 3s 间隔自动重扫，直到连上或用户手动断开。
    func autoStart(token: String, carId: String, userId: String, vin: String = "") async {
        autoMode = true
        autoAttempts = 0
        if !vin.isEmpty, vin.count > 14 {
            expectedName = "CA" + vin.suffix(14)
        }
        guard !carId.isEmpty, !token.isEmpty else { return }
        // 只有 iov 的 32 位 userId 才能签名，社区 id 传上去必被拒；等详情回来再下钥匙
        if material == nil, !busy, userId.count == 32 {
            _ = await prepareKey(token: token, carId: carId, userId: userId)
        }
        guard !isConnected else { return }
        try? await openLink()
    }

    /// 打开链路：先试记忆句柄，同时开扫描（句柄失效或车端还没释放旧连接时，扫描能兜住）
    private func openLink() async {
        guard savedPeerAvailable else { scan(); return }
        reconnectSaved()
        // 给直连一点时间，没起来就并行扫描，靠名字认车
        try? await Task.sleep(nanoseconds: 900_000_000)
        if isConnected { return }
        if case .connecting = linkState { return }
        scan()
    }

    /// 回到前台时校正状态：系统可能在挂起期间悄悄断了链，UI 却还显示已连接
    func reevaluateOnForeground() async {
        guard autoMode else { return }
        if isConnected, !link.isConnected {
            appendLog("回到前台发现链路已断，重新连接")
            session = nil
            ready = false
            authText = "未认证"
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, self.autoMode, !self.isConnected else { return }
                await self.openLink()
            }
            return
        }
        if !isConnected { await openLink() }
    }

    /// 用户手动救急：把蓝牙栈整个重建再扫（强杀 App 后连不上时点这个）
    func resetBluetooth() {
        appendLog("手动重置蓝牙")
        retryTask?.cancel()
        didHardReset = false
        wasReady = false
        session = nil
        ready = false
        authText = "未认证"
        link.hardReset()
        autoMode = true
        scan()
    }

    /// 用户主动断开后就不再自动重连
    func stopAuto() {
        autoMode = false
        retryTask?.cancel()
        retryTask = nil
    }

    private func scheduleRetryScan(after seconds: Double = 3) {
        guard autoMode else { return }
        retryTask?.cancel()
        autoAttempts += 1
        // 强杀 App 后旧连接可能还挂在系统/车端，连不上三次就把蓝牙栈重建一次
        if autoAttempts == 3, !didHardReset {
            didHardReset = true
            appendLog("连续 3 次没连上，重建蓝牙栈后继续")
            link.hardReset()
        }
        // 固定 3s 一次、最多 20 次（约 1 分钟）；再失败就停下，别无限扫耗电
        guard autoAttempts <= 20 else {
            autoAttempts = 0
            authText = "多次没连上车，点「重置蓝牙」或上车后再试"
            appendLog("自动重试已暂停（约 1 分钟没连上）")
            return
        }
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, self.autoMode, !self.isConnected else { return }
            // 蓝牙关着/没授权时重试没有意义，避免日志刷屏
            switch self.linkState {
            case .poweredOff, .unauthorized: return
            default: break
            }
            await self.openLink()
        }
    }

    var savedPeerAvailable: Bool {
        UserDefaults.standard.string(forKey: peerKey) != nil
    }

    func disconnect() {
        stopAuto()
        authProbe?.cancel()
        wasReady = false
        link.disconnect()
        session = nil
        ready = false
        authText = "未认证"
    }

    private func applyLinkState(_ s: BleKeyLink.LinkState) {
        linkState = s
        appendLog("状态：\(s.text)")
        switch s {
        case .connected:
            retryTask?.cancel()
            autoAttempts = 0
            didHardReset = false
            beginAuth()
        case .idle:
            ready = false
            authTimer?.cancel()
        case .failed(_):
            ready = false
            authTimer?.cancel()
            scheduleRetryScan(after: 3)
        default:
            break
        }
    }

    /// 车端在连上并订阅 FFFE 后会下发 GPD/AUTH 请求；给 20s 窗口
    private func beginAuth() {
        guard let material else {
            authText = "未下载数字钥匙"
            appendLog("已连接但没有钥匙材料，需先下载钥匙")
            return
        }
        session = DkAuthSession(material: material, mtu: link.maxWriteLength)
        authText = "等待车端发起钥匙认证…"
        ready = false
        authSeq += 1
        let seq = authSeq
        authTimer?.cancel()
        authTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, self.authSeq == seq else { return }
            if !self.ready {
                self.authText = "20s 内没收到车端认证请求（车可能已休眠，或需要先解锁车门）"
                self.appendLog("认证超时")
            }
        }
        // 车端有时连上后先推一帧加密通知、迟迟不下发 GPD；等 8s 没动静就断开重连，
        // 重新连上后车端大概率会按正常顺序发 GPD，这是实测最容易拿到认证机会的方式
        authProbe?.cancel()
        authProbe = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, self.authSeq == seq, case .connected = self.linkState,
                  !self.ready, let s = self.session, s.state == 0 else { return }
            self.appendLog("车端 8s 内没发起 GPD，断开重连")
            self.link.disconnect()
            self.scheduleRetryScan(after: 2)
        }
    }

    private func handleFrame(_ data: Data) {
        guard let session else {
            appendLog("收到帧但没有会话（忽略）")
            return
        }
        session.updateMtu(link.maxWriteLength)
        let reaction = session.onData(data)
        for n in session.takeNotes() { appendLog(n) }
        if !reaction.writes.isEmpty {
            link.write(reaction.writes)
        }
        for event in reaction.events {
            switch event {
            case .authSuccess:
                ready = true
                wasReady = true
                authText = "钥匙认证成功，可用蓝牙控车"
                appendLog("认证成功（安全通道已建立）")
                authTimer?.cancel()
                authProbe?.cancel()
            case .authFailure(let reason):
                ready = false
                authText = "认证失败：\(reason)"
                appendLog("认证失败：\(reason)")
                authTimer?.cancel()
            case .rkeResult(let code):
                appendLog("RKE 回执 code=\(code)")
                finishRke(code)
            }
        }
    }

    private func finishRke(_ code: Int) {
        pendingRke = code
    }

    // MARK: - 钥匙准备

    /// 本地有钥匙材料就直接用；否则走云端 /dk/key 下载（需要登录态与 carId）
    /// - Parameter force: true 时忽略本机缓存，重新向服务端申请一把（离线次数用完后用）
    func prepareKey(token: String, carId: String, userId: String, force: Bool = false) async -> String? {
        if !force, let m = DkKeyStore.shared.material(carId: carId), m.valid {
            material = m
            keyMac = DkKeyStore.shared.load(carId: carId)?.mac ?? ""
            offlineLeft = DkKeyStore.shared.offlineLeft
            return nil
        }
        busy = true
        defer { busy = false }
        // 连点会并发下载：第二次注册会拿到新的 publicKeyId，还可能把第一次的记录顶掉
        if provisioning { return "钥匙正在下载中，请稍等" }
        provisioning = true
        defer { provisioning = false }
        appendLog("开始下载数字钥匙… userId=\(userId)")
        if userId.count != 32 {
            appendLog("注意：userId 不是 iov 的 32 位 id，服务端大概率回「签名不正确」")
        }
        do {
            let stored = try await DkProvisioner().provision(token: token, carId: carId, userId: userId)
            let signMode = UserDefaults.standard.integer(forKey: "zoom.ble.signmode")
            appendLog("钥匙下载成功 mac=\(stored.mac) keyId=\(stored.keyId) 签名口径=v\(signMode)")
            keyMac = stored.mac
            material = DkKeyStore.shared.material(carId: carId)
            offlineLeft = DkKeyStore.shared.offlineLeft
            if material == nil { return "钥匙已下载但本地解密失败" }
            return nil
        } catch {
            appendLog("下载失败：\(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    // MARK: - 发指令

    /// 发一条 RKE。返回 (是否成功, 说明)。失败原因会写进日志，便于对着车端排查。
    func send(bleName: String, token: String, carId: String, userId: String) async -> (Bool, String) {
        busy = true
        defer { busy = false }
        guard let code = RkeCodes.code(bleName) else {
            return (false, "「\(bleName)」没有对应的蓝牙指令码")
        }
        if ready == false {
            // 刚连上还没认证完，等一会儿
            if linkState == .connected, session != nil {
                authText = "等待钥匙认证…"
                let ok = await waitAuth(seconds: 8)
                if !ok { return (false, authText) }
            } else if linkState != .connected {
                return (false, "蓝牙未连接，先连车")
            }
        }
        if DkKeyStore.shared.offlineLeft <= 0 {
            // 离线次数用完：联网重新申请一把钥匙即可把计数恢复到 50，
            // 而不是一直卡在「请联网再试」却没有任何恢复入口
            appendLog("离线次数已用完，尝试联网重新申请钥匙")
            if let err = await prepareKey(token: token, carId: carId, userId: userId, force: true) {
                return (false, "蓝牙钥匙离线次数用完，联网重下钥匙失败：\(err)")
            }
            appendLog("新钥匙已就绪，离线次数恢复到 \(DkKeyStore.shared.offlineLeft)")
        }
        if material == nil {
            if let err = await prepareKey(token: token, carId: carId, userId: userId) {
                return (false, err)
            }
        }
        guard let session, session.ready else {
            return (false, "钥匙认证未完成，无法下发指令")
        }

        for attempt in 0..<2 {
            appendLog("下发 \(bleName) code=\(code)（第 \(attempt + 1) 次）")
            let frames = session.rkeWrites(code: code)
            if frames.isEmpty {
                return (false, "组帧失败（会话密钥缺失）")
            }
            // 清掉上一轮残留的回执，避免把上一条指令的结果当成这一条的
            pendingRke = nil
            link.write(frames)
            let result = await waitRke(seconds: 3)
            if let r = result {
                appendLog("RKE 结果码 \(r)（1/0 = 成功）")
                // APK：RKE_OK=1。0 是「无错误」的同义码，一并当成功。
                if r == DkAuthSession.rkeOk || r == 0 {
                    DkKeyStore.shared.decrementOffline()
                    offlineLeft = DkKeyStore.shared.offlineLeft
                    return (true, "蓝牙指令已执行（剩余离线次数 \(offlineLeft)）")
                }
                if r == DkAuthSession.rkeSecocError { continue }
                if r == DkAuthSession.rkeParseError {
                    return (false, "车端回执未识别，指令多半已下发，请看一眼车")
                }
                if r == DkAuthSession.rkeTimeout {
                    return (false, "车端回执超时，指令可能已执行")
                }
                return (false, "车端未确认这次操作（码 \(r)），若车已动作就是回执码差异，请看一眼车" + (r == 4 ? "；钥匙已过期" : (r == 7 ? "；钥匙在黑名单" : "")))
            }
            appendLog("第 \(attempt + 1) 次无回执，重发")
        }
        return (false, "蓝牙指令超时（车端无回执）")
    }

    private func waitAuth(seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if ready { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return ready
    }

    private func waitRke(seconds: Double) async -> Int? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let r = pendingRke {
                pendingRke = nil
                return r
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        pendingRke = nil
        return nil
    }

    // MARK: - 日志

    private func appendLog(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logText = String((logText + "\n\(f.string(from: Date())) \(text)").suffix(6000))
    }

    func clearLog() { logText = "" }
}
