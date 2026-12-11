import Foundation
import SwiftUI
import AppIntents
import WidgetKit

// MARK: - 控车执行（跑在小组件扩展进程里）

final class WidgetTokenHolder: @unchecked Sendable {
    var community: String
    var car: String
    init(community: String, car: String) {
        self.community = community
        self.car = car
    }
}

enum WidgetActions {
    /// 动作 → 云端指令
    static func cloudCommand(for action: String) -> (cloud: String, label: String)? {
        switch action {
        case "lock":    return ("LockDoor", "锁车")
        case "unlock":  return ("UnLockDoor", "解锁")
        case "find":    return ("RemoteSearchCar", "寻车")
        case "climate": return ("OpenAir", "空调")
        case "window":  return ("CloseWindow", "关窗")
        default:        return nil
        }
    }

    static func run(_ action: String) async {
        guard let (cloud, label) = cloudCommand(for: action) else { return }
        var s = WidgetBridge.load()

        guard s.canControl else {
            WidgetBridge.markAction("请先打开 App 同步一次", ok: false)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.widgetKind)
            return
        }

        // ApiClient 的 tokenProvider 是 @Sendable，不能直接捕获会变的局部变量
        let holder = WidgetTokenHolder(community: s.communityToken, car: s.carToken)
        await ApiClient.shared.configure(tokenProvider: { host in
            host == .community ? holder.community : holder.car
        }, refresh: { _ in false })

        // 车控 token 只有 2 小时；超过 90 分钟先用社区 token 换一张新的
        if holder.car.isEmpty || Date().timeIntervalSince(s.carTokenAt) > 90 * 60 {
            if let fresh = try? await AuthService().carToken(vin: s.vin), !fresh.isEmpty {
                holder.car = fresh
                s.carToken = fresh
                s.carTokenAt = Date()
                WidgetBridge.save(s)
            }
        }
        let car = holder.car

        var params: [String: String] = [:]
        if cloud == "OpenAir" {
            params["temperature"] = "\(Int(s.targetTemp))"
        }

        do {
            let resp = try await ControlService().send(cloud: cloud,
                                                      params: params,
                                                      token: car,
                                                      carId: s.carId,
                                                      phone: s.phone,
                                                      deviceId: s.deviceId)
            guard resp.ok, let tid = resp.taskId else {
                WidgetBridge.markAction("\(label)失败：\(resp.message)", ok: false)
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.widgetKind)
                return
            }
            // 等一小会儿拿终态，顺便把锁状态乐观更新掉（小组件刷新要等 App 下次同步）
            let r = await ControlService().waitResult(taskId: tid, token: car,
                                                      carId: s.carId, timeout: 12)
            let ok = r.ok || r.code == "1015"
            if ok {
                if cloud == "LockDoor" { s.locked = true }
                if cloud == "UnLockDoor" { s.locked = false }
                s.updatedAt = Date()
                WidgetBridge.save(s)
                WidgetBridge.markAction("\(label)已执行", ok: true)
            } else {
                WidgetBridge.markAction("\(label)未确认：\(r.message)", ok: false)
            }
        } catch {
            WidgetBridge.markAction("\(label)失败：网络未连通", ok: false)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.widgetKind)
    }
}

// MARK: - 四个按钮

struct LockCarIntent: AppIntent {
    static var title: LocalizedStringResource = "锁车"
    func perform() async throws -> some IntentResult {
        await WidgetActions.run("lock")
        return .result()
    }
}

struct UnlockCarIntent: AppIntent {
    static var title: LocalizedStringResource = "解锁"
    func perform() async throws -> some IntentResult {
        await WidgetActions.run("unlock")
        return .result()
    }
}

struct ClimateIntent: AppIntent {
    static var title: LocalizedStringResource = "开空调"
    func perform() async throws -> some IntentResult {
        await WidgetActions.run("climate")
        return .result()
    }
}

struct FindCarIntent: AppIntent {
    static var title: LocalizedStringResource = "寻车"
    func perform() async throws -> some IntentResult {
        await WidgetActions.run("find")
        return .result()
    }
}

// MARK: - 入口

@main
struct ZoomFuelWidgetBundle: WidgetBundle {
    var body: some Widget {
        ZoomFuelQuickWidget()
    }
}