import SwiftUI

@main
struct ZoomFuelApp: App {
    @StateObject private var state = AppState.shared

    init() {
        // 冷启动先申请网络权限，别等用户点「获取验证码」时才弹窗
        NetworkWarmup.trigger()
    }

    var body: some Scene {
        WindowGroup {
            RootGate()
                .environmentObject(state)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                // 桌面小组件：zoomfuel://quick?do=lock / unlock / find / climate / window
                .onOpenURL { url in state.handleDeepLink(url) }
        }
    }
}

struct RootGate: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if state.creds.isLoggedIn {
                RootTabView()
                    .transition(.opacity)
                    // 服务端要控车密码时，从 Tab 根视图弹数字键盘（与上面的登记面板互不干扰）
                    .sheet(item: $state.pinPrompt) { prompt in
                        PinSheet(prompt: prompt).environmentObject(state)
                    }
            } else {
                LoginView()
            }
            if let toast = state.toast {
                VStack {
                    Spacer()
                    ToastView(text: toast.text, ok: toast.ok)
                        .padding(.bottom, 96)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: toast.text)
            }
        }
        // 1005/1004 时全局弹登记面板，任何页面触发都能接上
        .sheet(item: $state.bindPrompt) { prompt in
            BindSheet(prompt: prompt).environmentObject(state)
        }
        // 每次回到 App 都补一次网络预热（上次没连上时不重复弹窗，只重试）
        .onAppear { NetworkWarmup.trigger() }
    }
}