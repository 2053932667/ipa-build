import Foundation

/// 设备未登记时的绑定上下文。type 是服务端要的风险类型，不是错误码本身。
struct BindPrompt: Identifiable {
    let id = UUID()
    /// "1" ← 1005 非用户常用设备；"0" ← 1004 其他设备风控
    let type: String
    let originCode: String
    let command: String

    var title: String {
        originCode == "1004" ? "需要短信验证（其他设备风控）" : "这台 iPhone 还没登记成常用设备"
    }

    var detail: String {
        "官方 App 把这台设备登记过才能控车。点「发送验证码」，收到的 6 位数字填进去，登记完这台机器以后就不用再验证了。"
    }
}