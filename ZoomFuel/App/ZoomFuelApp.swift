import SwiftUI

@main
struct ZoomFuelApp: App {
    @StateObject private var state = AppState.shared

    var body: some Scene {
        WindowGroup {
            RootGate()
                .environmentObject(state)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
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
    }
}