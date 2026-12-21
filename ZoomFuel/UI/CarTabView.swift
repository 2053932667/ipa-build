import SwiftUI
import UIKit

/// 首页（车辆 Tab）。版式按「Cockpit Studio」风格重做：
/// 紫色渐变底 → 我的爱车/状态 → 大续航数字 + 电量油量 → 车图 → 同步信息
/// → 快捷控车卡（2 大钮 + 3 小钮）→ 2 列卡片网格（空调/能量/哨兵/车控/位置/车况）
struct CarTabView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var ble = BleControl.shared
    @Environment(\.scenePhase) private var scenePhase
    /// 参考机型 iPhone 15 Pro（内容区 393×710pt）；所有主尺寸按可用区域等比缩放
    @State private var scale: CGFloat = 1
    @State private var showClimate = false
    @State private var showAll = false
    @State private var showGuard = false
    @State private var showPaint = false
    @State private var showTrips = false
    @State private var showHealth = false
    @State private var showCharge = false
    @State private var showBle = false
    @State private var confirmUnlock = false
    @State private var confirmTrunk = false
    // 车图位置/大小：拖动调整，双击复位（沿用上次的位置）
    @AppStorage("home.carDX") private var carDX: Double = 26
    @AppStorage("home.carDY") private var carDY: Double = 4
    @AppStorage("home.carZoom") private var carZoom: Double = 1.42
    @AppStorage("home.textDX") private var textDX: Double = 0
    @AppStorage("home.textDY") private var textDY: Double = 0
    // 空调卡上的设定温度（优先取车端设置）
    @State private var acTemp: Double = 26
    @State private var dragBase: CGPoint?
    @State private var textDragBase: CGPoint?
    @State private var chargeTasks: [JSONObject] = []
    @State private var airTasks: [JSONObject] = []

    private var v: VehicleSnapshot? { state.vehicle }

    // MARK: - 皮肤（紫色渐变，和参考视频一套）

    private enum H {
        static let bgTop = Color(hex: 0x090812)
        static let bgMid = Color(hex: 0x131024)
        static let bgLow = Color(hex: 0x1C1430)
        static let card = Color(hex: 0x1A1728)
        static let cardHi = Color(hex: 0x241F38)
        static let stroke = Color(hex: 0x2E2745)
        static let text = Color(hex: 0xF5F3FB)
        static let sub = Color(hex: 0xA79FC0)
        static let faint = Color(hex: 0x6F6787)
        static let purple = Color(hex: 0x9B87FF)
        static let purpleDim = Color(hex: 0x6B53C8)
        static let green = Color(hex: 0x57D3A0)
        static let orange = Color(hex: 0xE9A24A)
        static let yellow = Color(hex: 0xF2C14E)
        static let red = Color(hex: 0xE0566B)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                headerBlock
                if state.offline { offlineBar.padding(.horizontal, 16 * scale).padding(.top, 8 * scale) }
                hero.padding(.top, 10 * scale)
                mileageRow.padding(.top, 6 * scale)
                channelBar.padding(.horizontal, 16 * scale).padding(.top, 10 * scale)
                quickCard.padding(.horizontal, 16 * scale).padding(.top, 12 * scale)
                infoGrid.padding(.horizontal, 16 * scale).padding(.top, 10 * scale)
                Spacer(minLength: 10)
            }
            .padding(.top, 2)
            .padding(.bottom, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(
            GeometryReader { g in
                Color.clear
                    .onAppear { scale = fitScale(g.size) }
                    .onChange(of: g.size) { _, sz in scale = fitScale(sz) }
            }
        )
        .refreshable { await state.refreshVehicle() }
        .background(homeBackground)
        .task {
            await state.refreshVehicle()
            await loadTasks()
            syncACTemp()
            state.startAutoSync()
            await autoBle()
        }
        .onChange(of: v?.targetTemp) { _, _ in syncACTemp() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task {
                    await state.refreshVehicle()
                    await loadTasks()
                    state.startAutoSync()
                    await ble.reevaluateOnForeground()
                    if !ble.isConnected { await autoBle() }
                    state.publishWidgetFromCache()
                }
            case .background:
                state.stopAutoSync()
            default:
                break
            }
        }
        .onChange(of: state.dkUserId) { _, uid in
            if uid.count == 32 { Task { await autoBle() } }
        }
        .sheet(isPresented: $showBle) { BleSheet().environmentObject(state) }
        .sheet(isPresented: $showClimate) { ClimateView().environmentObject(state) }
        .sheet(isPresented: $showAll) { ControlAllView().environmentObject(state) }
        .sheet(isPresented: $showGuard) { GuardView().environmentObject(state) }
        .sheet(isPresented: $showPaint) { PaintPickerView().environmentObject(state) }
        .sheet(isPresented: $showHealth) {
            NavigationStack {
                HealthView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") { showHealth = false }.foregroundStyle(Theme.accent)
                        }
                    }
            }
            .environmentObject(state)
        }
        .sheet(isPresented: $showCharge) {
            NavigationStack {
                EnergyTabView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") { showCharge = false }.foregroundStyle(Theme.accent)
                        }
                    }
            }
            .environmentObject(state)
        }
        .sheet(isPresented: $showTrips) {
            NavigationStack {
                TripsView().environmentObject(state)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") { showTrips = false }.foregroundStyle(Theme.accent)
                        }
                    }
            }
        }
        .confirmationDialog("远程解锁，确认后下发", isPresented: $confirmUnlock, titleVisibility: .visible) {
            Button("解锁车门") { Task { await state.perform("UnLockDoor") } }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("尾门操作", isPresented: $confirmTrunk, titleVisibility: .visible) {
            Button("开启尾门") { Task { await state.perform("OpenTrunk") } }
            Button("关闭尾门") { Task { await state.perform("CloseTrunk") } }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 背景（深紫 + 顶部紫色光晕）

    private var homeBackground: some View {
        ZStack {
            LinearGradient(colors: [H.bgTop, H.bgMid, H.bgLow],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [H.purple.opacity(0.28), .clear],
                           center: .init(x: 0.82, y: 0.10),
                           startRadius: 6, endRadius: 260 * scale)
            RadialGradient(colors: [H.purpleDim.opacity(0.18), .clear],
                           center: .init(x: 0.15, y: 0.3),
                           startRadius: 4, endRadius: 220 * scale)
        }
        .ignoresSafeArea()
    }

    // MARK: - 头部

    private var headerBlock: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 7 * scale) {
                Text("我的爱车")
                    .font(.system(size: 24 * scale, weight: .heavy))
                    .foregroundStyle(H.text)
                HStack(alignment: .top, spacing: 6) {
                    Circle().fill(homeStatusColor)
                        .frame(width: 7, height: 7)
                        .padding(.top, 3 * scale)
                    Text(lockSummary)
                        .font(.system(size: 11 * scale, weight: .medium))
                        .foregroundStyle(homeStatusColor)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 9 * scale) {
                Button { showPaint = true } label: {
                    roundIconButton(icon: "paintpalette.fill", tint: H.purple)
                }
                .buttonStyle(.plain)
                Button { showHealth = true } label: {
                    roundIconButton(icon: "bell", tint: H.text)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20 * scale)
        .padding(.top, 6 * scale)
    }

    private func roundIconButton(icon: String, tint: Color) -> some View {
        Image(systemName: icon)
            .font(.system(size: 14 * scale, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 38 * scale, height: 38 * scale)
            .background(
                Circle()
                    .fill(H.cardHi.opacity(0.9))
                    .overlay(Circle().stroke(H.stroke, lineWidth: 1))
            )
    }

    private var lockDotColor: Color {
        guard let locked = v?.doorsLocked else { return H.faint }
        return locked ? H.green : H.orange
    }

    /// 首页顶部要让用户处理的问题：门窗、锁止、空调、座椅加热通风
    private var homeIssues: [String] {
        guard let v else { return [] }
        var issues: [String] = []
        if v.doorsLocked == false && !state.lockUncertain { issues.append("未锁车") }
        if v.doorOpen == true { issues.append("车门未关") }
        if v.windowOpen { issues.append("车窗未关") }
        if v.trunkOpen { issues.append("尾门未关") }
        if v.sunshadeOpen { issues.append("遮阳帘未关") }
        if v.climateOn { issues.append("空调未关") }
        if v.driverSeatHeat > 0 || v.passengerSeatHeat > 0 {
            issues.append("座椅加热未关")
        }
        if v.driverSeatAir > 0 || v.passengerSeatAir > 0 {
            issues.append("座椅通风未关")
        }
        return issues
    }

    private var homeStatusColor: Color {
        if v == nil { return H.faint }
        if homeIssues.isEmpty && v?.doorsLocked == nil { return H.faint }
        return homeIssues.isEmpty ? H.green : H.yellow
    }

    private var lockSummary: String {
        guard let v else { return "下拉同步车况" }
        if state.lockUncertain {
            let other = homeIssues
            return other.isEmpty
                ? "锁止状态待确认 · 点按可解锁"
                : other.joined(separator: " · ")
        }
        if v.doorsLocked == nil && homeIssues.isEmpty && !v.charging && !v.chargeGunConnected {
            return "锁车状态未上报 · 下拉刷新"
        }
        if homeIssues.isEmpty {
            // 充电时顶部直接把功率和预计充满亮出来，不用翻到能量页
            if v.charging || v.chargeGunConnected {
                var parts = [v.charging ? "充电中" : "已插枪"]
                if !v.chargePowerText.isEmpty { parts.append(v.chargePowerText) }
                if !v.remainChargeShortText.isEmpty { parts.append("\(v.remainChargeShortText) 充满") }
                return parts.joined(separator: " · ")
            }
            return "已锁车 · 门窗已关 · 空调已关"
        }
        return homeIssues.joined(separator: " · ")
    }

    // MARK: - 续航 + 电量油量 + 车图

    private var rangeTotal: Int {
        guard let v else { return 0 }
        return v.evRange + v.fuelRange
    }

    private var batteryKwh: Double { Double(v?.soc ?? 0) / 100.0 * 31.0 }
    private var fuelPercent: Int { v?.fuelPercent ?? -1 }
    private var hasFuel: Bool { (v?.fuelLiters ?? -1) > 0 }

    private var hero: some View {
        ZStack(alignment: .bottomTrailing) {
            heroCar
                .padding(.trailing, -14 * scale)
                .padding(.bottom, -6 * scale)
            VStack(alignment: .leading, spacing: 0) {
                Text("综合续航 RANGE（工况）")
                    .font(.system(size: 10 * scale, weight: .medium))
                    .tracking(1.4)
                    .foregroundStyle(H.faint)
                HStack(alignment: .lastTextBaseline, spacing: 8 * scale) {
                    Text("\(rangeTotal)")
                        .font(.system(size: 66 * scale, weight: .thin))
                        .foregroundStyle(H.text)
                        .contentTransition(.numericText())
                    Text("km")
                        .font(.system(size: 14 * scale, weight: .medium))
                        .foregroundStyle(H.sub)
                        .padding(.bottom, 9 * scale)
                }
                .padding(.top, -2)

                VStack(alignment: .leading, spacing: 8 * scale) {
                    metricLine(tint: H.purple,
                               percent: Double(v?.soc ?? 0),
                               text: "\(v?.soc ?? 0)% · \(v?.evRange ?? 0) km",
                               detail: String(format: "%.1f kWh", batteryKwh))
                    if hasFuel {
                        metricLine(tint: H.orange,
                                   percent: Double(max(0, fuelPercent)),
                                   text: "\(fuelPercent)% · \(v?.fuelRange ?? 0) km",
                                   detail: String(format: "%.0f L", v?.fuelLiters ?? 0))
                    }
                }
                .padding(.top, 6 * scale)
                .padding(.trailing, 96 * scale)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20 * scale)
            .offset(x: textDX * scale, y: textDY * scale)
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { g in
                        if textDragBase == nil { textDragBase = CGPoint(x: textDX, y: textDY) }
                        let base = textDragBase ?? .zero
                        textDX = min(180, max(-80, Double(base.x) + Double(g.translation.width) / Double(scale)))
                        textDY = min(90, max(-40, Double(base.y) + Double(g.translation.height) / Double(scale)))
                    }
                    .onEnded { _ in textDragBase = nil }
            )
            .onTapGesture(count: 2) { textDX = 0; textDY = 0 }
        }
        .frame(minHeight: 196 * scale, alignment: .top)
    }

    private func metricLine(tint: Color, percent: Double,
                            text: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5 * scale) {
            HStack(spacing: 7 * scale) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text(text)
                    .font(.system(size: 12 * scale, weight: .semibold))
                    .foregroundStyle(H.text)
                Text(detail)
                    .font(.system(size: 10 * scale))
                    .foregroundStyle(H.faint)
            }
            Capsule()
                .fill(Color.white.opacity(0.10))
                .frame(width: 118 * scale, height: 4 * scale)
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule()
                            .fill(tint)
                            .frame(width: max(4 * scale,
                                              geo.size.width * CGFloat(min(100, max(0, percent))) / 100),
                                   height: 4 * scale)
                    }
                    .frame(width: 118 * scale, height: 4 * scale)
                }
                .padding(.leading, 14 * scale)
        }
    }

    /// 车图压在右下角，左侧渐隐融进背景
    private var heroCar: some View {
        Image(state.paint.asset)
            .resizable()
            .scaledToFit()
            .frame(height: 168 * scale * carZoom)
            .frame(width: 300 * scale * carZoom, alignment: .trailing)
            .clipped()
            .mask(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black, location: 0.26),
                    .init(color: .black, location: 0.86),
                    .init(color: .clear, location: 1.0),
                ], startPoint: .leading, endPoint: .trailing)
            )
            .background(
                RadialGradient(colors: [H.purple.opacity(0.24), .clear],
                               center: .center, startRadius: 8, endRadius: 150 * scale)
                    .offset(y: 10 * scale)
            )
            .offset(x: carDX * scale, y: carDY * scale)
            .gesture(
                DragGesture()
                    .onChanged { g in
                        if dragBase == nil { dragBase = CGPoint(x: carDX, y: carDY) }
                        let base = dragBase ?? .zero
                        carDX = min(220, max(-160, Double(base.x) + Double(g.translation.width) / Double(scale)))
                        carDY = min(90, max(-60, Double(base.y) + Double(g.translation.height) / Double(scale)))
                    }
                    .onEnded { _ in dragBase = nil }
            )
            .onTapGesture(count: 2) {
                carDX = 26; carDY = 4; carZoom = 1.42
            }
            .onLongPressGesture { showPaint = true }
    }

    // MARK: - 同步信息

    /// 没网时：明确写「看的是缓存 + 蓝牙仍可控车」
    private var offlineBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 11 * scale, weight: .semibold))
                .foregroundStyle(H.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("手机没网络 · 显示缓存车况")
                    .font(.system(size: 10.5 * scale, weight: .semibold))
                    .foregroundStyle(H.orange)
                Text("最后同步 \(syncShort) · 蓝牙\(ble.ready ? "已连接，可正常控车" : "未连上，只能看缓存")")
                    .font(.system(size: 9 * scale))
                    .foregroundStyle(H.sub)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                Task { await state.refreshVehicle() }
            } label: {
                Text("重试")
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundStyle(H.purple)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 11 * scale)
        .padding(.vertical, 8 * scale)
        .background(
            RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
                .fill(H.orange.opacity(0.12))
                .overlay(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
                    .stroke(H.orange.opacity(0.35), lineWidth: 1))
        )
    }

    private var syncShort: String {
        guard let d = state.lastSync else { return "未同步" }
        return d.formatted(date: .omitted, time: .standard)
    }

    private var mileageRow: some View {
        HStack(spacing: 6) {
            Text("\(ble.ready ? "蓝牙近场控车" : "云端控车") · 总里程 \(Int(v?.odometer ?? 0).formatted()) km")
                .font(.system(size: 10 * scale, weight: .medium))
                .foregroundStyle(H.sub)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(state.offline ? "离线 · 缓存于 \(syncShort)" : "同步于 \(syncShort)")
                .font(.system(size: 10 * scale))
                .foregroundStyle(state.offline ? H.orange : H.faint)
        }
        .padding(.horizontal, 20 * scale)
    }

    // MARK: - 蓝牙通道条

    private var channelDotColor: Color {
        if ble.ready { return H.green }
        if case .failed = ble.linkState { return H.red }
        if ble.isConnected { return H.orange }
        return H.faint
    }

    private var channelStatus: String {
        if ble.ready { return state.offline ? "蓝牙已连接 · 离线控车可用" : "蓝牙已连接 · 钥匙已认证" }
        switch ble.linkState {
        case .scanning: return "蓝牙 · 正在搜索车辆"
        case .connecting(let n): return "蓝牙 · 正在连接 \(n)"
        case .connected: return "蓝牙 · \(ble.authText)"
        case .failed(let m): return "蓝牙未连接（\(m)）"
        case .poweredOff: return "蓝牙未连接 · 系统蓝牙已关"
        case .unauthorized: return "蓝牙未连接 · 未授权"
        case .idle: return "蓝牙未连接 · 当前走云端控车"
        }
    }

    private var channelAction: String {
        if ble.ready { return "管理" }
        if ble.isConnected { return "查看" }
        return "连接"
    }

    private var channelBar: some View {
        Button { showBle = true } label: {
            HStack(spacing: 8) {
                Circle().fill(channelDotColor).frame(width: 7, height: 7)
                Text(channelStatus)
                    .font(.system(size: 10.5))
                    .foregroundStyle(H.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(channelAction)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(H.purple)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(H.faint)
            }
            .padding(.horizontal, 12 * scale)
            .frame(height: 32 * scale)
            .background(RoundedRectangle(cornerRadius: 10 * scale).fill(H.cardHi.opacity(0.7)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 快捷控车

    private var lockUnknown: Bool { state.lockUncertain }

    private var lockTitle: String {
        if lockUnknown { return "车门" }
        guard let locked = v?.doorsLocked else { return "车门" }
        return locked ? "已锁" : "未锁"
    }

    private var lockIcon: String {
        if lockUnknown { return "lock.open.fill" }
        guard let locked = v?.doorsLocked else { return "lock" }
        return locked ? "lock.fill" : "lock.open.fill"
    }

    private var lockSubtitle: String {
        if lockUnknown { return "状态未确认 · 点按解锁" }
        return (v?.doorsLocked == true) ? "点击解锁" : "点击锁车"
    }

    private func toggleLock() {
        // 状态不可信时默认解锁：人已经走到车边，车多半是自动落锁状态
        if lockUnknown { doUnlock(); return }
        let locked = v?.doorsLocked == true
        locked ? doUnlock() : doLock()
    }

    private func doLock() { sendLock(true) }
    private func doUnlock() { sendLock(false) }

    /// - Parameter lock: true 锁车，false 解锁
    private func sendLock(_ lock: Bool) {
        if ble.ready {
            Task { await state.blePerform(lock ? "lockCar" : "unlockCar",
                                          label: lock ? "锁车" : "解锁") }
        } else {
            Task { await state.perform(lock ? "LockDoor" : "UnLockDoor") }
        }
    }

    private var quickCard: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            HStack(spacing: 8) {
                Text("快捷控车")
                    .font(.system(size: 12.5 * scale, weight: .semibold))
                    .foregroundStyle(H.text)
                Text("长按标题/按钮拖拽")
                    .font(.system(size: 9 * scale))
                    .foregroundStyle(H.faint)
                Spacer(minLength: 4)
                Text("自定义 5 项 ›")
                    .font(.system(size: 9.5 * scale, weight: .medium))
                    .foregroundStyle(H.purple)
                    .padding(.horizontal, 8 * scale)
                    .padding(.vertical, 3 * scale)
                    .background(Capsule().fill(H.cardHi))
            }
            HStack(spacing: 8 * scale) {
                wideTile(title: lockTitle,
                         subtitle: lockSubtitle,
                         icon: lockIcon,
                         tint: H.purple,
                         dot: lockUnknown ? H.orange : lockDotColor,
                         busy: state.isRunning("LockDoor") || state.isRunning("UnLockDoor")) {
                    toggleLock()
                }
                .contextMenu {
                    Button { doLock() } label: { Label("锁车", systemImage: "lock.fill") }
                    Button { doUnlock() } label: { Label("解锁", systemImage: "lock.open.fill") }
                }
                wideTile(title: acOn ? "关闭空调" : "开启空调",
                         subtitle: acOn ? "运行中 · 点击关闭" : "已关闭 · 点击开启 \(Int(acTemp))°",
                         icon: "wind",
                         tint: acOn ? H.green : H.sub,
                         dot: acOn ? H.green : H.faint,
                         busy: acBusy) {
                    toggleAir()
                }
            }
            HStack(spacing: 8 * scale) {
                statusTile(title: "车窗", icon: "rectangle.split.3x1",
                           value: (v?.windowOpen == true) ? "未关" : "已关",
                           alert: v?.windowOpen == true) { showAll = true }
                statusTile(title: "尾门", icon: "car.rear",
                           value: (v?.trunkOpen == true) ? "未关" : "已关",
                           alert: v?.trunkOpen == true) {
                    if ble.ready {
                        Task { await state.blePerform("openTrunk", label: "开尾门") }
                    } else {
                        confirmTrunk = true
                    }
                }
                smallTile(title: "寻车", icon: "light.beacon.max") {
                    if ble.ready {
                        Task { await state.blePerform("searchCar", label: "寻车") }
                    } else {
                        Task { await state.perform("RemoteSearchCar") }
                    }
                }
            }
        }
        .padding(12 * scale)
        .background(
            RoundedRectangle(cornerRadius: 18 * scale, style: .continuous)
                .fill(H.card.opacity(0.94))
                .overlay(
                    RoundedRectangle(cornerRadius: 18 * scale, style: .continuous)
                        .stroke(H.stroke, lineWidth: 1)
                )
        )
    }

    private func bigTile(title: String, subtitle: String, icon: String,
                         tint: Color, dot: Color, busy: Bool,
                         action: @escaping () -> Void) -> some View {
        Button {
            guard !busy else { return }
            action()
        } label: {
            VStack(alignment: .leading, spacing: 6 * scale) {
                HStack {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
                            .fill(H.cardHi)
                            .frame(width: 30 * scale, height: 30 * scale)
                        if busy {
                            ProgressView().progressViewStyle(.circular)
                                .tint(H.purple).scaleEffect(0.62)
                        } else {
                            Image(systemName: icon)
                                .font(.system(size: 14 * scale, weight: .semibold))
                                .foregroundStyle(tint)
                        }
                    }
                    Spacer(minLength: 0)
                    Circle().fill(dot).frame(width: 8, height: 8)
                }
                Text(title)
                    .font(.system(size: 15 * scale, weight: .semibold))
                    .foregroundStyle(H.text)
                Text(subtitle)
                    .font(.system(size: 9.5 * scale))
                    .foregroundStyle(H.sub)
            }
            .padding(.horizontal, 10 * scale)
            .padding(.vertical, 9 * scale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                    .fill(H.cardHi.opacity(0.65))
                    .overlay(RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                        .stroke(H.stroke, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }


    // MARK: - 空调正方形卡（开关 + 调温 + 当前车内温度）

    private var acBusy: Bool { state.isRunning("OpenAir") || state.isRunning("CloseAir") }
    private var acOn: Bool { v?.climateOn == true }
    private var cabinText: String {
        guard let v else { return "车内 --°" }
        return "车内 \(Int(v.cabinTemp.rounded()))°"
    }

    /// 有车端设置就用车端的，关着的时候用上次的设定，不再每次 32°
    private func syncACTemp() {
        guard let v else { return }
        if v.climateOn, (18...32).contains(v.targetTemp) {
            acTemp = v.targetTemp
        } else if let last = UserDefaults.standard.object(forKey: "climate.lastTemp") as? Double,
                  (18...32).contains(last) {
            acTemp = last
        } else if (18...32).contains(v.targetTemp) {
            acTemp = v.targetTemp
        } else {
            acTemp = 26
        }
    }

    private func adjustTemp(_ delta: Double) {
        acTemp = min(32, max(18, acTemp + delta))
        UserDefaults.standard.set(acTemp, forKey: "climate.lastTemp")
        guard acOn else { return }
        Task { await state.perform("OpenAir", params: ["temperature": "\(Int(acTemp))"]) }
    }

    private func toggleAir() {
        guard !acBusy else { return }
        UserDefaults.standard.set(acTemp, forKey: "climate.lastTemp")
        if acOn {
            Task { await state.perform("CloseAir") }
        } else {
            Task { await state.perform("OpenAir", params: ["temperature": "\(Int(acTemp))"]) }
        }
    }

    private var acCard: some View {
        VStack(alignment: .leading, spacing: 3 * scale) {
            // 顶部：图标 + 名称 + 开关
            HStack(spacing: 5 * scale) {
                Image(systemName: "wind")
                    .font(.system(size: 13 * scale, weight: .semibold))
                    .foregroundStyle(acOn ? H.green : H.sub)
                Text("空调")
                    .font(.system(size: 12 * scale, weight: .semibold))
                    .foregroundStyle(H.text)
                Spacer(minLength: 0)
                Button(action: toggleAir) {
                    ZStack(alignment: acOn ? .trailing : .leading) {
                        Capsule()
                            .fill(acOn ? H.green.opacity(0.85) : Color.white.opacity(0.12))
                            .frame(width: 36 * scale, height: 20 * scale)
                        Circle()
                            .fill(.white)
                            .frame(width: 16 * scale, height: 16 * scale)
                            .padding(.horizontal, 2 * scale)
                    }
                }
                .buttonStyle(.plain)
                .disabled(acBusy)
            }
            // 中间：大温度 + 车内温度，点进详情（可设预约空调）
            VStack(alignment: .leading, spacing: 0) {
                Text("\(Int(acTemp))°")
                    .font(.system(size: 34 * scale, weight: .semibold))
                    .foregroundStyle(H.text)
                    .contentTransition(.numericText())
                Text("车内 \(cabinText) · \(acOn ? "已开启" : "已关闭")")
                    .font(.system(size: 8.5 * scale))
                    .foregroundStyle(acOn ? H.green : H.sub)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(airScheduleText)
                    .font(.system(size: 8.5 * scale, weight: .medium))
                    .foregroundStyle(airTasks.isEmpty ? H.faint : H.purple)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { showClimate = true }
            Spacer(minLength: 0)
            // 底部：大号 − / +
            HStack(spacing: 6 * scale) {
                Button { adjustTemp(-1) } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 16 * scale, weight: .bold))
                        .foregroundStyle(H.text)
                        .frame(maxWidth: .infinity, minHeight: 34 * scale)
                        .background(RoundedRectangle(cornerRadius: 9 * scale).fill(H.cardHi))
                }
                .buttonStyle(.plain)
                .disabled(acBusy)
                Button { adjustTemp(1) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16 * scale, weight: .bold))
                        .foregroundStyle(H.text)
                        .frame(maxWidth: .infinity, minHeight: 34 * scale)
                        .background(RoundedRectangle(cornerRadius: 9 * scale).fill(H.cardHi))
                }
                .buttonStyle(.plain)
                .disabled(acBusy)
            }
        }
        .padding(9 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                .fill(H.cardHi.opacity(0.65))
                .overlay(RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                    .stroke(acOn ? H.green.opacity(0.45) : H.stroke, lineWidth: 1))
        )
    }

    private func wideTile(title: String, subtitle: String, icon: String,
                          tint: Color, dot: Color, busy: Bool,
                          action: @escaping () -> Void) -> some View {
        Button {
            guard !busy else { return }
            action()
        } label: {
            HStack(spacing: 10 * scale) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
                        .fill(H.cardHi)
                        .frame(width: 34 * scale, height: 34 * scale)
                    if busy {
                        ProgressView().progressViewStyle(.circular)
                            .tint(H.purple).scaleEffect(0.65)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 16 * scale, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                }
                VStack(alignment: .leading, spacing: 3 * scale) {
                    Text(title)
                        .font(.system(size: 15 * scale, weight: .semibold))
                        .foregroundStyle(H.text)
                    Text(subtitle)
                        .font(.system(size: 9.5 * scale))
                        .foregroundStyle(H.sub)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Circle()
                    .fill(dot)
                    .frame(width: 6 * scale, height: 6 * scale)
            }
            .padding(.horizontal, 12 * scale)
            .frame(maxWidth: .infinity)
            .frame(height: 62 * scale)
            .background(
                RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                    .fill(H.cardHi.opacity(0.55))
                    .overlay(RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                        .stroke(H.stroke, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    private func smallTile(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6 * scale) {
                Image(systemName: icon)
                    .font(.system(size: 12 * scale, weight: .medium))
                    .foregroundStyle(H.sub)
                Text(title)
                    .font(.system(size: 11.5 * scale, weight: .medium))
                    .foregroundStyle(H.text)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36 * scale)
            .background(
                RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
                    .fill(H.cardHi.opacity(0.55))
                    .overlay(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
                        .stroke(H.stroke, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    /// 带状态的小卡（车窗 / 尾门），异常时数值变黄
    private func statusTile(title: String, icon: String, value: String, alert: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3 * scale) {
                HStack(spacing: 5 * scale) {
                    Image(systemName: icon)
                        .font(.system(size: 12 * scale, weight: .medium))
                        .foregroundStyle(alert ? H.yellow : H.sub)
                    Text(title)
                        .font(.system(size: 11.5 * scale, weight: .medium))
                        .foregroundStyle(H.text)
                }
                Text(value)
                    .font(.system(size: 9.5 * scale, weight: .semibold))
                    .foregroundStyle(alert ? H.yellow : H.green.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44 * scale)
            .background(
                RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
                    .fill(H.cardHi.opacity(0.55))
                    .overlay(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
                        .stroke(alert ? H.yellow.opacity(0.5) : H.stroke, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 2 列信息卡

    private var climateTag: String { (v?.climateOn == true) ? "已开启" : "已关闭" }
    private var climateValue: String {
        guard let v else { return "--°" }
        return v.climateOn ? "\(Int(v.targetTemp.rounded()))°" : "\(Int(v.cabinTemp.rounded()))°"
    }
    private var climateSubtitle: String {
        guard let v else { return "未同步" }
        let cabin = Int(v.cabinTemp.rounded())
        return v.climateOn
            ? "空调开 · 车内 \(cabin)°"
            : "空调关 · 车内 \(cabin)°"
    }

    private var chargeValue: String { "\(v?.soc ?? 0)%" }

    /// 预约充电摘要：开着显示「预约 22:00 · 已开启」，关/空显示「预约充电未开启」
    private var chargeScheduleText: String {
        guard let t = chargeTasks.first else { return "预约充电 · 未设置" }
        let active = t.str("active") ?? t.str("status") ?? ""
        let start = t.str("timeHour") ?? t.str("startTime") ?? ""
        let hm = start.split(separator: " ").last.map(String.init) ?? start
        let time = hm.count >= 5 ? String(hm.prefix(5)) : "已设置"
        let off = active == "false" || active == "0" || active.lowercased() == "disable"
        return off ? "预约 \(time) · 已停用" : "预约 \(time) · 已开启"
    }

    private func loadTasks() async {
        chargeTasks = await state.taskList("charge")
        airTasks = await state.activeTasks("air")
    }

    /// 预约空调摘要：有预约显示「预约 07:30 · 26°」，没有显示「未预约」
    private var airScheduleText: String {
        guard let t = airTasks.first else { return "未预约" }
        let raw = t.str("timeHour") ?? t.str("startTime") ?? ""
        let hm = String((raw.split(separator: " ").last.map(String.init) ?? raw).prefix(5))
        let parts = hm.split(separator: ":")
        let time = parts.count >= 2 ? String(hm.prefix(5)) : "已设置"
        let temp = Int((t.str("airTemperature") ?? t.str("temperature") ?? "").filter(\.isNumber)) ?? 0
        let tempText = temp > 0 ? " · \(temp)°" : ""
        return "预约 \(time) · \(WeekPlan.label(t.str("weeks")))\(tempText)"
    }
    private var chargeTag: String {
        guard let v else { return "未同步" }
        if v.charging { return "充电中" }
        if v.chargeGunConnected { return "已插枪" }
        return "未充电"
    }
    /// 充电中：功率 + 预计充满，例如「6.8 kW · 约 1h20m 充满」
    private var chargeSubtitle: String {
        guard let v else { return "未同步" }
        if v.charging {
            let power = v.chargePowerText
            let left = v.remainChargeShortText
            if !power.isEmpty && !left.isEmpty { return "\(power) · \(left) 充满" }
            if !power.isEmpty { return "\(power) · 计算充满时间中" }
            if !left.isEmpty { return "\(left) 充满" }
            return "充电中 · 等待车端数据"
        }
        if v.chargeGunConnected {
            // 插枪但没充：把预约/功率也带出来，避免“已插枪”后面什么信息都没有
            let p = v.chargePowerText
            return p.isEmpty ? "已插枪 · 未开始充电" : "已插枪 · \(p)"
        }
        return "电池 \(String(format: "%.1f", batteryKwh))kWh · 未充电"
    }

    private var sentryValue: String { (v?.sentryOn == true) ? "守护中" : "已关闭" }
    private var sentryTag: String {
        guard let v else { return "未同步" }
        return v.sentryOn ? "灵敏度\(["低", "中", "高"][min(2, max(0, v.sentryLevel - 1))])" : "点按开启"
    }

    private var controlValue: String {
        guard let v else { return "未同步" }
        let open = (v.windowOpen ? 1 : 0) + (v.trunkOpen ? 1 : 0) + (v.sunshadeOpen ? 1 : 0)
        return open == 0 ? "一切正常" : "\(open) 项未关"
    }

    private var locationValue: String {
        guard let v, !v.address.isEmpty else { return "暂无定位" }
        return v.address
    }

    private var tyreValue: String {
        guard let v, !v.tyrePressures.isEmpty else { return "-- kPa" }
        let avg = v.tyrePressures.reduce(0, +) / Double(v.tyrePressures.count)
        return "\(Int(avg.rounded())) kPa"
    }
    private var tyreSubtitle: String {
        guard let v, !v.tyrePressures.isEmpty else { return "车况 · 未上报" }
        return v.tyreAlarm ? "胎压报警 · 检查轮胎" : "车况 · 胎压正常"
    }

    private var infoGrid: some View {
        VStack(spacing: 8 * scale) {
            // 上半区：左边空调正方形卡（可开关/调温），右边能量 + 哨兵两张小卡
            HStack(alignment: .top, spacing: 8 * scale) {
                acCard
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 8 * scale) {
                    infoCard(icon: "bolt.fill", tint: H.green, tag: chargeTag,
                             value: chargeValue, subtitle: chargeSubtitle,
                             footnote: chargeScheduleText,
                             minHeight: 88) { showCharge = true }
                    infoCard(icon: "shield.lefthalf.filled", tint: H.text, tag: sentryTag,
                             value: sentryValue, subtitle: "哨兵 · 点按设置",
                             minHeight: 78) { showGuard = true }
                }
                .frame(maxWidth: .infinity)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8 * scale),
                                GridItem(.flexible(), spacing: 8 * scale)],
                      spacing: 8 * scale) {
                infoCard(icon: "square.grid.2x2", tint: H.purple, tag: "全部 ›",
                         value: controlValue, subtitle: "控制 · 车窗 · 遮阳帘") { showAll = true }
                infoCard(icon: "location.fill", tint: H.purple, tag: "导航 ›",
                         value: locationValue, subtitle: "位置 · GPS 有效") { navigateToCar() }
                infoCard(icon: "waveform.path.ecg", tint: H.green, tag: "报告 ›",
                         value: tyreValue, subtitle: tyreSubtitle) { showHealth = true }
                infoCard(icon: "chart.bar.xaxis", tint: H.purple, tag: "行程 ›",
                         value: tripsValue, subtitle: tripsSubtitle) { showTrips = true }
            }
        }
    }

    private var tripsValue: String {
        state.trips.isEmpty
            ? String(format: "%.0f km", v?.odometer ?? 0)
            : String(format: "%.1f km", state.tripsThisMonth.km)
    }

    private var tripsSubtitle: String {
        state.trips.isEmpty
            ? "总里程 · 点按看行程"
            : String(format: "本月 %d 次 · 点按看行程", state.tripsThisMonth.count)
    }

    private func infoCard(icon: String, tint: Color, tag: String,
                          value: String, subtitle: String,
                          footnote: String? = nil,
                          minHeight: CGFloat = 84,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6 * scale) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 13 * scale, weight: .semibold))
                        .foregroundStyle(tint)
                    Spacer(minLength: 0)
                    Text(tag)
                        .font(.system(size: 9 * scale, weight: .medium))
                        .foregroundStyle(H.sub)
                        .padding(.horizontal, 6 * scale)
                        .padding(.vertical, 2.5 * scale)
                        .background(Capsule().fill(H.cardHi.opacity(0.9)))
                        .lineLimit(1)
                }
                Text(value)
                    .font(.system(size: 17 * scale, weight: .semibold))
                    .foregroundStyle(H.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(subtitle)
                    .font(.system(size: 9 * scale))
                    .foregroundStyle(H.faint)
                    .lineLimit(1)
                if let footnote {
                    Text(footnote)
                        .font(.system(size: 8.5 * scale, weight: .medium))
                        .foregroundStyle(H.purple.opacity(0.9))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .padding(11 * scale)
            .frame(maxWidth: .infinity, minHeight: minHeight * scale, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 15 * scale, style: .continuous)
                    .fill(H.card.opacity(0.92))
                    .overlay(RoundedRectangle(cornerRadius: 15 * scale, style: .continuous)
                        .stroke(H.stroke, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 其它

    /// 每次进首页 / 冷启动 / 回前台都跑一次：备钥匙 → 直连记忆车辆 → 否则扫描
    private func autoBle() async {
        guard state.creds.hasCar else { return }
        await ble.autoStart(token: state.creds.carToken,
                            carId: state.creds.carId,
                            userId: state.dkUserId,
                            vin: state.creds.vin)
    }

    /// 参考内容区 393×760；宽高取小者
    private func fitScale(_ size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(size.width / 393.0, size.height / 760.0)
    }

    /// 服务端坐标是 GCJ02（国内），换到 Apple 地图会偏几百米，这里转换后再打开
    private func navigateToCar() {
        guard let v, v.latitude != 0 || v.longitude != 0 else {
            state.show("还没有拿到车辆定位", ok: false)
            return
        }
        let wgs = Self.gcj02ToWGS84(lat: v.latitude, lon: v.longitude)
        let url = URL(string: "http://maps.apple.com/?daddr=\(wgs.0),\(wgs.1)&dirflg=d")!
        UIApplication.shared.open(url)
    }

    private static func gcj02ToWGS84(lat: Double, lon: Double) -> (Double, Double) {
        let a = 6378245.0, ee = 0.00669342162296594323
        func transformLat(_ x: Double, _ y: Double) -> Double {
            var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
            ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
            ret += (20.0 * sin(y * .pi) + 40.0 * sin(y / 3.0 * .pi)) * 2.0 / 3.0
            ret += (160.0 * sin(y / 12.0 * .pi) + 320 * sin(y * .pi / 30.0)) * 2.0 / 3.0
            return ret
        }
        func transformLon(_ x: Double, _ y: Double) -> Double {
            var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
            ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
            ret += (20.0 * sin(x * .pi) + 40.0 * sin(x / 3.0 * .pi)) * 2.0 / 3.0
            ret += (150.0 * sin(x / 12.0 * .pi) + 300.0 * sin(x / 30.0 * .pi)) * 2.0 / 3.0
            return ret
        }
        var dLat = transformLat(lon - 105.0, lat - 35.0)
        var dLon = transformLon(lon - 105.0, lat - 35.0)
        let radLat = lat / 180.0 * .pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * .pi)
        dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * .pi)
        return (lat - dLat, lon - dLon)
    }
}
