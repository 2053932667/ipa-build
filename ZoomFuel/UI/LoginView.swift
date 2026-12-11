import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var state: AppState
    @State private var phone = ""
    @State private var code = ""
    @State private var countdown = 0
    @State private var timer: Timer?

    private var canSend: Bool { phone.count == 11 && countdown == 0 && !state.loginBusy }
    private var canLogin: Bool { phone.count == 11 && code.count >= 4 && !state.loginBusy }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // 车头线稿（来自 APK 资源）
                Image("hero_line")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 190)
                    .opacity(0.9)
                    .padding(.top, 40)

                VStack(alignment: .leading, spacing: 6) {
                    Text("ZoomFuel")
                        .font(Theme.title(30))
                        .foregroundStyle(Theme.text)
                    Text("长安马自达 EZ-60 · 第三方客户端")
                        .font(Theme.body(13))
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)

                ZoomCard(padding: 18) {
                    VStack(spacing: 14) {
                        field(icon: "phone", placeholder: "手机号", text: $phone, keyboard: .numberPad)

                        HStack(spacing: 10) {
                            field(icon: "number", placeholder: "短信验证码", text: $code, keyboard: .numberPad)
                            Button(countdown > 0 ? "\(countdown)s" : "获取验证码") {
                                send()
                            }
                            .font(Theme.caption(13))
                            .foregroundStyle(canSend ? Theme.accent : Theme.textTertiary)
                            .frame(width: 92, height: 46)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Theme.cardHi)
                            )
                            .disabled(!canSend)
                        }
                    }
                }
                .padding(.top, 22)

                Button {
                    Task { await state.login(phone: phone, code: code) }
                } label: {
                    if state.loginBusy {
                        ProgressView().tint(.white)
                    } else {
                        Text("登录")
                    }
                }
                .buttonStyle(ZoomPrimaryButtonStyle())
                .disabled(!canLogin)
                .opacity(canLogin ? 1 : 0.45)
                .padding(.top, 18)

                Text("登录即表示使用你自己的车主账号。App 不保存密码，只保存 token。")
                    .font(Theme.caption(11))
                    .foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 16)

                Text("首次启动会立刻弹出「是否允许使用网络/无线数据」，点允许即可；之后发送验证码不会再被拦。")
                    .font(Theme.caption(10))
                    .foregroundStyle(Theme.textTertiary.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)

                Spacer(minLength: 40)
            }
            .padding(.horizontal, 22)
        }
        .screenBackground()
    }

    private func field(icon: String, placeholder: String, text: Binding<String>,
                       keyboard: UIKeyboardType) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
            TextField("", text: text, prompt: Text(placeholder).foregroundColor(Theme.textTertiary))
                .keyboardType(keyboard)
                .font(Theme.body(16))
                .foregroundStyle(Theme.text)
                .textInputAutocapitalization(.never)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardHi)
        )
    }

    private func send() {
        Task { await state.sendSms(phone) }
        countdown = 60
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            countdown -= 1
            if countdown <= 0 { t.invalidate() }
        }
    }
}