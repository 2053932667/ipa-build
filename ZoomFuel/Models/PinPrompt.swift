import Foundation

/// 服务端要求控车密码时的上下文：记住原指令，输完密码带 pin 重发。
struct PinPrompt: Identifiable {
    let id = UUID()
    let command: String
    let params: [String: String]
    /// 服务端原文（例如「请输入控车密码」「控车码校验失败」）
    let message: String
}