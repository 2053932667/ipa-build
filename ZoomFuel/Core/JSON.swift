import Foundation

typealias JSONObject = [String: Any]

struct ApiError: LocalizedError {
    let code: String?
    let message: String
    var errorDescription: String? { message }
}

extension Dictionary where Key == String, Value == Any {
    func str(_ key: String) -> String? {
        if let v = self[key] as? String { return v.isEmpty ? nil : v }
        if let n = self[key] as? NSNumber { return n.stringValue }
        return nil
    }

    func int(_ key: String) -> Int? {
        if let n = self[key] as? NSNumber { return n.intValue }
        if let s = self[key] as? String { return Int(s) ?? Double(s).map { Int($0) } }
        return nil
    }

    func dbl(_ key: String) -> Double? {
        if let n = self[key] as? NSNumber { return n.doubleValue }
        if let s = self[key] as? String { return Double(s) }
        return nil
    }

    func arr(_ key: String) -> [JSONObject]? {
        if let a = self[key] as? [JSONObject] { return a }
        if let a = self[key] as? [Any] { return a.compactMap { $0 as? JSONObject } }
        return nil
    }

    /// 数字数组：服务端有的给 [3.29, 3.30]，有的给 ["3.29"]，统一成 Double
    func nums(_ key: String) -> [Double]? {
        guard let raw = self[key] as? [Any] else { return nil }
        let values = raw.compactMap { item -> Double? in
            if let n = item as? NSNumber { return n.doubleValue }
            if let s = item as? String { return Double(s) }
            return nil
        }
        return values.isEmpty ? nil : values
    }
}

/// 服务端把业务数据包在 data / result 里，取值前统一剥一层
func unwrap(_ obj: JSONObject) -> JSONObject {
    for k in ["data", "result", "body"] {
        if let inner = obj[k] as? JSONObject { return inner }
    }
    return obj
}

func codeString(_ obj: JSONObject) -> String {
    if let s = obj.str("code") { return s }
    if let n = obj["code"] as? NSNumber { return n.stringValue }
    return ""
}