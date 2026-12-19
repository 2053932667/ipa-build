import SwiftUI

/// 行程列表：本地按 totalOdometer 增量累积（APK 里同样是本地 Room 表）
struct TripsView: View {
    @EnvironmentObject private var state: AppState
    @State private var confirmClear = false

    private var v: VehicleSnapshot? { state.vehicle }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                summary
                if state.trips.isEmpty {
                    ZoomCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("还没有记录到行程").font(Theme.headline(15)).foregroundStyle(Theme.text)
                            Text("行程靠每次同步车况时的总里程增量攒出来（与 APK 的本地累计一致）。停一晚再打开，或者跑一段路后下拉刷新，这里就会出现一条。")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                } else {
                    ForEach(state.trips) { trip in
                        ZoomCard {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(trip.dayLabel)
                                        .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                                        Text(String(format: "%.1f", trip.km))
                                            .font(Theme.number(20)).foregroundStyle(Theme.text)
                                        Text("km").font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text("\(trip.startSoc)% → \(trip.endSoc)%")
                                        .font(Theme.caption(12)).foregroundStyle(Theme.textSecondary)
                                    Text(trip.kwhPer100.map { String(format: "%.1f kWh/100km", $0) } ?? "无电耗数据")
                                        .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                                }
                            }
                        }
                    }
                    Button("清空本地行程记录") { confirmClear = true }
                        .buttonStyle(ZoomGhostButtonStyle())
                        .padding(.top, 4)
                }
                Spacer(minLength: 30)
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("行程")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("清空后无法恢复", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { state.clearTrips() }
            Button("取消", role: .cancel) {}
        }
    }

    private var summary: some View {
        ZoomCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("总里程").font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                Text(String(format: "%.1f km", v?.odometer ?? 0))
                    .font(Theme.number(28)).foregroundStyle(Theme.text)
                HStack(spacing: 8) {
                    StatPill(label: "本月里程",
                             value: String(format: "%.1f km", state.tripsThisMonth.km),
                             tint: Theme.energy)
                    StatPill(label: "本月次数",
                             value: "\(state.tripsThisMonth.count) 次")
                    StatPill(label: "本月电耗",
                             value: String(format: "%.0f kWh", state.tripsThisMonth.kwh))
                }
            }
        }
    }
}