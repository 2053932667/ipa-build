import SwiftUI

struct MeTabView: View {
    @EnvironmentObject private var state: AppState
    @State private var showPaint = false
    @State private var signing = false

    private var creds: Credentials { state.creds }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    profileCard
                    pointsCard
                    rowsA
                    rowsB
                    Text("ZoomFuel · 逆向自 net.neet.zoom 0.1.55\n仅限本人车辆使用")
                        .font(Theme.caption(10))
                        .foregroundStyle(Theme.textTertiary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 8)
                    Spacer(minLength: 96)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(isPresented: $showPaint) { PaintPickerView().environmentObject(state) }
        .task {
            if !state.tokenless {
                await state.refreshSignin()
                await state.refreshPoints()
                await state.loadOta()
            }
        }
    }

    private var profileCard: some View {
        ZoomCard {
            HStack(spacing: 12) {
                Circle()
                    .fill(Theme.cardHi)
                    .frame(width: 52, height: 52)
                    .overlay(
                        Text(String(creds.modelName.isEmpty ? "EZ-60".prefix(1) : creds.modelName.prefix(1)))
                            .font(Theme.headline(20)).foregroundStyle(Theme.text)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(creds.modelName.isEmpty ? "EZ-60" : creds.modelName)
                        .font(Theme.headline(16)).foregroundStyle(Theme.text)
                    Text(creds.plate.isEmpty ? "未登录" : creds.plate)
                        .font(Theme.caption(12)).foregroundStyle(Theme.textSecondary)
                    Text(creds.vin.isEmpty ? "—" : creds.vin)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer()
            }
        }
    }

    private var pointsCard: some View {
        ZoomCard {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(state.points ?? 0)").font(Theme.number(26)).foregroundStyle(Theme.text)
                    Text("积分").font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                Button(state.signedToday ? "已签到" : (signing ? "签到中…" : "签到")) {
                    Task { await sign() }
                }
                .buttonStyle(ZoomChipButtonStyle(active: state.signedToday))
                .disabled(state.signedToday || signing || state.tokenless)
            }
        }
    }

    private var rowsA: some View {
        ZoomCard(padding: 4) {
            VStack(spacing: 0) {
                NavigationLink { HealthView() } label: {
                    ZoomListRow(icon: "heart.text.square", title: "车辆健康",
                                subtitle: "报警位 · 故障码 · 胎压 · 电池组")
                }
                sep
                NavigationLink { MemberDayView() } label: {
                    ZoomListRow(icon: "gift", title: "会员日", subtitle: "看海报 · 报名 · 日历提醒")
                }
                sep
                NavigationLink { SceneTabView() } label: {
                    ZoomListRow(icon: "square.stack.3d.up.fill", title: "场景",
                                subtitle: "夏日速冷 · 冬日暖车 · 安心离车")
                }
                sep
                NavigationLink { OtaView() } label: {
                    ZoomListRow(icon: "arrow.down.circle", title: "系统升级",
                                subtitle: otaText)
                }
                sep
                NavigationLink { ManualView() } label: {
                    ZoomListRow(icon: "book", title: "驾驶指南", subtitle: "车主手册 · 分章节")
                }
            }
        }
    }

    private var otaText: String {
        guard let o = state.ota else { return "检查更新" }
        return o.status == 1 ? "新版本 \(o.fileSize)" : "已是最新 \(o.currentVersion)"
    }

    private var rowsB: some View {
        ZoomCard(padding: 4) {
            VStack(spacing: 0) {
                NavigationLink { ReportView() } label: {
                    ZoomListRow(icon: "chart.bar", title: "行程与月报", subtitle: "里程 · 电费估算")
                }
                sep
                Button { showPaint = true } label: {
                    ZoomListRow(icon: "paintpalette", title: "外观 · 车漆", subtitle: state.paint.name)
                }
                sep
                NavigationLink { SettingsView() } label: {
                    ZoomListRow(icon: "gearshape", title: "设置", subtitle: "账号 · 设备 · PIN")
                }
            }
        }
    }

    private var sep: some View {
        Divider().overlay(Theme.stroke).padding(.leading, 52)
    }

    private func sign() async {
        signing = true
        defer { signing = false }
        do {
            let msg = try await state.community.sign(userId: creds.userId)
            state.show(msg, ok: true)
            await state.refreshSignin()
            await state.refreshPoints()
        } catch {
            state.show("签到失败：\(error.localizedDescription)", ok: false)
        }
    }
}