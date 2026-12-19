import SwiftUI

struct GuardView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var level: Int = 1

    private var on: Bool { state.vehicle?.sentryOn ?? false }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ZoomCard {
                        VStack(spacing: 14) {
                            HStack(spacing: 12) {
                                Image(systemName: "eye.fill")
                                    .font(.system(size: 26))
                                    .foregroundStyle(on ? Theme.energy : Theme.textTertiary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(on ? "哨兵守护中" : "哨兵已关闭")
                                        .font(Theme.headline(17)).foregroundStyle(Theme.text)
                                    Text("停车后监控车辆周围，异常时记录并提醒")
                                        .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                                }
                                Spacer()
                            }
                            Toggle("开启哨兵", isOn: Binding(get: { on }, set: { newValue in
                                Task {
                                    await state.perform("setSentryMode", params: [
                                        "sendSentryModeSwitchSts": newValue ? "1" : "0",
                                        "sendSentryModeSensitivity": "\(level)",
                                    ])
                                }
                            }))
                            .font(Theme.body(14))
                            .tint(Theme.accent)
                        }
                    }

                    ZoomCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("灵敏度").font(Theme.headline(15)).foregroundStyle(Theme.text)
                            HStack(spacing: 8) {
                                ForEach(1...3, id: \.self) { i in
                                    Button(["低", "中", "高"][i - 1]) {
                                        level = i
                                        Task {
                                            await state.perform("setSentryMode", params: [
                                                "sendSentryModeSwitchSts": on ? "1" : "0",
                                                "sendSentryModeSensitivity": "\(i)",
                                            ])
                                        }
                                    }
                                    .buttonStyle(ZoomChipButtonStyle(active: level == i))
                                }
                            }
                            Text("服务端字段是 sendSentryModeSwitchSts / sendSentryModeSensitivity。\n哨兵事件记录保存在手机本地（AlertStore），云端没有查询接口。")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                        }
                    }
                    Spacer(minLength: 30)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("停车守卫")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.foregroundStyle(Theme.accent)
                }
            }
        }
        .onAppear { level = min(3, max(1, state.vehicle?.sentryLevel ?? 1)) }
    }
}

struct PaintPickerView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Image(state.paint.asset)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 150)

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2),
                              spacing: 10) {
                        ForEach(Paint.allCases) { paint in
                            Button {
                                state.setPaint(paint.rawValue)
                            } label: {
                                VStack(spacing: 6) {
                                    Image(paint.asset)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(height: 62)
                                    HStack(spacing: 6) {
                                        Circle().fill(paint.color)
                                            .frame(width: 10, height: 10)
                                            .overlay(Circle().stroke(Theme.stroke, lineWidth: 0.5))
                                        Text(paint.name)
                                            .font(Theme.caption(12))
                                            .foregroundStyle(state.paint == paint ? Theme.accent : Theme.textSecondary)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(8)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Theme.card)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .stroke(state.paint == paint ? Theme.accent.opacity(0.7) : Theme.stroke,
                                                        lineWidth: 1)
                                        )
                                )
                            }
                        }
                    }

                    Text("8 张渲染图与色号均取自 APK 资源（PaintId）。车漆只是外观，不影响任何接口。")
                        .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                    Spacer(minLength: 20)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("车漆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.foregroundStyle(Theme.accent)
                }
            }
        }
    }
}