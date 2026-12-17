import Foundation

/// 预约周期（weeks）口径与 APK BatteryScheduleKt 一致：
/// 用逗号拼的「1..7」，1=周一 … 7=周日；空串服务端按每天处理。
enum WeekPlan {
    static let everyDay = "1,2,3,4,5,6,7"
    static let workDays = "1,2,3,4,5"

    static let dayNames = ["一", "二", "三", "四", "五", "六", "日"]

    /// "1,2,3,4,5,6,7" → 每天 / "1,2,3,4,5" → 工作日 / "1,2,3" → 每周一二三
    static func label(_ raw: String?) -> String {
        let w = (raw ?? "").replacingOccurrences(of: " ", with: "")
        if w.isEmpty || w == everyDay { return "每天" }
        if w == workDays { return "工作日" }
        let days = w.split(separator: ",").compactMap { Int($0) }.filter { (1...7).contains($0) }
        guard !days.isEmpty else { return "每天" }
        let names = days.sorted().map { dayNames[$0 - 1] }.joined()
        return "每周" + names
    }

    /// "1,2,4" → [1,2,4]
    static func days(from raw: String?) -> Set<Int> {
        Set((raw ?? "").split(separator: ",").compactMap { Int($0) }.filter { (1...7).contains($0) })
    }

    static func weeks(_ days: Set<Int>) -> String {
        days.sorted().map(String.init).joined(separator: ",")
    }
}
