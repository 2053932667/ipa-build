import Foundation
import CoreBluetooth

/// 车端 BLE 通道。UUID/时序来自 apk 的 BleKeyLink：
/// service 0000FFF5 / write 0000FFFD / notify 0000FFFE，帧间隔 100ms。
/// iOS 硬约束：拿不到外设 MAC，只能按 service 广播发现 + CBPeripheral.identifier 记忆。
final class BleKeyLink: NSObject {

    static let serviceUUID = CBUUID(string: "0000FFF5-0000-1000-8000-00805F9B34FB")
    static let writeUUID = CBUUID(string: "0000FFFD-0000-1000-8000-00805F9B34FB")
    static let notifyUUID = CBUUID(string: "0000FFFE-0000-1000-8000-00805F9B34FB")

    /// APK: MTU_REQUEST=503 / WRITE_GAP_MS=100
    static let writeGap: TimeInterval = 0.1
    static let connectTimeout: TimeInterval = 20

    struct Peer: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    enum LinkState: Equatable {
        case poweredOff
        case unauthorized
        case idle
        case scanning
        case connecting(String)
        case connected
        case failed(String)

        var text: String {
            switch self {
            case .poweredOff: return "手机蓝牙未开启"
            case .unauthorized: return "未授权蓝牙：到 设置 › ZoomFuel 打开蓝牙"
            case .idle: return "未连接"
            case .scanning: return "正在搜索附近车辆…"
            case .connecting(let n): return "正在连接 \(n)…"
            case .connected: return "已连接（等待钥匙认证）"
            case .failed(let m): return "连接失败：\(m)"
            }
        }
    }

    var onState: ((LinkState) -> Void)?
    var onPeers: (([Peer]) -> Void)?
    var onFrame: ((Data) -> Void)?
    var onLog: ((String) -> Void)?
    var onDisconnect: (() -> Void)?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withResponse
    private var queue: [Data] = []
    private var writing = false
    private var peers: [UUID: Peer] = [:]
    private var connectTimer: Timer?
    private var pendingScan = false
    private var pendingConnectID: UUID?
    private(set) var state: LinkState = .idle

    var maxWriteLength: Int {
        guard let p = peripheral, writeChar != nil else { return 20 }
        return max(20, p.maximumWriteValueLength(for: writeType == .withResponse ? .withResponse : .withoutResponse))
    }

    var isConnected: Bool {
        peripheral?.state == .connected && writeChar != nil
    }

    // MARK: - 生命周期

    func start() {
        guard central == nil else { return }
        // 带恢复标识：App 被系统回收后重启时，CoreBluetooth 会把已连接的车辆还回来，
        // 配合 Info.plist 的 bluetooth-central 后台模式，退到后台/锁屏也不会立刻断链。
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "com.zoomfuel.ble.central",
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
    }

    func scan(allowDuplicates: Bool = true) {
        start()
        guard let central else { return }
        switch central.state {
        case .poweredOn:
            break
        case .unknown, .resetting:
            // 冷启动那一瞬间蓝牙栈还没就绪（state 是 unknown），
            // 旧代码在这里直接报「蓝牙不可用」，清后台重开就再也起不来
            pendingScan = true
            log("等待蓝牙就绪…")
            return
        case .poweredOff:
            emit(.failed("蓝牙不可用，请先在系统设置里打开蓝牙"))
            return
        case .unauthorized:
            emit(.unauthorized)
            return
        default:
            emit(.failed("蓝牙不可用"))
            return
        }
        pendingScan = false
        peers.removeAll()
        onPeers?([])
        // 允许重复上报：车端握手窗口很短，靠持续上报才能第一时间抓到它重新广播
        central.scanForPeripherals(withServices: [Self.serviceUUID],
                                  options: [CBCentralManagerScanOptionAllowDuplicatesKey: allowDuplicates])
        emit(.scanning)
    }

    func stopScan() {
        central?.stopScan()
    }

    func connect(_ id: UUID) {
        start()
        guard let central else { return }
        switch central.state {
        case .poweredOn:
            break
        case .unknown, .resetting:
            pendingConnectID = id
            log("等待蓝牙就绪…")
            return
        case .poweredOff:
            emit(.failed("蓝牙不可用，请先在系统设置里打开蓝牙"))
            return
        case .unauthorized:
            emit(.unauthorized)
            return
        default:
            emit(.failed("蓝牙不可用"))
            return
        }
        pendingConnectID = nil
        guard let target = central.retrievePeripherals(withIdentifiers: [id]).first else {
            // 系统缓存里没有这台车（换机、清空过蓝牙、或上次连接被强杀后句柄失效）：
            // 不要停在这里报错，直接转成扫描，扫到再连
            log("记忆的设备句柄已失效，改为重新扫描")
            scan()
            return
        }
        stopScan()
        peripheral?.delegate = nil
        peripheral = target
        target.delegate = self
        emit(.connecting(target.name ?? "车辆"))
        // 不带额外选项，回连完全由我们自己控（断线 0.3s 内重连，不靠系统兜底）
        central.connect(target, options: nil)
        connectTimer?.invalidate()
        connectTimer = Timer.scheduledTimer(withTimeInterval: Self.connectTimeout, repeats: false) { [weak self] _ in
            guard let self, self.peripheral?.state != .connected else { return }
            self.emit(.failed("连接超时（20s）"))
            self.central?.cancelPeripheralConnection(target)
        }
    }

    /// 把 CoreBluetooth 彻底重建一次。
    /// 用户从后台划掉 App 后，旧进程的连接句柄可能还挂在系统里（车端也还认为连着），
    /// 这时继续用同一个 CBCentralManager 扫不到、连不上，只能整块重建。
    func hardReset() {
        stopScan()
        connectTimer?.invalidate()
        connectTimer = nil
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        central?.delegate = nil
        peripheral?.delegate = nil
        central = nil
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        queue.removeAll()
        writing = false
        peers.removeAll()
        pendingScan = false
        pendingConnectID = nil
        onPeers?([])
        emit(.idle)
        log("蓝牙栈已重建")
    }

    func disconnect() {
        connectTimer?.invalidate()
        connectTimer = nil
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral?.delegate = nil
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        queue.removeAll()
        writing = false
        emit(.idle)
    }

    // MARK: - 发送

    func write(_ frames: [Data]) {
        guard isConnected else {
            log("未连接，丢弃 \(frames.count) 帧")
            return
        }
        queue.append(contentsOf: frames)
        pump()
    }

    private func pump() {
        guard !writing, let p = peripheral, let c = writeChar else { return }
        guard !queue.isEmpty else { return }
        writing = true
        let frame = queue.removeFirst()
        log("→ \(DkHex.string(frame))")
        p.writeValue(frame, for: c, type: writeType)
        // withoutResponse 不会回调 didWriteValueFor，必须自己按 100ms 间隔推进队列
        if writeType == .withoutResponse {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.writeGap) { [weak self] in
                self?.resumeIfNeeded()
            }
        }
    }

    private func resumeIfNeeded() {
        writing = false
        if queue.isEmpty { return }
        // APK WRITE_GAP_MS=100
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.writeGap) { [weak self] in
            self?.pump()
        }
    }

    private func emit(_ s: LinkState) {
        state = s
        onState?(s)
    }

    private func log(_ text: String) {
        onLog?(text)
    }
}

extension BleKeyLink: CBCentralManagerDelegate {
    /// 系统把上一次会话还回来：把外设与写/通知特征恢复，别再从零扫描
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let list = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let p = list.first else { return }
        peripheral = p
        p.delegate = self
        writeChar = p.services?.flatMap { $0.characteristics ?? [] }
            .first { $0.uuid == Self.writeUUID }
        notifyChar = p.services?.flatMap { $0.characteristics ?? [] }
            .first { $0.uuid == Self.notifyUUID }
        if p.state == .connected {
            log("系统恢复了上次连接：\(p.name ?? "车辆")")
            if writeChar == nil { p.discoverServices([Self.serviceUUID]) }
            else { emit(.connected) }
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            // 冷启动时旧的那次 scan/connect 请求被挂起了，这里补执行
            if let id = pendingConnectID {
                pendingConnectID = nil
                log("蓝牙就绪，继续连接记忆车辆")
                connect(id)
                return
            }
            if pendingScan {
                log("蓝牙就绪，开始扫描")
                scan()
                return
            }
        }
        switch central.state {
        case .poweredOn: emit(.idle)
        case .poweredOff: emit(.poweredOff)
        case .unauthorized: emit(.unauthorized)
        case .unsupported: emit(.failed("此设备不支持蓝牙低功耗"))
        default: emit(.idle)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? "未命名设备"
        let peer = Peer(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        peers[peer.id] = peer
        onPeers?(Array(peers.values).sorted { $0.rssi > $1.rssi })
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectTimer?.invalidate()
        connectTimer = nil
        log("已连上 \(peripheral.name ?? "车辆")，开始发现服务")
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        emit(.failed(error?.localizedDescription ?? "连接失败"))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        writeChar = nil
        notifyChar = nil
        queue.removeAll()
        writing = false
        emit(.idle)
        onDisconnect?()
    }
}

extension BleKeyLink: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            emit(.failed("车端没有 FFF5 服务"))
            return
        }
        peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            if c.uuid == Self.writeUUID {
                writeChar = c
                writeType = c.properties.contains(.write) ? .withResponse : .withoutResponse
            } else if c.uuid == Self.notifyUUID {
                notifyChar = c
            }
        }
        guard let notify = notifyChar else {
            emit(.failed("车端没有 FFFE 通知特征"))
            return
        }
        peripheral.setNotifyValue(true, for: notify)
        log("已订阅 FFFE 通知，MTU 可用写长 \(maxWriteLength) 字节")
        emit(.connected)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            emit(.failed("订阅通知失败：\(error.localizedDescription)"))
        } else {
            log("通知已开通")
            emit(.connected)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        log("← \(DkHex.string(data))")
        onFrame?(data)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { log("写入失败：\(error.localizedDescription)") }
        resumeIfNeeded()
    }

    /// withoutResponse 写满后系统会回调这里，接着推下一帧
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        resumeIfNeeded()
    }
}
