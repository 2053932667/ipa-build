import Foundation

/// 接口常量。全部来自反编译产物，已实车验证。
enum Identity {
    /// 车厂域（车况、车控、手册、OTA）
    static let iovBase = "https://m.iov.changan.com.cn"
    /// 社区域（账号、积分、签到、活动）
    static let communityBase = "https://appapi.changan-mazda.com.cn"

    static let vcsAppId = "chang-ma"
    static let clientId = "app"
    static let clientSecret = "app"

    /// 社区请求签名盐
    static let signSalt = "PmBabqXi8dUgYOh7cR1TGCpWiLvcKMQKbs4kEMhbqUWInsv1uh4W+PkNQTVs1P4yhCJubzUw2OG5TjvjyMQIDAQAB"

    /// 数字钥匙 app id（本仓库未启用数字钥匙，保留常量备查）
    static let dkAppId = "com.cma.yuemaxk"

    /// OAEP 明文上限 = 密钥字节数 - 66
    static func oaepLimit(keyBits: Int) -> Int { keyBits / 8 - 66 }
}