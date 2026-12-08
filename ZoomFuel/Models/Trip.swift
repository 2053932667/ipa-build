import Foundation

/// 一次行程。APK 用 Room 的 TripEntity 本地累积，云端没有按次行程接口，
/// 这里同样在本地按 totalOdometer 增量累积，口径与 App 一致。
struct Trip: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var start: Date
    var end: Date
    var km: Double
    var startSoc: Int
    var endSoc: Int

    /// 电耗估算：电池按 66kWh 算，SOC 差值 × 容量 ÷ 里程
    var kwhPer100: Double? {
        let dSoc = Double(startSoc - endSoc)
        guard km > 1, dSoc > 0 else { return nil }
        return dSoc / 100 * 66 / km * 100
    }

    var dayLabel: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: start)
    }
}