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
        case "trunk":   return ("OpenTrunk", "打开尾门")
        default:        return nil
        }
    }

    static func run(_ action: String) async {
        guard let (cloud, label) = cloudCommand(for: action) else { return }
        // 先亮「转圈」，让组件立刻知道这条指令正在执行
        WidgetBridge.markBusy(action)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.widgetKind)
        defer {
            WidgetBridge.markBusy("")
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.widgetKind)
        }
        var s = WidgetBridge.load()
        var params: [String: String] = [:]
        if cloud == "OpenAir" {
            let t = s.targetTemp > 0 ? s.targetTemp : 24
            params["temperature"] = "\(Int(t))"
        }

        // ① 主通道：自己的中转服务器（凭据在服务端，不依赖 App Group，共享证书也能用）
        let r = await Relay.send(cloud, params: params)
        if !["net", "http", "local"].contains(r.code) {
            if r.ok {
                if cloud == "LockDoor" { s.locked = true }
                if cloud == "UnLockDoor" { s.locked = false }
                s.updatedAt = Date()
                WidgetBridge.save(s)
            }
            WidgetBridge.markAction("\(label)：\(r.message)", ok: r.ok)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.widgetKind)
            return
        }

        // ② 中转不可达：有共享容器时回落到本机直连长安云（需要 App Group 里的 token）
        guard s.canControl else {
            WidgetBridge.markAction("中转不可达：\(r.message)", ok: false)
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
            let res = await ControlService().waitResult(taskId: tid, token: car,
                                                        carId: s.carId, timeout: 12)
            let ok = res.ok || res.code == "1015"
            if ok {
                if cloud == "LockDoor" { s.locked = true }
                if cloud == "UnLockDoor" { s.locked = false }
                s.updatedAt = Date()
                WidgetBridge.save(s)
                WidgetBridge.markAction("\(label)已执行", ok: true)
            } else {
                WidgetBridge.markAction("\(label)未确认：\(res.message)", ok: false)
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


// MARK: - 单键解闭锁 / 尾门（和主页一致）

struct ToggleLockIntent: AppIntent {
    static var title: LocalizedStringResource = "解闭锁"
    func perform() async throws -> some IntentResult {
        let s = WidgetBridge.load()
        await WidgetActions.run(s.locked == true ? "unlock" : "lock")
        return .result()
    }
}

struct TrunkIntent: AppIntent {
    static var title: LocalizedStringResource = "打开尾门"
    func perform() async throws -> some IntentResult {
        await WidgetActions.run("trunk")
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