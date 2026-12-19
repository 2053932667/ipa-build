import Foundation

/// 网络层。车厂域只加 `vcs-app-id`，社区域走签名头 + Bearer。
actor ApiClient {
    static let shared = ApiClient()

    enum Host { case iov, community }

    private let session: URLSession
    /// 由 AppState 注入，避免网络层反向依赖 UI 层
    private var tokenProvider: (@Sendable (Host) -> String?)?
    private var refreshHandler: (@Sendable (Host) async -> Bool)?

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 90
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: cfg)
    }

    func configure(tokenProvider: @escaping @Sendable (Host) -> String?,
                   refresh: @escaping @Sendable (Host) async -> Bool) {
        self.tokenProvider = tokenProvider
        self.refreshHandler = refresh
    }

    // MARK: - 入口

    func get(_ path: String, query: [String: String] = [:], host: Host = .iov) async throws -> JSONObject {
        try await send(path, method: "GET", query: query, host: host)
    }

    func postForm(_ path: String, fields: [String: String], host: Host = .iov) async throws -> JSONObject {
        try await send(path, method: "POST", form: fields, host: host)
    }

    func postJSON(_ path: String, body: JSONObject, host: Host = .iov) async throws -> JSONObject {
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await send(path, method: "POST", jsonBody: data, host: host)
    }

    // MARK: - 实现

    private func send(_ path: String,
                      method: String,
                      query: [String: String] = [:],
                      form: [String: String]? = nil,
                      jsonBody: Data? = nil,
                      host: Host,
                      retried: Bool = false) async throws -> JSONObject {
        let base = host == .iov ? Identity.iovBase : Identity.communityBase
        var comps = URLComponents(string: base + path)
        if !query.isEmpty {
            comps?.queryItems = query.sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps?.url else { throw ApiError(code: nil, message: "URL 构造失败") }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")

        if host == .community {
            let token = tokenProvider?(.community)
            for (k, v) in Signer.communityHeaders(token: token) {
                req.setValue(v, forHTTPHeaderField: k)
            }
        } else {
            if !path.contains("/api/dk/") {
                req.setValue(Identity.vcsAppId, forHTTPHeaderField: "vcs-app-id")
            }
        }

        if let f = form {
            req.setValue("application/x-www-form-urlencoded; charset=utf-8",
                         forHTTPHeaderField: "Content-Type")
            req.httpBody = f.map { "\(escape($0.key))=\(escape($0.value))" }
                .joined(separator: "&").data(using: .utf8)
        } else if let j = jsonBody {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = j
        }

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        // token 过期：刷新一次后重放（对应 TokenRefreshInterceptor / MmsTokenRefresh）
        if (status == 401 || status == 403) && !retried, let refresh = refreshHandler {
            if await refresh(host) {
                return try await send(path, method: method, query: query, form: form,
                                      jsonBody: jsonBody, host: host, retried: true)
            }
        }

        guard let obj = try? JSONSerialization.jsonObject(with: data) as? JSONObject else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw ApiError(code: "\(status)", message: "响应不是 JSON：\(text.prefix(120))")
        }
        if codeString(obj) == "46000", !retried, let refresh = refreshHandler {
            if await refresh(host) {
                return try await send(path, method: method, query: query, form: form,
                                      jsonBody: jsonBody, host: host, retried: true)
            }
        }
        return obj
    }

    private func escape(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}