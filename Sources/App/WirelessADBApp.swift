import SwiftUI

@main
struct WirelessADBApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .onChange(of: scenePhase) { phase in
                    switch phase {
                    case .background:
                        model.enterBackground()
                    case .active:
                        model.enterForeground()
                    default:
                        break
                    }
                }
        }
    }
}
