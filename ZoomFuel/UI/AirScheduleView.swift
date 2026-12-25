import SwiftUI

/// 预约空调（ReserveCycleOpenAir）。参数口径照 APK BatteryScheduleKt.reserveAirArgs：
/// taskId / airTemperature / airTempSupplement="0" / timeHour / weeks，
/// 取消预约（CancelReserveCycleOpenAir）发的是同一套字段，仅 cmd 不同。
struct AirScheduleView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    var task: JSONObject?
    var reload: (() -> Void)?

    @State private var time = AirScheduleView.defaultTime
    @State private var weekMode: WeekMode = .everyDay
    @State private var pickedDays: Set<Int> = [1, 2, 3, 4, 5, 6, 7]
    @State private var temp = 26
    @State private var sending = false
    @State private var resultText = ""
    @State private var loaded = false

    private var taskId: String { task?.str("taskId") ?? task?.str("id") ?? "" }
    private var hasTask: Bool { !taskId.isEmpty }

    enum WeekMode: String, CaseIterable, Identifiable {
        case everyDay = "每天"
        case workDays = "工作日"
        case custom = "自选"
        var id: String { rawValue }
    }

    /// 实际下发的 weeks
    private var weeks: String {
        switch weekMode {
        case .everyDay: return WeekPlan.everyDay
        case .workDays: return WeekPlan.workDays
        case .custom: return WeekPlan.weeks(pickedDays)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ZoomCard {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("预约空调").font(Theme.headline(15)).foregroundStyle(Theme.text)
                            Text(hasTask ? "车上已有预约空调，应用后会覆盖它" : "车上还没有预约空调，应用后新建")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)

                            DatePicker("开始时刻", selection: $time, displayedComponents: .hourAndMinute)
                                .font(Theme.body(14))
                                .tint(Theme.accent)

                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("重复").font(Theme.body(14)).foregroundStyle(Theme.textSecondary)
                                    Spacer()
                                    Text(WeekPlan.label(weeks))
                                        .font(Theme.caption(11))
                                        .foregroundStyle(Theme.accentSoft)
                                }

                                Picker("重复", selection: $weekMode) {
                                    ForEach(WeekMode.allCases) { m in
                                        Text(m.rawValue).tag(m)
                                    }
                                }
                                .pickerStyle(.segmented)

                                if weekMode == .custom {
                                    HStack(spacing: 6) {
                                        ForEach(1...7, id: \.self) { d in
                                            let on = pickedDays.contains(d)
                                            Button {
                                                if on { pickedDays.remove(d) } else { pickedDays.insert(d) }
                                            } label: {
                                                Text(WeekPlan.dayNames[d - 1])
                                                    .font(Theme.caption(12))
                                                    .frame(maxWidth: .infinity, minHeight: 34)
                                                    .background(on ? Theme.accent : Theme.cardHi)
                                                    .foregroundStyle(on ? Color.white : Theme.textSecondary)
                                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    if pickedDays.isEmpty {
                                        Text("至少选一天，不选没法下发")
                                            .font(Theme.caption(10))
                                            .foregroundStyle(Theme.warn)
                                    }
                                }
                            }

                            HStack {
                                Text("目标温度").font(Theme.body(14)).foregroundStyle(Theme.textSecondary)
                                Spacer()
                                Picker("温度", selection: $temp) {
                                    ForEach(18...32, id: \.self) { t in
                                        Text("\(t)°").tag(t)
                                    }
                                }
                                .pickerStyle(.menu)
                                .tint(Theme.accent)
                            }

                            Text("到点前会自动把空调开到 \(temp)°，前提是车辆在线且电量充足。")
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
                                  enabled: !state.controlBusy && !weeks.isEmpty) {
                        Task { await apply() }
                    }

                    if hasTask {
                        Button("取消预约") { Task { await cancel() } }
                            .buttonStyle(ZoomGhostButtonStyle())
                            .disabled(sending || state.controlBusy)
                    }

                    Text("下发后会再读一次 /control/air-tasks 确认是否真的建了预约。")
                        .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)

                    Spacer(minLength: 30)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("预约空调")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: fillFromTask)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.foregroundStyle(Theme.accent)
                }
            }
        }
    }

    private func fillFromTask() {
        guard !loaded else { return }
        loaded = true
        guard let t = task else { return }
        if let raw = t.str("timeHour") ?? t.str("startTime"),
           let d = Self.date(from: raw) { time = d }
        if let w = t.str("weeks") {
            if w.isEmpty || w == WeekPlan.everyDay {
                weekMode = .everyDay
                pickedDays = [1, 2, 3, 4, 5, 6, 7]
            } else if w == WeekPlan.workDays {
                weekMode = .workDays
                pickedDays = [1, 2, 3, 4, 5]
            } else {
                weekMode = .custom
                let d = WeekPlan.days(from: w)
                if !d.isEmpty { pickedDays = d }
            }
        }
        let rawTemp = t.str("airTemperature") ?? t.str("temperature") ?? t.str("temp")
        let n = Int((rawTemp ?? "").filter(\.isNumber)) ?? -1
        if (18...32).contains(n) { temp = n }
    }

    /// 参数严格照 APK BatteryScheduleKt.reserveAirArgs：
    /// 只有 taskId / airTemperature / airTempSupplement="0" / timeHour / weeks，
    /// 没有 active、没有 startTime、温度键名是 airTemperature（18~32 的整数串）。
    private var args: [String: Any] {
        [
            "taskId": taskId,
            "airTemperature": "\(temp)",
            "airTempSupplement": "0",
            "timeHour": Self.hm(time),
            "weeks": weeks,
        ]
    }

    private func apply() async {
        sending = true; defer { sending = false }
        let base = args
        // 变体 1：APK 原样（taskId / airTemperature / airTempSupplement / timeHour / weeks）
        // 变体 2：补 active=true。服务端有的批次把预约当「启用型任务」解析，缺 active 会回参数错误
        var tries: [(String, [String: Any])] = [("原样", base)]
        var withActive = base
        withActive["active"] = "true"
        tries.append(("补 active", withActive))

        var log: [String] = []
        for (name, json) in tries {
            let sent = await state.perform("ReserveCycleOpenAir", jsonParams: json)
            guard let sent else {
                log.append("【\(name)】未下发：未登录/没网/上一条指令还在执行（看顶部提示）")
                break
            }
            if !sent.ok {
                log.append("""
                【\(name)】code=\(sent.code.isEmpty ? "空" : sent.code) \(sent.message)
                原文：\(sent.raw)
                """)
                // 要控车码：输完会自动带着原来的参数重发（r58 起不会再丢参数）
                let m = sent.message
                let pinWords = ["控车码", "密码", "鉴权", "PIN", "pin"]
                if sent.code == "3" || pinWords.contains(where: { m.contains($0) }) {
                    log.append("已弹出控车密码，输完会自动重发；回来点「应用到车辆」可复查")
                    break
                }
                // 参数类错误才换下一种写法；其余（风控、设备未登记）直接停
                if ["", "10", "2", "40008", "500"].contains(sent.code) { continue }
                break
            }
            // 回执成功：任务接口是异步落库，多查几次
            var tasks: [JSONObject] = []
            for delay in [0.6, 1.6, 2.6] as [Double] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                tasks = await state.activeTasks("air")
                if !tasks.isEmpty { break }
            }
            if tasks.isEmpty {
                log.append("""
                【\(name)】回执成功 task=\(sent.taskId ?? "-")，但 air-tasks 仍为空
                timeHour=\(json["timeHour"] ?? "") weeks=\(json["weeks"] ?? "") airTemperature=\(temp) taskId=\(taskId.isEmpty ? "空" : taskId)
                原文：\(sent.raw)
                """)
                continue
            }
            resultText = "已预约：\(Self.taskText(tasks.first))"
            state.show("预约空调已生效", ok: true)
            reload?()
            dismiss()
            return
        }
        resultText = log.joined(separator: "\n\n")
    }

    private func cancel() async {
        sending = true; defer { sending = false }
        let json = args

        let r = await state.perform("CancelReserveCycleOpenAir", jsonParams: json)
        if r?.ok == true {
            resultText = "已取消预约"
            state.show("已取消预约空调", ok: true)
            reload?()
            dismiss()
        } else {
            let codeText = (r?.code).flatMap { $0.isEmpty ? nil : $0 } ?? "空"
            resultText = """
            取消失败：code=\(codeText) \(r?.message ?? "")
            原文：\(r?.raw ?? "-")
            """
        }
    }

    // MARK: - 时间

    private static var defaultTime: Date {
        var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        c.hour = 7; c.minute = 30
        return Calendar.current.date(from: c) ?? Date()
    }

    private static func hm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private static func wallClock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:00"
        return f.string(from: d)
    }

    private static func date(from raw: String) -> Date? {
        let tail = raw.split(separator: " ").last.map(String.init) ?? raw
        let hm = String(tail.prefix(5))
        let parts = hm.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        c.hour = h; c.minute = m
        return Calendar.current.date(from: c)
    }

    private static func taskText(_ t: JSONObject?) -> String {
        guard let t else { return "—" }
        let start = t.str("timeHour") ?? t.str("startTime") ?? "—"
        let hm = String((start.split(separator: " ").last.map(String.init) ?? start).prefix(5))
        let day = WeekPlan.label(t.str("weeks"))
        let rawTemp = t.str("airTemperature") ?? t.str("temperature") ?? ""
        let temp = Int(rawTemp.filter(\.isNumber)) ?? 0
        return "\(hm) · \(day)" + (temp > 0 ? " · \(temp)°" : "")
    }
}
