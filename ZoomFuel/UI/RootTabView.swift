import SwiftUI

/// 与官方 App 底部一致：车辆 / 能量 / 我的。
/// 车控页（全部车控）从首页「控制」进入，场景页放进「我的」。
enum AppTab: String, CaseIterable, Identifiable {
    case car, energy, me

    var id: String { rawValue }
    var label: String {
        switch self {
        case .car: return "车辆"
        case .energy: return "能量"
        case .me: return "我的"
        }
    }
    var icon: String {
        switch self {
        case .car: return "car.fill"
        case .energy: return "bolt.fill"
        case .me: return "person.fill"
        }
    }
}

struct RootTabView: View {
    @EnvironmentObject private var state: AppState
    @State private var tab: AppTab = .car

    var body: some View {
        Group {
            switch tab {
            case .car: CarTabView()
            case .energy: EnergyTabView()
            case .me: MeTabView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) { tabBar }
        .screenBackground()
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    /// 官方 App 是悬浮胶囊底栏
    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { item in
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { tab = item }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.icon)
                            .font(.system(size: 15, weight: .semibold))
                        Text(item.label).font(Theme.caption(10))
                    }
                    .foregroundStyle(tab == item ? Theme.accentSoft : Theme.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(tab == item ? Theme.cardHi : Color.clear)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(tab == item ? Theme.stroke : Color.clear, lineWidth: 1)
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Theme.bg.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Theme.stroke, lineWidth: 0.8)
                )
        )
        .padding(.horizontal, 40)
        .padding(.bottom, 6)
    }
}
