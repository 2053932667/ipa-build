import Foundation

/// 冷启动就把「是否允许 App 使用网络」的系统弹窗提前弹掉。
///
/// iOS 的网络/无线数据授权是跟着「第一次真正发起网络请求」弹的：
/// 之前我们要等用户点「获取验证码」，那一下请求正好撞在弹窗上，
/// 于是必定先失败一次，用户点「允许」后再点一次才成功。
/// 这里在 App 启动时先打几条空请求（只是访问域名首页，不带手机号，
/// 不会发短信），失败就退避重试，直到网络真正通一次。这样弹窗在启动时
/// 就出现，等用户填完手机号时权限早就允许过了。
enum NetworkWarmup {
    private static var running = false
    private static var done = false

    static func trigger() {
        guard !running, !done else { return }
        running = true
        Task {
            let ok = await run()
            running = false
            done = ok
        }
    }

    private static func run() async -> Bool {
        // 最多试 5 次：第 1 次负责把弹窗顶出来，后面几次等用户点「允许」后恢复
        for attempt in 0..<5 {
            if await probe() { return true }
            let delay = attempt < 3 ? 1.5 : 3.0
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        return false
    }

    /// 只关心「能不能连上」，返回码是什么都无所谓
    private static func probe() async -> Bool {
        guard let url = URL(string: Identity.communityBase) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        do {
            _ = try await session.data(for: req)
            return true
        } catch {
            return false
        }
    }
}
