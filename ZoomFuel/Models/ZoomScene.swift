import Foundation

/// 场景步骤：指令 + 参数 + 执行后等待秒数（对应 SceneStep(cmd, args, delayMs)）
struct SceneStep: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var command: String
    var params: [String: String] = [:]
    /// 秒。App 里是 delayMs，夏天开窗要等 30 秒才有意义
    var wait: Int = 3
}

struct ZoomScene: Identifiable, Codable, Hashable {
    var id = UUID()
    var key: String
    var label: String
    var desc: String
    var steps: [SceneStep]
    var builtin: Bool = false
}

extension ZoomScene {
    /// 完全复刻 APK Scenes.kt 的三条预设
    static let presets: [ZoomScene] = [
        ZoomScene(key: "summer", label: "夏日速冷", desc: "先排热风再制冷", steps: [
            SceneStep(title: "开车窗", command: "OpenWindow", wait: 30),
            SceneStep(title: "关车窗", command: "CloseWindow", wait: 3),
            SceneStep(title: "空调 22°", command: "OpenAir", params: ["temperature": "22"], wait: 0),
        ], builtin: true),

        ZoomScene(key: "winter", label: "冬日暖车", desc: "空调、座椅、方向盘一起加热", steps: [
            SceneStep(title: "空调 26°", command: "OpenAir", params: ["temperature": "26"], wait: 3),
            SceneStep(title: "主驾加热 2 档", command: "SeatHeating", params: ["lfSeatStatus": "2"], wait: 3),
            SceneStep(title: "方向盘加热", command: "SteeringWheelHeating",
                      params: ["steeringWheelHeating": "0"], wait: 0),
        ], builtin: true),

        ZoomScene(key: "leave", label: "安心离车", desc: "关窗、锁车、开哨兵一条链", steps: [
            SceneStep(title: "关车窗", command: "CloseWindow", wait: 3),
            SceneStep(title: "锁车", command: "LockDoor", wait: 3),
            SceneStep(title: "开启哨兵", command: "setSentryMode",
                      params: ["sendSentryModeSwitchSts": "1"], wait: 0),
        ], builtin: true),
    ]
}

/// 场景运行状态
enum SceneRunState: Equatable {
    case idle
    case running(step: Int)
    case done
    case failed(String)

    var text: String {
        switch self {
        case .idle: return "执行"
        case .running(let i): return "执行中 · 第 \(i + 1) 步"
        case .done: return "已完成"
        case .failed(let m): return "中止 · \(m)"
        }
    }
}