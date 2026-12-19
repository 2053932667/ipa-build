import SwiftUI

/// 1005/1004 设备登记面板。登记成功后 AppState 会自动重放被拦下的那条指令。
struct BindSheet: View {
    @EnvironmentObject private var state: AppState
    let prompt: BindPrompt
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "iphone.badge.exclamationmark")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.warn)
                Text(prompt.title).font(Theme.headline(16)).foregroundStyle(Theme.text)
                Spacer()
            }

            Text(prompt.detail)
                .font(Theme.caption(12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            ZoomCard(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("设备号").font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                    Text(state.creds.deviceId)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.text)
                    Text("登记后服务端记住这台设备，以后不用再验证。换手机或重装换 Bundle ID 会变。")
                        .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                }
            }

            HStack(spacing: 8) {
                TextField("", text: $code,
                          prompt: Text("6 位短信验证码").foregroundColor(Theme.textTertiary))
                    .keyboardType(.numberPad)
                    .font(Theme.headline(16))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 14)
                    .frame(height: 50)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.cardHi))

                Button(state.bindSending ? "…" : "发送") {
                    Task { await state.sendBindSms() }
                }
                .buttonStyle(ZoomGhostButtonStyle())
                .frame(width: 84)
                .disabled(state.bindSending)
            }

            Button(state.bindSending ? "处理中…" : "确认登记") {
                Task { await state.submitBind(code: code.trimmingCharacters(in: .whitespaces)) }
            }
            .buttonStyle(ZoomPrimaryButtonStyle())
            .disabled(state.bindSending || code.count < 4)

            Button("稍后再说") { state.bindPrompt = nil }
                .font(Theme.caption(12))
                .foregroundStyle(Theme.textTertiary)
                .frame(maxWidth: .infinity)

            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg.ignoresSafeArea())
        .presentationDetents([.height(460)])
        .presentationBackground(Theme.bg)
        .presentationDragIndicator(.visible)
    }
}