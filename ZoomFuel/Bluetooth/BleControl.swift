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
    private var authWaiters: [CheckedContinuation<Bool, Never>] = []
    private var rkeWaiter: CheckedContinuation<Int?, Never>?
    private var authTimer: Task<Void, Never>?

    private let peerKey = "zoom.ble.peerid"

    init() {
        link.onState = { [weak self] s in
            Task { @MainActor in self?.applyLinkState(s) }
        }
        link.onPeers = { [weak self] list in
            Task { @MainActor in self?.peers = list }
        }
        link.onFrame = { [weak self] data in
            Task { @MainActor in self?.handleFrame(data) }
        }
        link.onLog = { [weak self] text in
            Task { @MainActor in self?.appendLog(text) }
        }
        link.onDisconnect = { [weak self] in
            Task { @MainActor in
                self?.session = nil
                self?.ready = false
                self?.authText = "连接已断开"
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
        link.connect(peer.id)
    }

    func reconnectSaved() {
        guard let s = UserDefaults.standard.string(forKey: peerKey),
              let id = UUID(uuidString: s) else { return }
        link.connect(id)
    }

    var savedPeerAvailable: Bool {
        UserDefaults.standard.string(forKey: peerKey) != nil
    }

    func disconnect() {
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
            beginAuth()
        case .idle, .failed(_):
            ready = false
            authTimer?.cancel()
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
        authTimer?.cancel()
        authTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self else { return }
            if !self.ready {
                self.authText = "20s 内没收到车端认证请求（车可能已休眠，或需要先解锁车门）"
                self.appendLog("认证超时")
            }
        }
    }

    private func handleFrame(_ data: Data) {
        guard let session else {
            appendLog("收到帧但没有会话（忽略）")
            return
        }
        session.updateMtu(link.maxWriteLength)
        let reaction = session.onData(data)
        if !reaction.writes.isEmpty {
            link.write(reaction.writes)
        }
        for event in reaction.events {
            switch event {
            case .authSuccess:
                ready = true
                authText = "钥匙认证成功，可用蓝牙控车"
                appendLog("认证成功（安全通道已建立）")
                authTimer?.cancel()
                resumeAuthWaiters(true)
            case .authFailure(let reason):
                ready = false
                authText = "认证失败：\(reason)"
                appendLog("认证失败：\(reason)")
                authTimer?.cancel()
                resumeAuthWaiters(false)
            case .rkeResult(let code):
                appendLog("RKE 回执 code=\(code)")
                finishRke(code)
            }
        }
    }

    private func resumeAuthWaiters(_ ok: Bool) {
        let list = authWaiters
        authWaiters.removeAll()
        list.forEach { $0.resume(returning: ok) }
    }

    private func finishRke(_ code: Int) {
        guard let w = rkeWaiter else { return }
        rkeWaiter = nil
        w.resume(returning: code)
    }

    // MARK: - 钥匙准备

    /// 本地有钥匙材料就直接用；否则走云端 /dk/key 下载（需要登录态与 carId）
    func prepareKey(token: String, carId: String, userId: String) async -> String? {
        if let m = DkKeyStore.shared.material(carId: carId), m.valid {
            material = m
            keyMac = DkKeyStore.shared.load(carId: carId)?.mac ?? ""
            offlineLeft = DkKeyStore.shared.offlineLeft
            return nil
        }
        busy = true
        defer { busy = false }
        appendLog("开始下载数字钥匙…")
        do {
            let stored = try await DkProvisioner().provision(token: token, carId: carId, userId: userId)
            appendLog("钥匙下载成功 mac=\(stored.mac) keyId=\(stored.keyId)")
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
            return (false, "蓝牙钥匙离线次数用完，请联网再试")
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
            link.write(frames)
            let result = await waitRke(seconds: 3)
            if let r = result {
                if r == 0 {
                    DkKeyStore.shared.decrementOffline()
                    offlineLeft = DkKeyStore.shared.offlineLeft
                    return (true, "蓝牙指令已执行（剩余离线次数 \(offlineLeft)）")
                }
                if r == 104 { continue }
                return (false, "车端拒绝 code=\(r)" + (r == 4 ? "（钥匙已过期）" : (r == 7 ? "（钥匙在黑名单）" : "")))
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
        await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
            rkeWaiter = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard let self, self.rkeWaiter != nil else { return }
                self.rkeWaiter = nil
                cont.resume(returning: nil)
            }
        }
    }

    // MARK: - 日志

    private func appendLog(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logText = String((logText + "\n\(f.string(from: Date())) \(text)").suffix(6000))
    }

    func clearLog() { logText = "" }
}
