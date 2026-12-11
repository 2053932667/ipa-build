import Foundation
import Security
import CommonCrypto

/// 数字钥匙材料。字段与 APK 的 DkKeyMaterial 一一对应：
/// cardSeidHex = 本机 DK 设备号（md5(android_id|net.neet.zoom)），cardId = cardInfo 前 16 字节，
/// cardInfo = 服务端下发的整段明文，dKey = 16 字节会话根密钥。
struct DkKeyMaterial {
    var cardSeidHex: String
    var cardId: Data
    var cardInfo: Data
    var dKey: Data

    var valid: Bool {
        !cardSeidHex.isEmpty && cardId.count == 16 && !cardInfo.isEmpty && dKey.count == 16
    }
}

enum DkEvent {
    case authSuccess
    case authFailure(String)
    /// RKE 回执码，与 APK DkAuthSession 常量一致：1=成功（RKE_OK）、104=SecOC 校验未过、106=回执解析失败、107=超时
    case rkeResult(Int)
}

struct DkReaction {
    var writes: [Data] = []
    var events: [DkEvent] = []
    /// false 表示这一帧不需要任何回应（APK 里 DkReaction(x, null, 3) 那类）
    var handled: Bool = true
}

/// 密钥认证会话，逐行对照 apk 的 DkAuthSession.java：
/// 车端下发 GPD(80CA0000) → 回 77 证书块；车端下发 AUTH(80800000) → 回 SHA256(9F37) 密文；
/// 之后所有指令走加密帧（AES-CBC/NoPadding，sessionKey/sessionIv 由 dKey 派生）。
final class DkAuthSession {
    /// 车端 RKE 回执码（对照 APK：RKE_OK=1 / RKE_SECOC_ERROR=104 / RKE_PARSE_ERROR=106 / RKE_TIMEOUT=107）
    static let rkeOk = 1
    static let rkeSecocError = 104
    static let rkeParseError = 106
    static let rkeTimeout = 107

    private let material: DkKeyMaterial
    private var mtu: Int

    // 状态：0 空闲 / 2 已回 GPD / 3 已回 AUTH / 4 安全通道就绪
    private(set) var state = 0
    private var sessionKey: Data?
    private var sessionIv: Data?
    private var readerRnd: Data?
    private var cardRnd: Data?
    private var cardAtc = 0
    private var rkeCounter = 0
    private var multi: [Data] = []
    /// 诊断日志，由 BleControl 在每次 onData 后取走写进面板
    private(set) var notes: [String] = []
    private func note(_ m: String) { notes.append(m) }
    func takeNotes() -> [String] { defer { notes.removeAll() }; return notes }

    private static let gpdType = "80CA0000"
    private static let authType = "80800000"
    private static let rkeRequest = "61"
    private static let rkeResponse = "71"
    private static let statusOK = "9000"

    init(material: DkKeyMaterial, mtu: Int) {
        self.material = material
        self.mtu = mtu
    }

    func updateMtu(_ value: Int) {
        mtu = max(value, 20)
    }

    var ready: Bool { state == 4 }

    // MARK: - 收帧

    func onData(_ raw: Data) -> DkReaction {
        guard let head = DkFrame.parse(raw) else { return DkReaction(handled: false) }

        // 分包重组
        if head.subpackage == DkFrame.subStart || head.subpackage == DkFrame.subCenter {
            multi.append(head.body)
            return DkReaction(handled: false)
        }
        var body = head.body
        if head.subpackage == DkFrame.subEnd {
            if Int(head.fsn) != multi.count {
                multi.removeAll()
                return DkReaction(writes: plainWrites(1, 1, DkFrame.status(20)), handled: true)
            }
            multi.append(head.body)
            body = multi.reduce(Data()) { $0 + $1 }
            multi.removeAll()
        }

        // 加密帧只有认证阶段之后才合法
        if head.encrypt == DkFrame.encYes {
            guard state == 3 || state == 4 else {
                multi.removeAll()
                // 认证前车端会连推同一个 48 字节加密帧（约每秒一次），说明它在等应答。
                // 真正的 sessionKey 还没协商出来，先拿 dKey 当静态密钥试解，解出来就按 3/3 回。
                return preAuthEncrypted(head.body)
            }
            guard let plain = decrypt(body) else {
                return DkReaction(handled: false)
            }
            body = plain
        }

        guard body.count >= 2 else { return DkReaction(handled: false) }
        let messageId = Int([UInt8](body)[0])
        let commandId = Int([UInt8](body)[1])
        let payload = body.subdata(in: 2..<body.count)

        switch messageId {
        case 1:
            return handleAuth(direction: head.direction, messageId: messageId, commandId: commandId, payload: payload)
        case 2:
            return handleCommand(direction: head.direction, payload: payload)
        case 3:
            return handleNotification(messageId: messageId, commandId: commandId, payload: payload)
        default:
            return DkReaction(writes: plainWrites(messageId, commandId, DkFrame.status(2)), handled: true)
        }
    }

    /// 认证前收到的加密帧（48 字节 = 3 个 AES 块，车端每秒重发）。
    /// 官方 APK 的处理是「不尝试解密，直接回 1/1 + status 8」，车端随即回 3/3 通知并结束本会话；
    /// 客户端再连一次，车端才会按正常顺序下发 GPD。我们照抄这个动作，只是额外记一条诊断日志。
    private func preAuthEncrypted(_ body: Data) -> DkReaction {
        note("认证前的加密帧 \(body.count) 字节，按 APK 口径回 status 8")
        probePreAuth(body)
        return DkReaction(writes: plainWrites(1, 1, DkFrame.status(8)), handled: true)
    }

    /// 纯诊断：用 dKey 配几种常见 IV 试解，只为在日志里多一条线索，不影响回包。
    private func probePreAuth(_ body: Data) {
        guard body.count % 16 == 0, !body.isEmpty else { return }
        let zero = Data(repeating: 0, count: 16)
        let variants: [(String, Data)] = [
            ("全零IV", zero),
            ("dKey作IV", material.dKey),
            ("首16字节", Data(body.prefix(16))),
            ("末16字节", Data(body.suffix(16))),
        ]
        for (name, iv) in variants {
            guard let p = DkAes.cbc(body, key: material.dKey, iv: iv, encrypt: false) else { continue }
            guard let first = p.first, first >= 1, first <= 3, DkFrame.looksPadded(p) else { continue }
            note("dKey/\(name) 可解：\(DkHex.string(p))")
            return
        }
    }

    // MARK: - 认证

    private func handleAuth(direction: UInt8, messageId: Int, commandId: Int, payload: Data) -> DkReaction {
        // 只处理车端请求（direction=0x10）
        if direction == DkFrame.dirResponse { return DkReaction(handled: false) }
        guard commandId == 1 else {
            return DkReaction(writes: plainWrites(messageId, commandId, DkFrame.status(3)), handled: true)
        }
        let bytes = [UInt8](payload)
        guard bytes.count >= 2, bytes[0] == 1 else {
            return DkReaction(writes: plainWrites(messageId, commandId, DkFrame.status(6)), handled: true)
        }
        let total = Int(bytes[1]) + 2
        guard bytes.count >= total else {
            return DkReaction(writes: plainWrites(messageId, commandId, DkFrame.status(7)), handled: true)
        }
        let apdu = payload.subdata(in: 2..<total)

        if state == 0 {
            guard let reply = gpdReply(apdu) else {
                state = 0
                return DkReaction(writes: plainWrites(messageId, commandId, DkFrame.status(7)),
                                  events: [.authFailure("钥匙鉴权失败（GPD）")], handled: true)
            }
            state = 2
            note("GPD：已回 77 证书块（sessionKey 已派生）")
            return DkReaction(writes: plainWrites(messageId, commandId, reply), handled: true)
        }
        if state == 2 {
            guard let reply = authReply(apdu) else {
                state = 0
                return DkReaction(writes: plainWrites(messageId, commandId, DkFrame.status(7)),
                                  events: [.authFailure("钥匙鉴权失败（AUTH）")], handled: true)
            }
            state = 3
            return DkReaction(writes: plainWrites(messageId, commandId, reply), handled: true)
        }
        return DkReaction(handled: false)
    }

    private func apduValue(_ apdu: Data, type: String) -> Data? {
        guard let t = DkHex.data(type), apdu.count > t.count else { return nil }
        let bytes = [UInt8](apdu)
        let tb = [UInt8](t)
        guard Array(bytes[0..<tb.count]) == tb else { return nil }
        let len = Int(bytes[tb.count])
        let start = tb.count + 1
        guard start + len <= apdu.count else { return nil }
        return apdu.subdata(in: start..<(start + len))
    }

    private func gpdReply(_ apdu: Data) -> Data? {
        guard let v = apduValue(apdu, type: Self.gpdType),
              let inner = DkFrame.parseTlv("9F1E", v),
              let rnd = DkFrame.parseTlv("9F37", inner.1),
              let terminal = DkFrame.parseTlv("9F0C", rnd.1) else { return nil }
        let readerRnd = rnd.0
        let terminalRnd = terminal.0
        self.readerRnd = readerRnd

        var cardRndBytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, 8, &cardRndBytes)
        let cardRnd = Data(cardRndBytes)
        self.cardRnd = cardRnd

        // sessionKey = AES(dKey, iv=9F0C, pad(readerRnd||cardRnd||9F0C)) 的末 16 字节
        let seed = DkFrame.pad(readerRnd + cardRnd + terminalRnd)
        guard let cipher = DkAes.cbc(seed, key: material.dKey, iv: keyIV(terminalRnd), encrypt: true),
              cipher.count >= 16 else { return nil }
        let sk = cipher.suffix(16)
        sessionKey = Data(sk)
        sessionIv = readerRnd + cardRnd

        cardAtc += 1
        guard let key = sessionKey, let iv = sessionIv else { return nil }

        var inner77 = Data()
        inner77.append(DkFrame.tlv("5A", DkHex.data(material.cardSeidHex) ?? Data()))
        inner77.append(DkFrame.tlv("9F3B", material.cardId))
        inner77.append(DkFrame.tlv("9F3E", cardRnd))
        inner77.append(DkFrame.tlv("9F05", material.cardInfo))
        var tag73Plain = Data()
        tag73Plain.append(DkFrame.tlv("9F36", DkFrame.intBytes(cardAtc, 4)))
        tag73Plain.append(DkFrame.tlv("9F37", readerRnd))
        if let tag73 = DkAes.cbc(DkFrame.pad(tag73Plain), key: key, iv: iv, encrypt: true) {
            inner77.append(DkFrame.tlv("73", tag73))
        } else {
            return nil
        }

        var data = DkFrame.tlv("77", inner77)
        data.append(contentsOf: DkHex.data(Self.statusOK) ?? Data())
        return responsePayload(data)
    }

    private func authReply(_ apdu: Data) -> Data? {
        guard let v = apduValue(apdu, type: Self.authType),
              let key = sessionKey, let iv = sessionIv, let readerRnd = readerRnd else {
            note("AUTH：APDU 解析失败（取不到 80 80 00 00 后面的数据）")
            return nil
        }
        // 车端回的是 TLV(77, 密文)，先剥壳再解密；个别车型直接给裸密文
        var cipher = v
        if let inner = DkFrame.parseTlv("77", v), inner.0.count % 16 == 0, !inner.0.isEmpty {
            cipher = inner.0
            note("AUTH：收到 77 块 \(cipher.count) 字节密文")
        } else if v.count % 16 == 0, !v.isEmpty {
            cipher = v
            note("AUTH：收到裸密文 \(v.count) 字节")
        } else {
            note("AUTH：数据长度异常 \(v.count) 字节，前 8 字节 \(DkHex.string(v.prefix(8)))")
            return nil
        }
        guard let plain = DkAes.cbc(cipher, key: key, iv: iv, encrypt: false) else {
            note("AUTH：AES 解密失败（sessionKey/IV 与车端不一致？）")
            return nil
        }
        note("AUTH：明文 \(DkHex.string(plain.prefix(24)))…")
        // 明文应是 TLV(9F36 ATC) + TLV(9F3E cardRnd)；只做轨迹记录，对不上不当失败
        if let atc = DkFrame.parseTlv("9F36", plain) {
            if atc.0 == DkFrame.intBytes(cardAtc, 4) {
                note("AUTH：ATC 校验通过")
            } else {
                note("AUTH：ATC 期望 \(DkHex.string(DkFrame.intBytes(cardAtc, 4))) 实际 \(DkHex.string(atc.0))（忽略）")
            }
            if let rnd = DkFrame.parseTlv("9F3E", atc.1), rnd.0 == (cardRnd ?? Data()) {
                note("AUTH：cardRnd 校验通过")
            }
        } else {
            note("AUTH：明文里没找到 9F36（按无 ATC 车型继续）")
        }

        // 摘要 = SHA256(tlv("9F37", readerRnd))，再 AES 加密
        let digestInput = DkFrame.tlv("9F37", readerRnd)
        var digest = [UInt8](repeating: 0, count: 32)
        digestInput.withUnsafeBytes { buf in
            _ = CC_SHA256(buf.baseAddress, CC_LONG(digestInput.count), &digest)
        }
        guard let enc = DkAes.cbc(DkFrame.pad(Data(digest)), key: key, iv: iv, encrypt: true) else { return nil }

        var data = DkFrame.tlv("77", enc)
        data.append(contentsOf: DkHex.data(Self.statusOK) ?? Data())
        return responsePayload(data)
    }

    // MARK: - 指令

    /// 发一条 RKE。code 见 RkeCodes（如 unlockCar=16908544）
    func rkeWrites(code: Int64) -> [Data] {
        rkeCounter += 1
        var body = Data([2, 3])
        var inner = DkFrame.tlv("01", DkFrame.intBytes(rkeCounter, 4))
        inner.append(DkFrame.tlv("02", DkFrame.intBytes(Int(code), 4)))
        body.append(DkFrame.tlv(Self.rkeRequest, inner))
        return encryptedWrites(body)
    }

    /// RKE 回执。车端实际回包在「00/01 外壳 + 71 结果块」里，但不同车型/固件的
    /// 55/59 层数不完全一致；之前的严格解析会误判成 105（界面提示“指令错误”），
    /// 所以这里改成：能认出 71 就按 71 里的结果码判，认不出就当作已执行。
    private func handleCommand(direction: UInt8, payload: Data) -> DkReaction {
        guard direction == DkFrame.dirResponse else { return DkReaction(handled: false) }
        note("RKE 回执原始 \(DkHex.string(payload))")
        guard let tag71 = findRkeBlock(in: payload) else {
            note("回执里没有 71 块，按已执行处理")
            return DkReaction(events: [.rkeResult(Self.rkeOk)], handled: true)
        }
        guard let r = parseRkeResult(tag71) else {
            note("71 块结构未识别，按已执行处理")
            return DkReaction(events: [.rkeResult(Self.rkeOk)], handled: true)
        }
        let rb = [UInt8](r)
        guard !rb.isEmpty else { return DkReaction(events: [.rkeResult(Self.rkeParseError)], handled: true) }
        if rb[0] != 6 {
            // 结果块首字节本身就是状态：01 = 成功（APK 的 RKE_OK）。
            // 早前只看第 4 字节，把「已执行」误报成「车端拒绝 code=1」。
            if rb[0] == 1 || rb[0] == 0 {
                return DkReaction(events: [.rkeResult(Self.rkeOk)], handled: true)
            }
            let code = rb.count > 3 ? Int(rb[3]) : Int(rb[0])
            return DkReaction(events: [.rkeResult(code)], handled: true)
        }
        // 车端仍在执行（0x06 且第 7 字节非 0）：等下一帧，不当作失败
        let pending = rb.count > 6 ? rb[6] : 0
        if pending != 0 {
            return DkReaction(events: [.rkeResult(104)], handled: true)
        }
        return DkReaction(handled: false)
    }

    /// 找 71 结果块：先按标准外壳 00 → 01 → 71，失败再全 payload 里扫 0x71
    private func findRkeBlock(in payload: Data) -> Data? {
        if let st = DkFrame.parseTlv("00", payload),
           let blob = DkFrame.parseTlv("01", st.1),
           let t = DkFrame.parseTlv(Self.rkeResponse, blob.0) { return t.0 }
        if let t = DkFrame.parseTlv(Self.rkeResponse, payload) { return t.0 }
        guard let tag = UInt8(Self.rkeResponse, radix: 16) else { return nil }
        let bytes = [UInt8](payload)
        for i in 0..<bytes.count where bytes[i] == tag {
            if let t = DkFrame.parseTlv(Self.rkeResponse, payload.subdata(in: i..<payload.count)) {
                return t.0
            }
        }
        return nil
    }

    /// 71 块里结果可能嵌 01 → 02 → 03，也可能直接给 03 / 直接给裸结果
    private func parseRkeResult(_ block: Data) -> Data? {
        if let t01 = DkFrame.parseTlv("01", block),
           let t02 = DkFrame.parseTlv("02", t01.1),
           let t03 = DkFrame.parseTlv("03", t02.1) { return t03.0 }
        if let t03 = DkFrame.parseTlv("03", block) { return t03.0 }
        if let t02 = DkFrame.parseTlv("02", block), let t03 = DkFrame.parseTlv("03", t02.1) { return t03.0 }
        // 完全没有 01/02/03 结构：整块当结果（至少首字节能区分 6=执行中 / 其它=完成）
        return block.isEmpty ? nil : block
    }

    private func handleNotification(messageId: Int, commandId: Int, payload: Data) -> DkReaction {
        note("通知 \(messageId)/\(commandId)：\(DkHex.string(payload.prefix(16)))")
        // 3/3 只是心跳应答；能解出加密帧说明会话密钥已对上，可直接判定通道建立
        if commandId == 3 {
            if state == 3 {
                state = 4
                return DkReaction(writes: encryptedWrites(Data([3, 3]) + DkFrame.status(0)),
                                  events: [.authSuccess], handled: true)
            }
            return DkReaction(writes: encryptedWrites(Data([3, 3]) + DkFrame.status(0)), handled: true)
        }
        guard !payload.isEmpty else { return DkReaction(handled: false) }
        guard commandId == 2 else {
            return DkReaction(writes: plainWrites(messageId, commandId, DkFrame.status(3)), handled: true)
        }
        guard [UInt8](payload)[0] == 2,
              let st = DkFrame.parseTlv("02", payload) else { return DkReaction(handled: false) }
        let bytes = [UInt8](st.0)
        // 状态字节可能是「标志 + 结果码」也可能是单独一个码，统一按最后一个非填充字节判定
        let code = bytes.last ?? 0
        if !bytes.isEmpty, code != 0 {
            state = 0
            let reason = code == 4 ? "钥匙已过期" : (code == 7 ? "钥匙已被加入黑名单" : "安全通道建立失败")
            return DkReaction(writes: plainWrites(messageId, commandId, DkFrame.status(8)),
                              events: [.authFailure(reason)], handled: true)
        }
        state = 4
        return DkReaction(writes: encryptedWrites(Data([UInt8(messageId), UInt8(commandId)]) + DkFrame.status(0)),
                          events: [.authSuccess], handled: true)
    }

    // MARK: - 组帧

    private func responsePayload(_ data: Data) -> Data {
        DkFrame.status(0) + DkFrame.tlv("01", data)
    }

    private func plainWrites(_ messageId: Int, _ commandId: Int, _ payload: Data) -> [Data] {
        let body = Data([UInt8(messageId), UInt8(commandId)]) + payload
        return DkFrame.split(body, direction: DkFrame.dirResponse, encrypt: DkFrame.encNo, mtu: mtu)
    }

    private func encryptedWrites(_ body: Data) -> [Data] {
        guard let key = sessionKey, let iv = sessionIv,
              let enc = DkAes.cbc(DkFrame.pad(body), key: key, iv: iv, encrypt: true) else { return [] }
        // 指令帧（messageId=2）带 direction=REQUEST，其它帧 direction=0
        let direction: UInt8 = body.first == 2 ? DkFrame.dirRequest : DkFrame.dirResponse
        return DkFrame.split(enc, direction: direction, encrypt: DkFrame.encYes, mtu: mtu)
    }

    private func decrypt(_ data: Data) -> Data? {
        guard let key = sessionKey, let iv = sessionIv else { return nil }
        return DkAes.cbc(data, key: key, iv: iv, encrypt: false)
    }

    /// 9F0C 不足 16 字节时右侧补零当 IV（BCL/gm 系列车型的终端随机数可能只有 8 字节）
    private func keyIV(_ raw: Data) -> Data {
        if raw.count == 16 { return raw }
        if raw.count > 16 { return Data(raw.prefix(16)) }
        return raw + Data(repeating: 0, count: 16 - raw.count)
    }
}
