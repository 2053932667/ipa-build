import SwiftUI

/// 车漆。8 张渲染图直接从 APK 资源里取出（透明底），文件名与 App 内部一致。
enum Paint: String, CaseIterable, Identifiable {
    case white, whiteBt, redBt, moonBt, blueBt, steel, black, purple

    var id: String { rawValue }

    var name: String {
        switch self {
        case .white, .whiteBt: return "珠光白"
        case .redBt: return "水晶魂动红"
        case .moonBt: return "朗月灰"
        case .blueBt: return "水天蓝"
        case .steel: return "铂钢灰"
        case .black: return "极夜黑"
        case .purple: return "星云紫"
        }
    }

    /// Assets 里的图片名
    var asset: String {
        switch self {
        case .white: return "car_white"
        case .whiteBt: return "car_white_bt"
        case .redBt: return "car_red_bt"
        case .moonBt: return "car_moon_bt"
        case .blueBt: return "car_blue_bt"
        case .steel: return "car_steel"
        case .black: return "car_black"
        case .purple: return "car_purple"
        }
    }

    /// APK 里 PaintId 的色号，用于色点
    var hex: UInt32 {
        switch self {
        case .purple: return 0xFF3B6E2E
        case .steel: return 0xFF4F5E5E
        case .black: return 0xFF14141C
        case .white, .whiteBt: return 0xFFE8E6EC
        case .blueBt: return 0xFF3C7C91
        case .moonBt: return 0xFF6E7480
        case .redBt: return 0xFFB01F3F
        }
    }

    var color: Color { Color(hex: hex) }

    /// 白/黑/灰统一用主题色描边（与 App 里 "主题色 · 白黑灰车漆统一用白/黑" 一致）
    var isNeutral: Bool {
        [.white, .whiteBt, .black, .steel, .moonBt].contains(self)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255,
            opacity: 1
        )
    }
}