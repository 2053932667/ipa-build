import SwiftUI

/// 预约空调（ReserveCycleOpenAir）。字段口径参照预约充电（APK 的预约任务都是同一套：
/// active / timeHour / weeks / startTime / taskId），温度用 temperature。
/// 若服务端回参数错误，把回执发我，我按 APK 的 reserveOpenAirArgs 再对。
struct AirScheduleView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    var task: JSONObject?
    var reload: (() -> Void)?

    @State private var time = AirScheduleView.defaultTime
    @State private var everyDay = true
    @State private var temp = 26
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
                            Text("预约空调").font(Theme.headline(15)).foregroundStyle(Theme.text)
                            Text(hasTask ? "车上已有预约空调，应用后会覆盖它" : "车上还没有预约空调，应用后新建")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)

                            DatePicker("开始时刻", selection: $time, displayedComponents: .hourAndMinute)
                                .font(Theme.body(14))
                                .tint(Theme.accent)

                            Toggle("每天重复", isOn: $everyDay).tint(Theme.accent)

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
                                  enabled: !state.controlBusy) {
                        Task { await apply() }
                    }

                    if hasTask {
                        Button("取消预约") { Task { await cancel() } }
                            .buttonStyle(ZoomGhostButtonStyle())
                            .disabled(sending || state.controlBusy)
                    }

                    Text("下发后会再读一次 /control/cyc-open-air-tasks 确认是否真的建了预约。")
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
        if let w = t.str("weeks"), !w.isEmpty { everyDay = (w == "1,2,3,4,5,6,7") }
        if let raw = t.str("temperature") ?? t.str("temp"), let n = Int(raw), (18...32).contains(n) {
            temp = n
        }
    }

    private func apply() async {
        sending = true; defer { sending = false }
        let hm = Self.hm(time)
        var json: [String: Any] = [
            "active": true,
            "timeHour": hm,
            "weeks": everyDay ? "1,2,3,4,5,6,7" : "1,2,3,4,5",
            "startTime": Self.wallClock(time),
            "temperature": temp,
        ]
        json["taskId"] = taskId   // 空串也照发

        let sent = await state.perform("ReserveCycleOpenAir", jsonParams: json)
        guard let sent, sent.ok else {
            resultText = "下发失败：code=\(sent?.code ?? "-") \(sent?.message ?? "")"
            return
        }
        let tasks = await state.taskList("cyc-open-air")
        if tasks.isEmpty {
            resultText = """
            服务端回了成功（task=\(sent.taskId ?? "-")），但预约列表仍为空 → 参数可能没被接受。
            timeHour=\(hm) startTime=\(Self.wallClock(time)) weeks=\(json["weeks"] ?? "") temperature=\(temp) taskId=\(taskId.isEmpty ? "空" : taskId)
            """
            state.show("已下发，但没查到预约任务", ok: false)
        } else {
            resultText = "已预约：\(Self.taskText(tasks.first))"
            state.show("预约空调已生效", ok: true)
            reload?()
            dismiss()
        }
    }

    private func cancel() async {
        sending = true; defer { sending = false }
        let hm = Self.hm(time)
        var json: [String: Any] = [
            "active": false,
            "timeHour": hm,
            "weeks": everyDay ? "1,2,3,4,5,6,7" : "1,2,3,4,5",
            "startTime": Self.wallClock(time),
            "temperature": temp,
        ]
        if !taskId.isEmpty { json["taskId"] = taskId }

        let r = await state.perform("CancelReserveCycleOpenAir", jsonParams: json)
        if r?.ok == true {
            resultText = "已取消预约"
            state.show("已取消预约空调", ok: true)
            reload?()
            dismiss()
        } else {
            resultText = "取消失败：code=\(r?.code ?? "-") \(r?.message ?? "")"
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
        let weeks = t.str("weeks") ?? ""
        let day = weeks == "1,2,3,4,5,6,7" ? "每天" : (weeks == "1,2,3,4,5" ? "工作日" : "每周\(weeks)")
        return "\(hm) · \(day)"
    }
}
