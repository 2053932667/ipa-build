import SwiftUI

struct EnergyTabView: View {
    @EnvironmentObject private var state: AppState
    @State private var showSchedule = false
    @State private var showHeat = false
    @State private var showAir = false
    @State private var batteryKwh: String = "66"
    @State private var priceValley: String = "0.30"
    @State private var priceFlat: String = "0.60"
    @State private var chargeTasks: [JSONObject] = []
    @State private var heatTasks: [JSONObject] = []
    @State private var airTasks: [JSONObject] = []

    private var v: VehicleSnapshot? { state.vehicle }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header
                socCard
                actionRow
                scheduleTasksCard
                batteryCard
                costCard
                Spacer(minLength: 96)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .task { await loadTasks() }
        .onChange(of: showSchedule) { _, showing in
            if !showing { Task { await loadTasks() } }
        }
        .onChange(of: showHeat) { _, showing in
            if !showing { Task { await loadTasks() } }
        }
        .onChange(of: showAir) { _, showing in
            if !showing { Task { await loadTasks() } }
        }
        .sheet(isPresented: $showSchedule) {
            ChargeScheduleView(task: chargeTasks.first,
                               reload: { Task { await loadTasks() } })
                .environmentObject(state)
        }
        .sheet(isPresented: $showHeat) {
            BatteryHeatView(task: heatTasks.first,
                            reload: { Task { await loadTasks() } })
                .environmentObject(state)
        }
        .sheet(isPresented: $showAir) {
            AirScheduleView(task: airTasks.first,
                            reload: { Task { await loadTasks() } })
                .environmentObject(state)
        }
    }

    // MARK: - 预约任务（服务端 /control/*-tasks）

    private var scheduleTasksCard: some View {
        ZoomCard(padding: 4) {
            VStack(spacing: 0) {
                Button { showSchedule = true } label: {
                    ZoomListRow(icon: "clock.arrow.circlepath", title: "预约充电",
                                subtitle: chargeTaskText)
                }
                .buttonStyle(.plain)
                Divider().overlay(Theme.stroke).padding(.leading, 44)
                Button { showHeat = true } label: {
                    ZoomListRow(icon: "thermometer.sun", title: "电池预热",
                                subtitle: heatTaskText)
                }
                .buttonStyle(.plain)
                Divider().overlay(Theme.stroke).padding(.leading, 44)
                Button { showAir = true } label: {
                    ZoomListRow(icon: "wind", title: "预约空调",
                                subtitle: airTaskText)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 充电预约：22:00 · 已开启 / 未开启
    private var chargeTaskText: String {
        guard let t = chargeTasks.first else { return "未预约 · 点按设置" }
        let raw = t.str("timeHour") ?? t.str("startTime") ?? ""
        let hm = String((raw.split(separator: " ").last.map(String.init) ?? raw).prefix(5))
        let time = hm.count >= 5 ? hm : "已设置"
        return "预约 \(time) · " + (AppState.isTaskActive(t) ? "已开启" : "已停用")
    }

    /// 电池预热：07:00 · 已开启 / 已关闭
    private var heatTaskText: String {
        guard let t = heatTasks.first else { return "未设置 · 点按开启" }
        let raw = t.str("timeHour") ?? t.str("stopTime") ?? ""
        let hm = String((raw.split(separator: " ").last.map(String.init) ?? raw).prefix(5))
        let time = hm.count >= 5 ? hm : "已设置"
        return "\(time) · " + (AppState.isTaskActive(t) ? "已开启" : "已关闭")
    }

    private var airTaskText: String {
        guard let t = airTasks.first else { return "未预约" }
        let raw = t.str("timeHour") ?? ""
        let hm = String((raw.split(separator: " ").last.map(String.init) ?? raw).prefix(5))
        let days = WeekPlan.label(t.str("weeks"))
        let temp = Int((t.str("airTemperature") ?? t.str("temperature") ?? "").filter(\.isNumber)) ?? 0
        return hm.isEmpty ? "\(days)" + (temp > 0 ? " · \(temp)°" : "")
                          : "\(hm) · \(days)" + (temp > 0 ? " · \(temp)°" : "")
    }

    private func taskText(_ rows: [JSONObject], empty: String) -> String {
        guard let t = rows.first else { return empty }
        let start = t.str("startTime") ?? t.str("time") ?? ""
        let stop = t.str("stopTime") ?? ""
        let weeks = t.str("weeks") ?? ""
        let days = weeks.isEmpty ? "" : " · 周\(weeks)"
        if start.isEmpty { return "已设置" + days }
        let short = String(start.suffix(16))
        return stop.isEmpty ? "\(short)\(days)" : "\(short) → \(String(stop.suffix(8)))\(days)"
    }

    private func loadTasks() async {
        chargeTasks = await state.taskList("charge")
        heatTasks = await state.taskList("battery-heating")
        airTasks = await state.activeTasks("air")
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("能量").font(Theme.title(24)).foregroundStyle(Theme.text)
                Text(chargeStatusText).font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
            }
            Spacer()
        }
    }

    private var chargeStatusText: String {
        guard let v else { return "未同步" }
        if v.charging { return "充电中 · \(Int(v.chargePower))kW" }
        if v.chargeGunConnected { return "已插枪 · 未开始充电" }
        return "未充电"
    }

    private var socCard: some View {
        ZoomCard {
            HStack(spacing: 18) {
                ZStack {
                    Circle()
                        .stroke(Theme.stroke, lineWidth: 10)
                    Circle()
                        .trim(from: 0, to: CGFloat(v?.soc ?? 0) / 100)
                        .stroke(Theme.energy, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text("\(v?.soc ?? 0)%").font(Theme.number(24)).foregroundStyle(Theme.text)
                        Text("电量").font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                    }
                }
                .frame(width: 108, height: 108)

                VStack(alignment: .leading, spacing: 10) {
                    row("纯电续航", "\(v?.evRange ?? 0) km")
                    row("剩余电量", String(format: "%.1f kWh", v?.remainPower ?? 0))
                    row("油量", v?.fuelLabel ?? "—")
                    row("剩余油续航", "\(v?.fuelRange ?? 0) km")
                }
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(Theme.caption(12)).foregroundStyle(Theme.textTertiary)
            Spacer()
            Text(value).font(Theme.caption(13)).foregroundStyle(Theme.text)
        }
    }

    private var actionRow: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showSchedule = true
                } label: {
                    Label("预约充电", systemImage: "clock.arrow.circlepath")
                }
                .buttonStyle(ZoomGhostButtonStyle())

                Button {
                    showHeat = true
                } label: {
                    Label("电池预热", systemImage: "thermometer.sun")
                }
                .buttonStyle(ZoomGhostButtonStyle())
            }

            HoldToConfirmButton(title: "解锁充电枪", subtitle: "长按", tint: Theme.fuel,
                                busy: state.isRunning("unlockChargingGun")) {
                Task { await state.perform("unlockChargingGun") }
            }
            .frame(height: 46)
        }
    }

    private var batteryCard: some View {
        ZoomCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("动力电池").font(Theme.headline(15)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(v?.chargeStateText ?? "未同步")
                        .font(Theme.caption(11))
                        .foregroundStyle(chargeStateColor)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(chargeStateColor.opacity(0.16)))
                }

                HStack(spacing: 8) {
                    StatPill(label: "SOC", value: "\(v?.soc ?? 0)%", tint: Theme.energy)
                    StatPill(label: "总里程", value: String(format: "%.0f", v?.odometer ?? 0))
                }

                // 充电中才显示功率与预计充满（对应 APK chargePower / remainChargeTime）
                if let v, v.charging || v.chargeGunConnected || v.chargePower > 0 {
                    HStack(spacing: 8) {
                        StatPill(label: "充电功率",
                                 value: v.chargePowerText.isEmpty ? "—" : v.chargePowerText,
                                 tint: Theme.energy)
                        StatPill(label: "预计充满",
                                 value: v.remainChargeText.isEmpty ? "—" : v.remainChargeText,
                                 tint: Theme.text)
                    }
                    if v.charging && v.remainChargeText.isEmpty {
                        Text("车端暂未上报剩余充电时长，功率/时间会随刷新更新。")
                            .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
    }

    private var chargeStateColor: Color {
        guard let v else { return Theme.textTertiary }
        if v.charging { return Theme.energy }
        if (v.chargeStatusRaw ?? 0) == 7 { return Theme.danger }
        if v.chargeGunConnected { return Theme.accent }
        return Theme.textTertiary
    }

    private var costCard: some View {
        ZoomCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("电费估算").font(Theme.headline(15)).foregroundStyle(Theme.text)
                Text("填一次电价和电池容量就能算 · 含 8% 充电损耗")
                    .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)

                HStack(spacing: 8) {
                    numberField("电池容量 kWh", text: $batteryKwh)
                    numberField("谷电 元/kWh", text: $priceValley)
                    numberField("平段 元/kWh", text: $priceFlat)
                }

                if let v {
                    let need = max(0, (Double(batteryKwh) ?? 66) * (1 - Double(v.soc) / 100))
                    let withLoss = need * 1.08
                    let valley = withLoss * (Double(priceValley) ?? 0.3)
                    let flat = withLoss * (Double(priceFlat) ?? 0.6)
                    VStack(spacing: 8) {
                        row("补满需要", String(format: "%.1f kWh", withLoss))
                        row("谷电", String(format: "¥ %.2f", valley))
                        row("平段", String(format: "¥ %.2f", flat))
                        row("错峰充电这一次省约", String(format: "¥ %.2f", max(0, flat - valley)))
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    private func numberField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(placeholder).foregroundColor(Theme.textTertiary))
            .keyboardType(.decimalPad)
            .font(Theme.body(13))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.cardHi))
    }
}

/// 预约充电。参数口径完全照 APK 的 `BatteryScheduleKt.reserveChargeArgs`：
/// active 是 "true"/"false" 字符串、chargeSoc 固定 "100"、taskId 带上已有预约的 id（没有就空串）、
/// timeHour 是 "HH:mm"、weeks 是 "1,2,3,4,5,6,7" / "1,2,3,4,5"、
/// startTime 是「今天这个时刻」的 yyyy-MM-dd HH:mm:ss（不是"已过就顺延到明天"），
/// 只有「不充满」时才带 stopTime，且 stop <= start 时按次日算。
/// 取消预约也不是只发 cancelReserveType：指令名换成 CancelReserve，参数仍旧是完整一套，
/// 只是 active=false 再加 cancelReserveType=18。
struct ChargeScheduleView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    /// 当前已有的预约任务（来自 /control/charge-tasks），用来回填时间和延续 taskId
    var task: JSONObject?
    var reload: (() -> Void)?

    @State private var startHour = 22
    @State private var endHour = 6
    @State private var useEnd = false
    @State private var everyDay = true
    @State private var sending = false
    @State private var resultText = ""
    @State private var loaded = false

    private var taskId: String { task?.str("taskId") ?? task?.str("id") ?? "" }
    private var hasTask: Bool { !taskId.isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ZoomCard {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("充电时间段").font(Theme.headline(15)).foregroundStyle(Theme.text)
                            Text(hasTask ? "车上已有预约，改完会覆盖它" : "车上还没有预约，应用后新建")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)

                            stepper("开始", value: $startHour, range: 0...23)
                            Toggle("设置结束时刻", isOn: $useEnd).tint(Theme.accent)
                            if useEnd { stepper("结束", value: $endHour, range: 0...23) }
                            Toggle("每天重复", isOn: $everyDay).tint(Theme.accent)

                            Text(useEnd ? "到结束时刻就停" : "不设结束时刻则一直充到满电")
                                .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                        }
                    }

                    if !resultText.isEmpty {
                        Text(resultText)
                            .font(Theme.caption(11))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }

                    SpinnerButton(title: "应用到车辆",
                                  busy: sending,
                                  enabled: !state.controlBusy) {
                        Task { await apply() }
                    }

                    if hasTask {
                        Button("取消预约") {
                            Task { await cancel() }
                        }
                        .buttonStyle(ZoomGhostButtonStyle())
                        .disabled(sending || state.controlBusy)
                    }

                    Text("下发后会再读一次预约任务列表确认。若回执成功但列表仍为空，把这行回执发我。")
                        .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)

                    Spacer(minLength: 30)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("预约充电")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: fillFromTask)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.foregroundStyle(Theme.accent)
                }
            }
        }
    }

    private func stepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack {
            Text(title).font(Theme.body(14)).foregroundStyle(Theme.textSecondary)
            Spacer()
            Picker(title, selection: value) {
                ForEach(Array(range), id: \.self) { h in
                    Text(String(format: "%02d:00", h)).tag(h)
                }
            }
            .pickerStyle(.menu)
            .tint(Theme.accent)
        }
    }

    // MARK: - 回填 / 组装 / 下发

    private func fillFromTask() {
        guard !loaded else { return }
        loaded = true
        guard let t = task else { return }
        if let h = Self.hour(of: t.str("timeHour") ?? t.str("startTime") ?? "") { startHour = h }
        if let h = Self.hour(of: t.str("endTimeHour") ?? t.str("stopTime") ?? "") {
            endHour = h
            useEnd = true
        }
        if let w = t.str("weeks"), !w.isEmpty { everyDay = (w == "1,2,3,4,5,6,7") }
    }

    /// APK 的 reserveChargeArgs：所有值都是字符串，active 用 "true"/"false"
    private func args(active: Bool, startHm: String) -> [String: String] {
        var p: [String: String] = [
            "active": active ? "true" : "false",
            "chargeSoc": "100",
            "timeHour": startHm,
            "weeks": everyDay ? "1,2,3,4,5,6,7" : "1,2,3,4,5",
            "startTime": Self.wallClock(startHm, nextDay: false),
        ]
        if useEnd {
            let stopHm = String(format: "%02d:00", endHour)
            // 跨零点：结束时刻不晚于开始时刻 → 算次日（APK: minutes(stop) <= minutes(start)）
            p["stopTime"] = Self.wallClock(stopHm, nextDay: Self.minutes(of: stopHm) <= Self.minutes(of: startHm))
        }
        if !active { p["cancelReserveType"] = "18" }
        return p
    }

    private func apply() async {
        sending = true; defer { sending = false }
        let startHm = String(format: "%02d:00", startHour)
        let p = args(active: true, startHm: startHm)

        // taskId 即使是空串也要照发（APK 就是带空串），所以走 jsonParams 不被空值过滤
        let sent = await state.perform("ReserveCharge",
                                       params: p,
                                       jsonParams: ["taskId": taskId])
        guard let sent, sent.ok else {
            resultText = "下发失败：code=\(sent?.code ?? "-") \(sent?.message ?? "")"
            return
        }

        let tasks = await state.taskList("charge")
        if tasks.isEmpty {
            resultText = """
            服务端回了成功（task=\(sent.taskId ?? "-")），但预约列表仍为空 → 参数没被接受。
            startTime=\(p["startTime"] ?? "") stopTime=\(p["stopTime"] ?? "充满") weeks=\(p["weeks"] ?? "") taskId=\(taskId.isEmpty ? "空" : taskId)
            """
            state.show("已下发，但服务端没生成预约任务", ok: false)
        } else {
            resultText = "已预约：\(Self.taskText(tasks.first))"
            state.show("预约充电已生效", ok: true)
            reload?()
            dismiss()
        }
    }

    private func cancel() async {
        sending = true; defer { sending = false }
        let startHm = String(format: "%02d:00", startHour)
        let p = args(active: false, startHm: startHm)
        // APK：CancelReserve 指令 + 同一套参数（active=false、cancelReserveType=18、带 taskId）
        let r = await state.perform("CancelReserve",
                                    params: p,
                                    jsonParams: ["taskId": taskId])
        if r?.ok == true {
            resultText = "已取消预约"
            state.show("已取消预约充电", ok: true)
            reload?()
            dismiss()
        } else {
            resultText = "取消失败：code=\(r?.code ?? "-") \(r?.message ?? "")"
        }
    }

    private static func taskText(_ t: JSONObject?) -> String {
        guard let t else { return "—" }
        let start = t.str("timeHour") ?? t.str("startTime") ?? "—"
        let stop = t.str("endTimeHour") ?? t.str("stopTime")
        let weeks = t.str("weeks") ?? ""
        let day = weeks == "1,2,3,4,5,6,7" ? "每天" : (weeks == "1,2,3,4,5" ? "工作日" : "每周\(weeks)")
        let stopText = stop.map { Self.short($0) } ?? "充满"
        return "\(Self.short(start)) - \(stopText) · \(day)"
    }

    // MARK: - 时间

    private static func short(_ raw: String) -> String {
        let hm = hourText(raw)
        return hm.isEmpty ? raw : hm
    }

    private static func hourText(_ raw: String) -> String {
        let tail = raw.split(separator: " ").last.map(String.init) ?? raw
        let hm = String(tail.prefix(5))
        return (hm.count == 5 && hm[hm.index(hm.startIndex, offsetBy: 2)] == ":") ? hm : ""
    }

    private static func hour(of raw: String) -> Int? {
        let hm = hourText(raw)
        guard hm.count == 5 else { return nil }
        return Int(hm.prefix(2))
    }

    private static func minutes(of hm: String) -> Int {
        let parts = hm.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return 0 }
        return h * 60 + m
    }

    /// 今天（或次日）的 HH:mm:00，返回 yyyy-MM-dd HH:mm:ss
    private static func wallClock(_ hm: String, nextDay: Bool) -> String {
        let parts = hm.split(separator: ":")
        let h = parts.count == 2 ? (Int(parts[0]) ?? 0) : 0
        let m = parts.count == 2 ? (Int(parts[1]) ?? 0) : 0
        let cal = Calendar.current
        var day = cal.startOfDay(for: Date())
        if nextDay { day = cal.date(byAdding: .day, value: 1, to: day) ?? day }
        let date = cal.date(bySettingHour: h, minute: m, second: 0, of: day) ?? day
        return fmt.string(from: date)
    }

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()
}
