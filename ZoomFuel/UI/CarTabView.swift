import SwiftUI
import UIKit

/// 首页（车辆 Tab）。版式对齐官方 App 的「我的爱车」页：
/// 状态行 → 可续航大数字 + 电量/油量细条 + 车图 → 云端控车 5 个圆按钮 → 控制/空调/充电 入口。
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

    private var v: VehicleSnapshot? { state.vehicle }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                hairline.padding(.horizontal, 20).padding(.top, 6)
                mileageRow
                channelBar.padding(.horizontal, 20 * scale).padding(.top, 10 * scale)
                controlRow.padding(.horizontal, 6).padding(.top, 10 * scale)
                entryRows.padding(.top, 12 * scale)
                extraRows.padding(.top, 8 * scale)
                Spacer(minLength: 4)
            }
            .padding(.top, 2)
            .padding(.bottom, 4)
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
        .screenBackground()
        // 进首页（含切回车辆 Tab、冷启动）先拉一次车况，再接管蓝牙
        .task {
            await state.refreshVehicle()
            state.startAutoSync()
            await autoBle()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                // 回到前台：车况可能已经变了，立刻拉一次；链路状态也校正一遍（挂起期间可能已被断开）
                Task {
                    await state.refreshVehicle()
                    state.startAutoSync()
                    await ble.reevaluateOnForeground()
                    if !ble.isConnected { await autoBle() }
                    // 小组件可能还没拿到数据（比如这次刷新失败），用缓存再写一遍
                    state.publishWidgetFromCache()
                }
            case .background:
                state.stopAutoSync()
            default:
                break
            }
        }
        .onChange(of: state.dkUserId) { _, uid in
            // 车辆详情回来后才有 32 位 iov userId，这时才补下载钥匙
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

    // MARK: - 头部 + 续航 + 能量（车图浮在右侧，不额外占高度）

    private var hero: some View {
        ZStack(alignment: .topTrailing) {
            // 车图垫在文字下层，右侧能量条再留出内边距，避免数字被车头压住
            heroCar.padding(.top, 44 * scale)
            VStack(alignment: .leading, spacing: 0) {
                headerBlock
                rangeBlock
                energyBlock
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var brandName: String {
        let m = state.creds.modelName
        if m.uppercased().contains("EZ") { return "MAZDA EZ60" }
        return m.isEmpty ? "MY MAZDA" : m.uppercased()
    }

    private var headerBlock: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6 * scale) {
                Text(brandName)
                    .font(.system(size: 23 * scale, weight: .heavy))
                    .tracking(1.2)
                    .foregroundStyle(Theme.text)
                HStack(spacing: 6) {
                    Circle().fill(lockDotColor).frame(width: 7, height: 7)
                    Text(lockSummary).font(Theme.caption(12 * scale)).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            Button { showHealth = true } label: {
                Image(systemName: "bell")
                    .font(.system(size: 15 * scale, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 38 * scale, height: 38 * scale)
                    .background(Circle().fill(Theme.cardHi))
            }
        }
        .padding(.horizontal, 22 * scale)
        .padding(.top, 4 * scale)
    }

    private var lockDotColor: Color {
        guard let locked = v?.doorsLocked else { return Theme.textTertiary }
        return locked ? Theme.energy : Theme.warn
    }

    private var lockSummary: String {
        guard let v else { return "下拉同步车况" }
        guard let locked = v.doorsLocked else { return "锁车状态未上报 · 下拉刷新" }
        if locked && !v.windowOpen && !v.trunkOpen && v.doorOpen != true {
            return "已锁车 · 门窗已关"
        }
        var issues: [String] = []
        if !locked { issues.append("未锁车") }
        if v.doorOpen == true { issues.append("车门未关") }
        if v.windowOpen { issues.append("车窗未关") }
        if v.trunkOpen { issues.append("尾门未关") }
        if v.sunshadeOpen { issues.append("遮阳帘未关") }
        return issues.isEmpty ? "已锁车" : issues.joined(separator: " · ")
    }

    private var syncShort: String {
        guard let d = state.lastSync else { return "未同步" }
        return d.formatted(date: .omitted, time: .shortened)
    }

    private var rangeTotal: Int {
        guard let v else { return 0 }
        return v.evRange + v.fuelRange
    }

    private var rangeBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("综合续航 RANGE")
                .font(Theme.caption(10 * scale))
                .tracking(1.6)
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 4)
            HStack(alignment: .lastTextBaseline, spacing: 9 * scale) {
                Text("\(rangeTotal)")
                    .font(.system(size: 72 * scale, weight: .thin))
                    .foregroundStyle(Color(hex: 0xBED4E3))
                    .contentTransition(.numericText())
                Text("km")
                    .font(Theme.caption(15 * scale))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.bottom, 10 * scale)
            }
        }
        .padding(.horizontal, 22 * scale)
    }

    /// 31 度电池对应 soc%；油量按 45L 油箱换算百分比
    private var batteryKwh: Double { Double(v?.soc ?? 0) / 100.0 * 31.0 }
    private var fuelPercent: Int { v?.fuelPercent ?? -1 }
    private var hasFuel: Bool { (v?.fuelLiters ?? -1) > 0 }

    private var energyBlock: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            energyRow(icon: "bolt.fill", tint: Theme.energy,
                      percent: Double(v?.soc ?? 0),
                      percentText: "\(v?.soc ?? 0)%",
                      detail: String(format: "%.1f kWh", batteryKwh),
                      range: "\(v?.evRange ?? 0)km")
            if hasFuel {
                energyRow(icon: "drop.fill", tint: Theme.fuel,
                          percent: Double(fuelPercent),
                          percentText: "\(fuelPercent)%",
                          detail: String(format: "%.0f L", v?.fuelLiters ?? 0),
                          range: "\(v?.fuelRange ?? 0)km")
            }
        }
        .padding(.leading, 22 * scale)
        // 右侧给车图让位：车图左边缘大约在 x=177，这里再留一点安全距离
        .padding(.trailing, 74 * scale)
        .padding(.top, 6 * scale)
    }

    private func energyRow(icon: String, tint: Color, percent: Double,
                           percentText: String, detail: String, range: String) -> some View {
        HStack(spacing: 8 * scale) {
            Image(systemName: icon)
                .font(.system(size: 12 * scale, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 15 * scale)
            Text(percentText)
                .font(.system(size: 13 * scale, weight: .semibold))
                .foregroundStyle(Theme.text)
                .frame(width: 44 * scale, alignment: .leading)
            Capsule()
                .fill(Color.white.opacity(0.10))
                .frame(width: 78 * scale, height: 3)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(tint)
                        .frame(width: max(3, 78 * scale * CGFloat(min(100, max(0, percent))) / 100), height: 3)
                }
            Text(detail)
                .font(Theme.caption(11 * scale))
                .foregroundStyle(Theme.textTertiary)
            Text(range)
                .font(.system(size: 13 * scale, weight: .medium))
                .foregroundStyle(Theme.text)
            Spacer(minLength: 0)
        }
    }

    /// 车图只露车头，整体压在右上角（缩小并上移，让出能量条的位置）
    private var heroCar: some View {
        Image(state.paint.asset)
            .resizable()
            .scaledToFit()
            .frame(height: 118 * scale)
            .frame(width: 196 * scale, alignment: .leading)
            .opacity(0.95)
            .clipped()
            .mask(
                LinearGradient(stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .black, location: 0.52),
                    .init(color: .clear, location: 1.0),
                ], startPoint: .leading, endPoint: .trailing)
            )
            .onLongPressGesture { showPaint = true }
            .padding(.trailing, -10 * scale)
    }

    private var hairline: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
    }

    private var mileageRow: some View {
        HStack {
            Text("\(ble.ready ? "蓝牙近场控车" : "云端控车") · 总里程 \(Int(v?.odometer ?? 0).formatted()) km")
                .font(Theme.caption(11 * scale))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            if !state.lastControlChannel.isEmpty {
                Text("最近：\(state.lastControlChannel)")
                    .font(Theme.caption(10 * scale))
                    .foregroundStyle(Theme.textTertiary)
                Text("·").font(Theme.caption(10 * scale)).foregroundStyle(Theme.textTertiary)
            }
            Text("同步于 \(syncShort)")
                .font(Theme.caption(11 * scale))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 22 * scale)
        .padding(.top, 8 * scale)
    }

    private var lockTitle: String {
        guard let locked = v?.doorsLocked else { return "车门" }
        return locked ? "已锁" : "未锁"
    }

    private var lockIcon: String {
        guard let locked = v?.doorsLocked else { return "lock" }
        return locked ? "lock.fill" : "lock.open.fill"
    }

    // MARK: - 控车通道（蓝牙近场 / 云端）

    private var channelDotColor: Color {
        if ble.ready { return Theme.energy }
        if case .failed = ble.linkState { return Theme.danger }
        if ble.isConnected { return Theme.warn }
        return Theme.textTertiary
    }

    private var channelStatus: String {
        if ble.ready { return "蓝牙已连接 · 钥匙已认证" }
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
                    .font(Theme.caption(11))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(channelAction)
                    .font(Theme.caption(11))
                    .foregroundStyle(Theme.accent)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 13 * scale)
            .frame(height: 34 * scale)
            .background(RoundedRectangle(cornerRadius: 10 * scale).fill(Theme.cardHi))
        }
        .buttonStyle(.plain)
    }

    /// 认证通过走蓝牙近场键；否则仍是云端键，未连接也不会没得点
    @ViewBuilder
    private var controlRow: some View {
        if ble.ready { bleRow } else { quickRow }
    }

    /// 一个键切解闭锁：锁着就解，开着就锁；蓝牙通道可用时优先走蓝牙
    private func toggleLock() {
        let locked = v?.doorsLocked == true
        if ble.ready {
            Task { await state.blePerform(locked ? "unlockCar" : "lockCar",
                                          label: locked ? "解锁" : "锁车") }
        } else {
            Task { await state.perform(locked ? "UnLockDoor" : "LockDoor") }
        }
    }

    private var bleRow: some View {
        HStack(spacing: 0) {
            QuickCircle(title: (v?.doorsLocked == false) ? "锁车" : "解锁",
                        icon: (v?.doorsLocked == false) ? "lock.fill" : "lock.open.fill",
                        active: v?.doorsLocked == false,
                        busy: ble.busy) {
                toggleLock()
            }
            QuickCircle(title: "尾门", icon: "car.rear", active: v?.trunkOpen == true, busy: ble.busy) {
                Task { await state.blePerform("openTrunk", label: "开尾门") }
            }
            QuickCircle(title: "寻车", icon: "light.beacon.max", busy: ble.busy) {
                Task { await state.blePerform("searchCar", label: "寻车") }
            }
            QuickCircle(title: "关窗", icon: "arrow.up.to.line", busy: ble.busy) {
                Task { await state.blePerform("raiseWindow", label: "关窗") }
            }
        }
    }

    /// 每次进首页 / 冷启动 / 回前台都跑一次：备钥匙 → 直连记忆车辆 → 否则扫描
    private func autoBle() async {
        guard state.creds.hasCar else { return }
        await ble.autoStart(token: state.creds.carToken,
                            carId: state.creds.carId,
                            userId: state.dkUserId,
                            vin: state.creds.vin)
    }

    // MARK: - 五个圆形快捷（已锁 / 空调 / 车窗 / 尾门 / 寻车）

    private var quickRow: some View {
        HStack(spacing: 0) {
            // 解闭锁合成一个键：已锁 → 解锁，未锁 → 上锁
            QuickCircle(title: (v?.doorsLocked == false) ? "锁车" : "解锁",
                        icon: (v?.doorsLocked == false) ? "lock.fill" : "lock.open.fill",
                        active: v?.doorsLocked == false,
                        busy: state.isRunning("LockDoor") || state.isRunning("UnLockDoor")) {
                toggleLock()
            }
            QuickCircle(title: "空调", icon: "wind",
                        active: v?.climateOn == true,
                        busy: false) { showClimate = true }
            QuickCircle(title: "车窗", icon: "rectangle.split.3x1",
                        active: v?.windowOpen == true,
                        busy: false) { showAll = true }
            QuickCircle(title: "尾门", icon: "car.rear",
                        active: v?.trunkOpen == true,
                        busy: state.isRunning("OpenTrunk") || state.isRunning("CloseTrunk")) {
                confirmTrunk = true
            }
            QuickCircle(title: "寻车", icon: "light.beacon.max",
                        active: false,
                        busy: state.isRunning("RemoteSearchCar") || state.isRunning("FlashLight")) {
                Task { await state.perform("RemoteSearchCar") }
            }
        }
    }

    // MARK: - 列表（紧凑行，保证整页不出现滚动）

    private func compactRow(icon: String, title: String, subtitle: String,
                            value: String? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16 * scale, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 30 * scale, height: 30 * scale)
                    .background(Circle().fill(Theme.cardHi))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 16 * scale, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(subtitle)
                        .font(Theme.caption(11 * scale))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if let value {
                    Text(value).font(Theme.caption(12)).foregroundStyle(Theme.textSecondary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12 * scale, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.vertical, 7 * scale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var entryRows: some View {
        ZoomCard(padding: 6) {
            VStack(spacing: 0) {
                compactRow(icon: "square.grid.2x2", title: "控制",
                           subtitle: "车窗 · 遮阳帘 · 寻车 · 全部车控") { showAll = true }
                sep
                compactRow(icon: "wind", title: "空调", subtitle: climateSubtitle) { showClimate = true }
                sep
                compactRow(icon: "bolt", title: "充电", subtitle: chargeSubtitle) { showCharge = true }
            }
        }
        .padding(.horizontal, 18 * scale)
    }

    private var climateSubtitle: String {
        guard let v else { return "未同步" }
        let cabin = Int(v.cabinTemp.rounded())
        return v.climateOn
            ? "车内 \(cabin)° · 已开启 \(Int(v.targetTemp))°"
            : "车内 \(cabin)° · 已关闭"
    }

    private var chargeSubtitle: String {
        guard let v else { return "未同步" }
        if v.charging { return "\(v.soc)% · 充电中 \(Int(v.chargePower))kW" }
        if v.chargeGunConnected { return "\(v.soc)% · 已插枪未开始" }
        return "\(v.soc)% · 未充电"
    }

    private var extraRows: some View {
        ZoomCard(padding: 6) {
            VStack(spacing: 0) {
                compactRow(icon: "location.fill", title: "位置",
                           subtitle: v?.address.isEmpty == false ? v!.address : "暂无定位",
                           value: (v?.latitude ?? 0) != 0 ? "导航" : nil) { navigateToCar() }
                sep
                compactRow(icon: "chart.bar.xaxis", title: "行程", subtitle: tripsSubtitle) { showTrips = true }
                sep
                compactRow(icon: "eye", title: "哨兵", subtitle: sentrySubtitle) { showGuard = true }
            }
        }
        .padding(.horizontal, 18 * scale)
    }

    private var sentrySubtitle: String {
        guard let v else { return "未同步" }
        return v.sentryOn
            ? "守护中 · 灵敏度\(["低", "中", "高"][min(2, max(0, v.sentryLevel - 1))])"
            : "已关闭"
    }

    /// 参考内容区 393×710（iPhone 15 Pro 去掉安全区与 Tab 后）；宽高取小者，保证任何机型都一屏
    private func fitScale(_ size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(size.width / 393.0, size.height / 710.0)
    }

    private var tripsSubtitle: String {
        state.trips.isEmpty
            ? String(format: "总里程 %.0f km", v?.odometer ?? 0)
            : String(format: "本月 %.1f km · %d 次", state.tripsThisMonth.km, state.tripsThisMonth.count)
    }

    private var sep: some View {
        Divider().overlay(Theme.stroke).padding(.leading, 40)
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

/// 细能量条：图标 + 条 + 数值 + 续航
struct EnergyLine: View {
    let icon: String
    let percent: Int
    let leading: String
    let tail: String
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 14)
            Capsule().fill(Color.white.opacity(0.08))
                .frame(width: 86, height: 5)
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule()
                            .fill(tint)
                            .frame(width: max(4, geo.size.width * CGFloat(min(100, max(0, percent))) / 100))
                    }
                    .frame(width: 86, height: 5)
                }
            Text(leading).font(Theme.caption(12)).foregroundStyle(Theme.text)
            Text("·").font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
            Text(tail).font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
        }
    }
}

/// 首页圆形快捷按钮，忙时原地转圈且不可点
struct QuickCircle: View {
    let title: String
    let icon: String
    var active: Bool = false
    var busy: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            guard !busy else { return }
            action()
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(active ? Theme.accent.opacity(0.14) : Color.white.opacity(0.04))
                        .overlay(
                            Circle().stroke(active ? Theme.accent.opacity(0.55)
                                                   : Color.white.opacity(0.10),
                                            lineWidth: 1)
                        )
                        .frame(width: 50, height: 50)
                    if busy {
                        ProgressView().progressViewStyle(.circular)
                            .tint(Theme.accent).scaleEffect(0.8)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(active ? Theme.accent : Theme.text)
                    }
                }
                Text(title).font(Theme.caption(11))
                    .foregroundStyle(active ? Theme.accent : Theme.textSecondary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}
