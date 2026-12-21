import SwiftUI

/// 电池预热（ReservationBatteryHeating）。参数完全照 APK BatteryScheduleKt.batteryHeatArgs：
/// 开启：{ active:"true", taskId, stopTime }，stopTime 是「目标时刻」，
///   目标分钟 < 当前分钟 或 差 ≤ 20 分钟 → 算次日（heatIsPast）；
/// 关闭：{ cancelReserveType:"39", taskId }，指令换成 CancelReserveBatteryHeating。
struct BatteryHeatView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    var task: JSONObject?
    var reload: (() -> Void)?

    @State private var time = BatteryHeatView.defaultTime
    @State private var sending = false
    @State private var resultText = ""
    @State private var loaded = false

    private var taskId: String { task?.str("taskId") ?? task?.str("id") ?? "" }
    private var on: Bool {
        guard let t = task else { return false }
        return AppState.isTaskActive(t)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ZoomCard {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("电池预热").font(Theme.headline(15)).foregroundStyle(Theme.text)
                            Text(on ? "车上已有预热预约，应用后会覆盖时间" : "到点前把电池加热到最佳温度，冬天充电更快")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)

                            DatePicker("预热时刻", selection: $time, displayedComponents: .hourAndMinute)
                                .font(Theme.body(14))
                                .tint(Theme.accent)

                            Text("到点前开始预热，结束时间按该时刻下发。差 20 分钟内或已过点会顺延到次日。")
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

                    SpinnerButton(title: "开启预热",
                                  busy: sending,
                                  enabled: !state.controlBusy) {
                        Task { await apply() }
                    }

                    if on {
                        Button("关闭预热") { Task { await cancel() } }
                            .buttonStyle(ZoomGhostButtonStyle())
                            .disabled(sending || state.controlBusy)
                    }

                    Text("下发后会再读一次 /control/battery-heating-tasks 确认。")
                        .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)

                    Spacer(minLength: 30)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("电池预热")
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
        if let raw = t.str("timeHour") ?? t.str("stopTime"), let d = Self.date(from: raw) {
            time = d
        }
    }

    private func apply() async {
        sending = true; defer { sending = false }
        let json: [String: Any] = [
            "active": "true",
            "taskId": taskId,
            "stopTime": Self.wallClock(time, nextDay: Self.heatIsPast(time)),
        ]
        let sent = await state.perform("ReservationBatteryHeating", jsonParams: json)
        guard let sent, sent.ok else {
            resultText = "下发失败：code=\(sent?.code ?? "-") \(sent?.message ?? "")"
            return
        }
        var rows: [JSONObject] = []
        for delay in [0.6, 1.6] as [Double] {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            rows = await state.activeTasks("battery-heating")
            if !rows.isEmpty { break }
        }
        if rows.isEmpty {
            resultText = "服务端回了成功（task=\(sent.taskId ?? "-")），但预热列表仍为空。stopTime=\(json["stopTime"] ?? "") taskId=\(taskId.isEmpty ? "空" : taskId)"
            state.show("已下发，但没查到预热任务", ok: false)
        } else {
            resultText = "已开启预热：\(Self.taskText(rows.first))"
            state.show("电池预热已开启", ok: true)
            reload?()
            dismiss()
        }
    }

    private func cancel() async {
        sending = true; defer { sending = false }
        let json: [String: Any] = ["cancelReserveType": "39", "taskId": taskId]
        let r = await state.perform("CancelReserveBatteryHeating", jsonParams: json)
        if r?.ok == true {
            state.show("已关闭电池预热", ok: true)
            reload?()
            dismiss()
        } else {
            resultText = "关闭失败：code=\(r?.code ?? "-") \(r?.message ?? "")"
        }
    }

    // MARK: - 时间工具

    private static var defaultTime: Date {
        var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        c.hour = 7; c.minute = 0
        return Calendar.current.date(from: c) ?? Date()
    }

    private static func hm(_ d: Date) -> (h: Int, m: Int) {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return (c.hour ?? 0, c.minute ?? 0)
    }

    /// 目标分钟 < 现在 或 差 ≤ 20 分钟 → 次日
    static func heatIsPast(_ d: Date) -> Bool {
        let (h, m) = hm(d)
        let target = h * 60 + m
        let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let cur = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        return target < cur || target - cur <= 20
    }

    static func wallClock(_ d: Date, nextDay: Bool) -> String {
        var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let (h, m) = hm(d)
        if nextDay {
            let base = Calendar.current.date(from: c) ?? Date()
            let next = Calendar.current.date(byAdding: .day, value: 1, to: base) ?? base
            c = Calendar.current.dateComponents([.year, .month, .day], from: next)
        }
        c.hour = h; c.minute = m; c.second = 0
        let date = Calendar.current.date(from: c) ?? Date()
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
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
        let raw = t.str("timeHour") ?? t.str("stopTime") ?? "—"
        let hm = String((raw.split(separator: " ").last.map(String.init) ?? raw).prefix(5))
        return hm.isEmpty ? "已设置" : hm
    }
}
