import SwiftUI

struct ClimateView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var targetTemp: Double = 24
    @State private var loaded = false
    @State private var showAirSchedule = false
    @State private var airTask: JSONObject?
    @AppStorage("climate.lastTemp") private var lastTemp: Double = 26

    private var v: VehicleSnapshot? { state.vehicle }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    tempCard
                    scheduleCard
                    togglesCard
                    seatsCard
                    Text("同一座椅加热与通风互斥，开一个另一个自动关。前除霜参数是 2=开、1=关，和别的指令相反。")
                        .font(Theme.caption(11))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 4)
                    Spacer(minLength: 40)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("空调")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .task { airTask = await state.taskList("air").first }
        .sheet(isPresented: $showAirSchedule) {
            AirScheduleView(task: airTask, reload: {
                Task { airTask = await state.taskList("air").first }
            })
            .environmentObject(state)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            guard let v else { targetTemp = lastTemp; return }
            // 空调开着就用车上当前的设定；关着就用上次用过的温度，避免每次都跳到 32°
            if v.climateOn, (18...32).contains(v.targetTemp) {
                targetTemp = v.targetTemp
            } else if (18...32).contains(lastTemp) {
                targetTemp = lastTemp
            } else {
                targetTemp = (18...32).contains(v.targetTemp) ? v.targetTemp : 26
            }
        }
    }

    private var tempCard: some View {
        ZoomCard {
            VStack(spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(targetTemp))°").font(Theme.number(44)).foregroundStyle(Theme.text)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(v?.climateOn == true ? "运行中" : "已关闭")
                            .font(Theme.caption(12))
                            .foregroundStyle(v?.climateOn == true ? Theme.energy : Theme.textTertiary)
                        Text("车内 \(String(format: "%.0f", v?.cabinTemp ?? 0))° · 车外 \(String(format: "%.0f", v?.outsideTemp ?? 0))°")
                            .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                    }
                }

                Slider(value: $targetTemp, in: 18...32, step: 1, onEditingChanged: { editing in
                    // 只在松手时下发，避免拖动过程中连发触发 999
                    guard !editing, loaded else { return }
                    lastTemp = targetTemp
                    Task {
                        await state.perform("OpenAir", params: ["temperature": "\(Int(targetTemp))"])
                    }
                })
                .tint(Theme.accent)

                HStack(spacing: 8) {
                    SpinnerButton(title: "开空调", busy: state.isRunning("OpenAir"),
                                  enabled: state.isRunning("OpenAir") || !state.controlBusy) {
                        Task { await state.perform("OpenAir", params: ["temperature": "\(Int(targetTemp))"]) }
                    }

                    SpinnerButton(title: "关空调", tint: Theme.text, filled: false,
                                  busy: state.isRunning("CloseAir"),
                                  enabled: state.isRunning("CloseAir") || !state.controlBusy) {
                        Task { await state.perform("CloseAir") }
                    }
                }
            }
        }
    }

    /// 预约空调入口
    private var scheduleCard: some View {
        ZoomCard(padding: 4) {
            Button { showAirSchedule = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock.badge.checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.cardHi))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("预约空调").font(Theme.body(14)).foregroundStyle(Theme.text)
                        Text(scheduleText)
                            .font(Theme.caption(11))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    Spacer()
                    Text(airTask == nil ? "去设置" : "修改")
                        .font(Theme.caption(11))
                        .foregroundStyle(Theme.accent)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 10)
                .frame(height: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var scheduleText: String {
        guard let t = airTask else { return "未预约 · 可设定每日定时开空调" }
        let raw = t.str("timeHour") ?? t.str("startTime") ?? ""
        let hm = String((raw.split(separator: " ").last.map(String.init) ?? raw).prefix(5))
        let weeks = t.str("weeks") ?? ""
        let day = weeks == "1,2,3,4,5,6,7" ? "每天" : (weeks == "1,2,3,4,5" ? "工作日" : "")
        let tTemp = Int((t.str("airTemperature") ?? t.str("temperature") ?? "").filter(\.isNumber))
        return "已预约 \(hm) \(day)" + (tTemp.map { " · \($0)°" } ?? "")
    }

    private var togglesCard: some View {
        ZoomCard {
            VStack(spacing: 2) {
                toggleRow("前除霜", icon: "windshield.front.and.wiper.heat",
                          on: v?.frontDefrostOn ?? false) { on in
                    // 前除霜：2=开 1=关
                    await state.perform("OpenAir", params: ["frontDefrostStatus": on ? "2" : "1"])
                }
                Divider().overlay(Theme.stroke)
                toggleRow("后除霜", icon: "windshield.rear.and.wiper.heat",
                          on: v?.rearDefrostOn ?? false) { on in
                    await state.perform("RearDefrostCtl", params: ["openOrClose": on ? "1" : "0"])
                }
                Divider().overlay(Theme.stroke)
                toggleRow("空气净化", icon: "leaf",
                          on: v?.purifierOn ?? false) { on in
                    // 净化：0=开 1=关
                    await state.perform("OpenClosePurifier", params: ["airPurifierStatus": on ? "0" : "1"])
                }
                Divider().overlay(Theme.stroke)
                toggleRow("方向盘加热", icon: "steeringwheel",
                          on: v?.wheelHeatOn ?? false) { on in
                    // 方向盘加热：0=开 1=关
                    await state.perform("SteeringWheelHeating",
                                        params: ["steeringWheelHeating": on ? "0" : "1"])
                }
            }
        }
    }

    private func toggleRow(_ title: String, icon: String, on: Bool,
                           action: @escaping (Bool) async -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(on ? Theme.accent : Theme.textSecondary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Theme.cardHi))
            Text(title).font(Theme.body(15)).foregroundStyle(Theme.text)
            Spacer()
            Toggle("", isOn: Binding(get: { on }, set: { newValue in
                Task { await action(newValue) }
            }))
            .labelsHidden()
            .tint(Theme.accent)
        }
        .padding(.vertical, 8)
    }

    private var seatsCard: some View {
        ZoomCard {
            VStack(spacing: 12) {
                seatRow("主驾加热", value: v?.driverSeatHeat ?? 0, command: "SeatHeating", zone: "lf")
                seatRow("主驾通风", value: v?.driverSeatAir ?? 0, command: "SeatVentilation", zone: "lf")
                Divider().overlay(Theme.stroke)
                seatRow("副驾加热", value: v?.passengerSeatHeat ?? 0, command: "SeatHeating", zone: "rf")
                seatRow("副驾通风", value: v?.passengerSeatAir ?? 0, command: "SeatVentilation", zone: "rf")
            }
        }
    }

    private func seatRow(_ title: String, value: Int, command: String, zone: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(Theme.body(14)).foregroundStyle(Theme.text)
                Spacer()
                Text(value == 0 ? "关" : "\(value) 档")
                    .font(Theme.caption(12))
                    .foregroundStyle(value == 0 ? Theme.textTertiary : Theme.accent)
            }
            HStack(spacing: 8) {
                ForEach(0...3, id: \.self) { level in
                    Button {
                        Task {
                            await state.perform(command, params: ["\(zone)SeatStatus": "\(level)"])
                        }
                    } label: {
                        Text(level == 0 ? "关" : "\(level)")
                    }
                    .buttonStyle(ZoomChipButtonStyle(active: value == level))
                }
            }
        }
        .padding(.vertical, 4)
    }
}