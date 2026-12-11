import SwiftUI

/// 全部车控。布局按 APK 的 `ControlAllScreen` 原样复刻：
/// 顶部车辆概览 → 车门 → 车窗 → 遮阳帘 → 尾门 → 寻车 →（折叠）更多指令。
struct ControlAllView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var ble = BleControl.shared
    @Environment(\.dismiss) private var dismiss
    var asTab: Bool = false
    @State private var editing: ControlCommand?
    @State private var showMore = false
    @State private var channel: Channel = .cloud

    /// 两个控车通道：云端（任何时候都能用）与蓝牙近场（连上并认证后可用）
    enum Channel: String, CaseIterable, Identifiable {
        case cloud = "云端控车"
        case bluetooth = "蓝牙控车"
        var id: String { rawValue }
        var icon: String { self == .cloud ? "icloud" : "dot.radiowaves.left.and.right" }
        var short: String { self == .cloud ? "云端" : "蓝牙" }
    }

    init(asTab: Bool = false) {
        self.asTab = asTab
    }

    private var v: VehicleSnapshot? { state.vehicle }

    var body: some View {
        if asTab {
            content
                .sheet(item: $editing) { CommandParamsSheet(command: $0).environmentObject(state) }
        } else {
            NavigationStack {
                content
                    .navigationTitle("全部车控")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { dismiss() }.foregroundStyle(Theme.accent)
                        }
                    }
                    .sheet(item: $editing) { CommandParamsSheet(command: $0).environmentObject(state) }
            }
        }
    }

    // MARK: - 页面

    private var content: some View {
        ScrollView {
            VStack(spacing: 12) {
                if asTab { titleRow }
                channelSwitch
                if channel == .cloud {
                    overview
                    lockCard
                    windowCard
                    shadeTrunkSection
                    findCard
                    moreCard
                } else {
                    BlePanel().environmentObject(state)
                    bleQuickCard
                }
                Spacer(minLength: asTab ? 96 : 24)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .screenBackground()
        .animation(.easeOut(duration: 0.2), value: channel)
    }

    private var titleRow: some View {
        HStack {
            Text("全部车控").font(Theme.title(24)).foregroundStyle(Theme.text)
            Spacer()
            Text(channel == .cloud ? "云端直连" : (ble.ready ? "近场已认证" : "近场未认证"))
                .font(Theme.caption(11))
                .foregroundStyle(ble.ready && channel == .bluetooth ? Theme.energy : Theme.textTertiary)
        }
        .padding(.bottom, 2)
    }

    /// 两个通道页签：云端 / 蓝牙
    private var channelSwitch: some View {
        HStack(spacing: 4) {
            ForEach(Channel.allCases) { c in
                Button {
                    channel = c
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: c.icon)
                            .font(.system(size: 13, weight: .semibold))
                        Text(c.short).font(Theme.headline(14))
                        if c == .bluetooth {
                            Circle()
                                .fill(ble.ready ? Theme.energy
                                      : (ble.isConnected ? Theme.warn : Theme.textTertiary))
                                .frame(width: 6, height: 6)
                        }
                    }
                    .foregroundStyle(channel == c ? Theme.text : Theme.textTertiary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(channel == c ? Theme.cardHi : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Theme.stroke, lineWidth: 0.8)
                )
        )
    }

    // MARK: - 蓝牙页：近场快捷控车

    private struct BleAction: Identifiable {
        let id = UUID()
        let title: String
        let icon: String
        let code: String
        var highlight: Bool = false
    }

    private var bleActions: [BleAction] {
        let locked = v?.doorsLocked
        return [
            BleAction(title: locked == true ? "解锁" : "锁车",
                      icon: locked == true ? "lock.open.fill" : "lock.fill",
                      code: locked == true ? "unlockCar" : "lockCar",
                      highlight: true),
            BleAction(title: "开尾门", icon: "car.rear", code: "openTrunk"),
            BleAction(title: "关尾门", icon: "car.rear.fill", code: "closeTrunk"),
            BleAction(title: "关窗", icon: "arrow.up.to.line", code: "raiseWindow"),
            BleAction(title: "降窗", icon: "arrow.down.to.line", code: "downWindow"),
            BleAction(title: "寻车", icon: "light.beacon.max", code: "searchCar"),
        ]
    }

    private var bleQuickCard: some View {
        ZoomCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("近场快控").font(Theme.headline(15)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(ble.ready ? "已认证 · 无需网络" : "连上并认证后可用")
                        .font(Theme.caption(11))
                        .foregroundStyle(ble.ready ? Theme.energy : Theme.textTertiary)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8),
                                    GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(bleActions) { a in
                        Button {
                            Task { await state.blePerform(a.code, label: a.title) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: a.icon)
                                    .font(.system(size: 15, weight: .semibold))
                                Text(a.title).font(Theme.body(15))
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(a.highlight ? Theme.accent : Theme.text)
                            .padding(.horizontal, 14)
                            .frame(height: 52)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(a.highlight ? Theme.accent.opacity(0.12) : Theme.cardHi)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!ble.ready || ble.busy)
                        .opacity(ble.ready ? 1 : 0.5)
                    }
                }
                Text("蓝牙控车不受车机休眠影响，车门解闭锁、尾门、车窗、寻车都走这条通道；发出后下方会立刻给出回执提示，车况也会自动补拉几次。")
                    .font(Theme.caption(10))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 概览

    private var overview: some View {
        ZoomCard(padding: 14) {
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(issueCount > 0 ? Theme.warn : Theme.energy)
                        .frame(width: 7, height: 7)
                    Text(issueCount > 0 ? "\(issueCount) 项需要注意" : "一切正常")
                        .font(Theme.headline(16))
                        .foregroundStyle(issueCount > 0 ? Theme.warn : Theme.text)
                    Spacer()
                    Text(syncText)
                        .font(Theme.caption(10))
                        .foregroundStyle(Theme.textTertiary)
                }
                HStack(alignment: .center, spacing: 12) {
                    Image(state.paint.asset)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 96)
                        .opacity(0.85)
                    VStack(spacing: 0) {
                        statusRow("车门", lockText, ok: v?.doorsLocked == true,
                                  unknown: v?.doorsLocked == nil)
                        statusRow("车窗", (v?.windowOpen ?? false) ? "开着" : "全关",
                                  ok: !(v?.windowOpen ?? false))
                        statusRow("遮阳帘", (v?.sunshadeOpen ?? false) ? "打开" : "关闭",
                                  ok: !(v?.sunshadeOpen ?? false))
                        statusRow("尾门", (v?.trunkOpen ?? false) ? "打开" : "关闭",
                                  ok: !(v?.trunkOpen ?? false))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var lockText: String {
        guard let locked = v?.doorsLocked else { return "未上报" }
        return locked ? "已锁" : "未锁"
    }

    private func statusRow(_ title: String, _ value: String,
                           ok: Bool, unknown: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(title).font(Theme.body(14)).foregroundStyle(Theme.textSecondary)
            Spacer()
            Circle()
                .fill(unknown ? Theme.textTertiary : (ok ? Theme.energy : Theme.warn))
                .frame(width: 6, height: 6)
            Text(value).font(Theme.body(14)).foregroundStyle(Theme.text)
        }
        .padding(.vertical, 6)
    }

    private var syncText: String {
        guard let d = state.lastSync else { return "未同步" }
        return "同步于 " + d.formatted(date: .omitted, time: .shortened)
    }

    private var issueCount: Int {
        guard let v else { return 0 }
        var n = 0
        if v.doorsLocked == false { n += 1 }
        if v.doorOpen == true { n += 1 }
        if v.windowOpen { n += 1 }
        if v.trunkOpen { n += 1 }
        if v.sunshadeOpen { n += 1 }
        return n
    }

    // MARK: - 车门

    private var lockCard: some View {
        let locked = v?.doorsLocked
        let busy = state.isRunning("UnLockDoor") || state.isRunning("LockDoor")
        // 一个按钮搞定解闭锁：已锁时显示「解锁」，未锁时显示「锁车」
        let willUnlock = (locked != false)
        return card(title: "车门",
                    status: lockText,
                    statusTint: locked == true ? Theme.energy
                              : (locked == false ? Theme.warn : Theme.textTertiary),
                    subtitle: locked == true ? "已锁车 · 点一下就解锁"
                            : (locked == false ? "未锁车 · 点一下就上锁" : "锁车状态未上报，按上次结果判断")) {
            SpinnerButton(title: willUnlock ? "解锁车门" : "锁车",
                          tint: willUnlock ? Theme.text : Theme.accent,
                          filled: !willUnlock,
                          busy: busy,
                          enabled: busy || !state.controlBusy,
                          height: 52) {
                Task { await state.perform(willUnlock ? "UnLockDoor" : "LockDoor") }
            }
        }
    }

    // MARK: - 车窗

    private var windowCard: some View {
        let closed = !(v?.windowOpen ?? false)
        return card(title: "车窗",
                    status: closed ? "四窗全关" : "车窗开着",
                    statusTint: closed ? Theme.energy : Theme.warn,
                    subtitle: "留缝、全开需长按，防误触") {
            HStack(spacing: 8) {
                SpinnerButton(title: "全关", tint: Theme.text, filled: false,
                              busy: state.isRunning("CloseWindow"),
                              enabled: state.isRunning("CloseWindow") || !state.controlBusy,
                              height: 52) {
                    Task { await state.perform("CloseWindow") }
                }
                HoldToConfirmButton(title: "留缝", subtitle: "长按",
                                    tint: Theme.text,
                                    busy: state.isRunning("WindowSlit")) {
                    Task { await state.perform("WindowSlit") }
                }
                .frame(height: 52)
                .disabled(state.controlBusy && !state.isRunning("WindowSlit"))
                HoldToConfirmButton(title: "全开", subtitle: "长按",
                                    tint: Theme.accent,
                                    busy: state.isRunning("OpenWindow")) {
                    Task { await state.perform("OpenWindow") }
                }
                .frame(height: 52)
                .disabled(state.controlBusy && !state.isRunning("OpenWindow"))
            }
        }
    }

    // MARK: - 遮阳帘与尾门（两张并排小卡，同官方版式）

    private var shadeTrunkSection: some View {
        VStack(spacing: 8) {
            SectionHeader(title: "遮阳帘与尾门")
            HStack(spacing: 10) {
                openCloseTile(title: "遮阳帘",
                              icon: "sun.max",
                              isOpen: v?.sunshadeOpen ?? false,
                              open: "SkyWindowLiftUp",
                              close: "CloseDormer",
                              openNeedsHold: false)
                openCloseTile(title: "尾门",
                              icon: "car.rear",
                              isOpen: v?.trunkOpen ?? false,
                              open: "OpenTrunk",
                              close: "CloseTrunk",
                              openNeedsHold: true)
            }
        }
    }

    private func openCloseTile(title: String,
                               icon: String,
                               isOpen: Bool,
                               open: String,
                               close: String,
                               openNeedsHold: Bool) -> some View {
        ZoomCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(Theme.headline(14)).foregroundStyle(Theme.text)
                        Text(isOpen ? "已打开" : "已关闭")
                            .font(Theme.caption(11))
                            .foregroundStyle(isOpen ? Theme.warn : Theme.textTertiary)
                    }
                    Spacer()
                    Circle()
                        .fill(isOpen ? Theme.warn : Theme.energy)
                        .frame(width: 6, height: 6)
                }
                HStack(spacing: 8) {
                    if isOpen {
                        SpinnerButton(title: "关闭",
                                      tint: Theme.text, filled: false,
                                      busy: state.isRunning(close),
                                      enabled: state.isRunning(close) || !state.controlBusy,
                                      height: 42, corner: 12, fontSize: 14) {
                            Task { await state.perform(close) }
                        }
                    } else if openNeedsHold {
                        HoldToConfirmButton(title: "打开", subtitle: "长按",
                                            tint: Theme.accent,
                                            busy: state.isRunning(open)) {
                            Task { await state.perform(open) }
                        }
                        .frame(height: 42)
                        .disabled(state.controlBusy && !state.isRunning(open))
                    } else {
                        SpinnerButton(title: "打开",
                                      tint: Theme.accent,
                                      busy: state.isRunning(open),
                                      enabled: state.isRunning(open) || !state.controlBusy,
                                      height: 42, corner: 12, fontSize: 14) {
                            Task { await state.perform(open) }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 寻车

    private var findCard: some View {
        ZoomCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("寻车").font(Theme.headline(15)).foregroundStyle(Theme.text)
                    Spacer()
                    Text("闪灯 + 鸣笛").font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                }
                SpinnerButton(title: "闪灯 + 鸣笛", tint: Theme.accent,
                              busy: state.isRunning("FlashLight") || state.isRunning("Whistle"),
                              enabled: !state.controlBusy,
                              height: 46) {
                    Task {
                        await state.perform("FlashLight", waitForResult: false)
                        await state.perform("Whistle")
                    }
                }

                HStack(spacing: 8) {
                    findButton("闪灯", "安静，夜里用",
                               busy: state.isRunning("FlashLight"),
                               enabled: !state.controlBusy) {
                        Task { await state.perform("FlashLight") }
                    }
                    findButton("鸣笛", "只响喇叭",
                               busy: state.isRunning("Whistle"),
                               enabled: !state.controlBusy) {
                        Task { await state.perform("Whistle") }
                    }
                }
            }
        }
    }

    private func findButton(_ title: String, _ hint: String,
                            busy: Bool, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button {
            guard !busy, enabled else { return }
            action()
        } label: {
            ZStack {
                VStack(spacing: 3) {
                    Text(title).font(Theme.body(15)).foregroundStyle(Theme.text)
                    Text(hint).font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                }
                .opacity(busy ? 0 : 1)
                if busy {
                    ProgressView().progressViewStyle(.circular)
                        .tint(Theme.accent).scaleEffect(0.85)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.cardHi))
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(busy || !enabled)
    }

    // MARK: - 更多（APK 这页没有，但指令不能丢）

    private var moreCard: some View {
        ZoomCard(padding: 4) {
            VStack(spacing: 0) {
                Button { withAnimation(.easeOut(duration: 0.2)) { showMore.toggle() } } label: {
                    ZoomListRow(icon: "square.grid.2x2", title: "更多指令",
                                subtitle: "空调 · 座椅 · 充电 · 安防 · 上下电",
                                value: showMore ? "收起" : "展开",
                                showsChevron: true)
                }
                .buttonStyle(.plain)

                if showMore {
                    VStack(spacing: 14) {
                        ForEach(moreGroupList, id: \.self) { group in
                            let items = ControlCommand.all.filter { $0.group == group }
                            VStack(spacing: 8) {
                                SectionHeader(title: group.rawValue)
                                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8),
                                                    GridItem(.flexible(), spacing: 8)], spacing: 8) {
                                    ForEach(items) { commandCell($0) }
                                }
                            }
                        }
                    }
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                }
            }
        }
    }

    /// 「更多指令」里的分组，顺序固定
    private var moreGroupList: [ControlGroup] {
        [.climate, .seat, .charge, .security, .engine]
    }

    @ViewBuilder
    private func commandCell(_ cmd: ControlCommand) -> some View {
        let disabled = ControlCommand.unsupported.contains(cmd.cloud)
        let busy = state.isRunning(cmd.cloud)
        if cmd.level == .hold {
            HoldToConfirmButton(title: cmd.label, subtitle: cmd.paramHint ?? "长按",
                                busy: busy) {
                if cmd.paramHint != nil { editing = cmd } else { Task { await state.perform(cmd.cloud) } }
            }
            .opacity(disabled ? 0.4 : 1)
        } else {
            Button {
                if disabled { state.show("该车型不支持此指令", ok: false); return }
                if busy { state.show("「\(cmd.label)」还在执行，等它回来再点", ok: false); return }
                if cmd.level == .pin {
                    // 统一走 AppState 的数字键盘：本地记住过就直接发，没记住才弹
                    Task { await state.perform(cmd.cloud) }
                    return
                }
                if cmd.paramHint != nil { editing = cmd; return }
                Task { await state.perform(cmd.cloud) }
            } label: {
                ZStack {
                    VStack(spacing: 2) {
                        Text(cmd.label).font(Theme.caption(13)).foregroundStyle(Theme.text)
                        if let hint = cmd.level.hint {
                            Text(hint).font(.system(size: 9)).foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .opacity(busy ? 0 : 1)
                    if busy {
                        ProgressView().progressViewStyle(.circular)
                            .tint(Theme.accent).scaleEffect(0.8)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.cardHi))
            }
            .buttonStyle(.plain)
            .opacity(disabled ? 0.4 : 1)
            .disabled(busy || disabled)
        }
    }

    // MARK: - 卡片骨架

    private func card<Content: View>(title: String,
                                     status: String,
                                     statusTint: Color,
                                     subtitle: String,
                                     @ViewBuilder buttons: () -> Content) -> some View {
        ZoomCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(Theme.headline(15)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(status)
                        .font(Theme.caption(12))
                        .foregroundStyle(statusTint)
                }
                Text(subtitle)
                    .font(Theme.caption(11))
                    .foregroundStyle(Theme.textTertiary)
                buttons()
            }
        }
    }
}

/// 参数输入。键名与取值都按实测定好的默认值预填，避免手输错。
struct CommandParamsSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let command: ControlCommand
    @State private var values: [String: String] = [:]

    private var fields: [(String, [String])] {
        switch command.cloud {
        case "OpenAir":
            return [("temperature", (18...32).map { "\($0)" }),
                    ("frontDefrostStatus", ["2", "1"])]
        case "RearDefrostCtl":
            return [("openOrClose", ["1", "0"])]
        case "OpenClosePurifier":
            return [("airPurifierStatus", ["0", "1"])]
        case "SteeringWheelHeating":
            return [("steeringWheelHeating", ["0", "1"])]
        case "SeatHeating", "SeatVentilation":
            return [("lfSeatStatus", ["0", "1", "2", "3"]),
                    ("rfSeatStatus", ["0", "1", "2", "3"])]
        case "setSentryMode":
            return [("sendSentryModeSwitchSts", ["1", "0"]),
                    ("sendSentryModeSensitivity", ["1", "2", "3"])]
        default:
            return []
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if command.cloud == "OpenAir" {
                        Text("前除霜：2 = 开，1 = 关。只调温度时可以不选它。")
                            .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(fields.indices), id: \.self) { i in
                        let key = fields[i].0
                        let options = fields[i].1
                        VStack(alignment: .leading, spacing: 8) {
                            Text(key).font(Theme.caption(12)).foregroundStyle(Theme.textSecondary)
                            FlowRow(options) { opt in
                                Button(opt) { values[key] = opt }
                                    .buttonStyle(ZoomChipButtonStyle(active: values[key] == opt))
                                    .frame(width: 68)
                            }
                        }
                    }
                    if fields.isEmpty {
                        Text("这条指令不需要参数")
                            .font(Theme.body(14)).foregroundStyle(Theme.textSecondary)
                    }
                    Button("下发") {
                        Task { await state.perform(command.cloud, params: values) }
                        dismiss()
                    }
                    .buttonStyle(ZoomPrimaryButtonStyle())
                    .padding(.top, 8)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle(command.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }
}

/// 简易横向换行
struct FlowRow<Content: View>: View {
    let items: [String]
    @ViewBuilder var content: (String) -> Content

    init(_ items: [String], @ViewBuilder content: @escaping (String) -> Content) {
        self.items = items
        self.content = content
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(items, id: \.self) { content($0) }
        }
    }
}