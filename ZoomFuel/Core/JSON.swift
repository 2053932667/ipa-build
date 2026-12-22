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

/// 控车接口的「码」口径照 APK IovJsonKt：
/// 先找 code / status_code / resultCode，再看 success=true（布尔或字符串），
/// 都没有就是空串——空串说明这是服务端没按约定封装的回包，得看原文。
func controlCode(_ obj: JSONObject) -> String {
    for k in ["code", "status_code", "resultCode"] {
        if let s = obj.str(k) { return s }
    }
    if let b = obj["success"] as? Bool { return b ? "0" : "" }
    if let s = obj["success"] as? String {
        let t = s.lowercased()
        if t == "true" { return "0" }
    }
    if let n = obj["status"] as? NSNumber, n.intValue == 200 { return "0" }
    return ""
}

/// 错误文案口径照 APK IovJsonKt.errorMessage：msg / message / errorMsg，
/// 有些接口把提示塞在 data 里，一并兜住。
func controlMessage(_ obj: JSONObject) -> String? {
    for k in ["msg", "message", "errorMsg", "desc", "error"] {
        if let s = obj.str(k) { return s }
    }
    if let d = obj["data"] as? JSONObject {
        for k in ["msg", "message", "errorMsg"] {
            if let s = d.str(k) { return s }
        }
    }
    return nil
}

/// 回包原文（排序后压成一行，供「控件调试」和失败提示展示）
func rawJSON(_ obj: JSONObject, limit: Int = 600) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8) else { return "" }
    return text.count > limit ? String(text.prefix(limit)) + "…" : text
}