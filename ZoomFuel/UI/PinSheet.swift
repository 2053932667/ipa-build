import SwiftUI

/// 控车密码输入。布局对齐官方 App 的 6 位数字键盘：
/// 标题 + 提示 + 6 个圆点 + 0~9 数字键盘 + 忘记密码说明。
struct PinSheet: View {
    @EnvironmentObject private var state: AppState
    let prompt: PinPrompt
    @State private var digits = ""
    @State private var wrong = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "", "0", "⌫"]

    var body: some View {
        VStack(spacing: 0) {
            // 顶部
            VStack(spacing: 8) {
                HStack {
                    Button("取消") { state.pinPrompt = nil; state.show("已取消，指令未下发", ok: false) }
                        .font(Theme.caption(13))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text("控车密码").font(Theme.headline(16)).foregroundStyle(Theme.text)
                    Spacer()
                    // 占位保持标题居中
                    Text("取消").font(Theme.caption(13)).foregroundStyle(.clear)
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)

                Text(prompt.message.isEmpty ? "请输入 6 位控车密码" : prompt.message)
                    .font(Theme.caption(12))
                    .foregroundStyle(wrong ? Theme.danger : Theme.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            // 圆点
            HStack(spacing: 16) {
                ForEach(0..<6, id: \.self) { i in
                    Circle()
                        .fill(i < digits.count ? Theme.text : Color.clear)
                        .frame(width: 13, height: 13)
                        .overlay(
                            Circle().stroke(i < digits.count ? Color.clear : Theme.stroke, lineWidth: 1.2)
                        )
                }
            }
            .padding(.vertical, 26)
            .frame(maxWidth: .infinity)

            // 键盘
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(keys, id: \.self) { key in
                    if key.isEmpty {
                        Color.clear.frame(height: 58)
                    } else {
                        Button { tap(key) } label: {
                            Text(key)
                                .font(.system(size: key == "⌫" ? 20 : 24, weight: .medium, design: .rounded))
                                .foregroundStyle(Theme.text)
                                .frame(maxWidth: .infinity)
                                .frame(height: 58)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(key == "⌫" ? Color.clear : Theme.cardHi)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 24)

            Spacer(minLength: 10)

            Text("忘记密码？控车密码只能在官方 App 里重设，本机记住的密码可在「我 → 设置」里清除。")
                .font(Theme.caption(11))
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        .background(Theme.bg.ignoresSafeArea())
        .presentationDetents([.height(560)])
        .presentationBackground(Theme.bg)
        .presentationDragIndicator(.hidden)
        .onChange(of: state.pinPrompt?.id) { _, _ in
            // 同一面板复用：换指令或重试时清空输入
            digits = ""
            wrong = false
        }
    }

    private func tap(_ key: String) {
        if key == "⌫" {
            if !digits.isEmpty { digits.removeLast() }
            wrong = false
            return
        }
        guard digits.count < 6 else { return }
        digits += key
        wrong = false
        if digits.count == 6 {
            let p = digits
            Task { @MainActor in
                let ok = await state.submitPin(p)
                if !ok {
                    digits = ""
                    wrong = true
                }
            }
        }
    }
}