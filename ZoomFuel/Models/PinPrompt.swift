import Foundation

/// 服务端要求控车密码时的上下文：记住原指令与原始参数，输完密码带 pin 重发。
/// params 和 jsonParams 都要留着——预约空调/预约充电这类指令的业务参数走
/// jsonParams，只带 params 重发等于把参数丢掉，服务端必然回参数错误。
struct PinPrompt: Identifiable {
    let id = UUID()
    let command: String
    let params: [String: String]
    var jsonParams: [String: Any] = [:]
    /// 服务端原文（例如「请输入控车密码」「控车码校验失败」）
    let message: String
}
