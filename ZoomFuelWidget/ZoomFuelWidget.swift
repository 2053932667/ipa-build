import SwiftUI
import WidgetKit

// MARK: - 主题（小组件是独立进程，不能引用主 App 的 Theme）

enum WTheme {
    static let bg = Color(red: 11 / 255, green: 12 / 255, blue: 14 / 255)
    static let card = Color(red: 23 / 255, green: 24 / 255, blue: 29 / 255)
    static let cardHi = Color(red: 31 / 255, green: 32 / 255, blue: 38 / 255)
    static let text = Color(red: 242 / 255, green: 243 / 255, blue: 245 / 255)
    static let sub = Color(red: 154 / 255, green: 160 / 255, blue: 170 / 255)
    static let accent = Color(red: 225 / 255, green: 53 / 255, blue: 74 / 255)
    static let green = Color(red: 76 / 255, green: 200 / 255, blue: 140 / 255)
    static let amber = Color(red: 235 / 255, green: 178 / 255, blue: 76 / 255)
}

// MARK: - 快捷动作定义

struct QuickAction: Identifiable {
    let id: String        // lock / unlock / find / climate / window
    let title: String
    let icon: String
    let tint: Color
}

let quickActions: [QuickAction] = [
    .init(id: "unlock",  title: "解锁", icon: "lock.open.fill",                tint: WTheme.text),
    .init(id: "lock",    title: "锁车", icon: "lock.fill",                     tint: WTheme.text),
    .init(id: "climate", title: "空调", icon: "snowflake",                      tint: WTheme.accent),
    .init(id: "find",    title: "寻车", icon: "dot.radiowaves.left.and.right",  tint: WTheme.text),
]

// MARK: - Timeline

struct QuickEntry: TimelineEntry {
    let date: Date
    let state: WidgetCarState
}

struct QuickProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickEntry {
        var s = WidgetCarState()
        s.soc = 88; s.evRange = 172; s.fuelLiters = 33; s.fuelRange = 657; s.locked = true
        return QuickEntry(date: .now, state: s)
    }

    func getSnapshot(in context: Context, completion: @escaping (QuickEntry) -> Void) {
        WidgetBridge.beat()
        completion(QuickEntry(date: .now, state: WidgetBridge.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickEntry>) -> Void) {
        WidgetBridge.beat()
        let entry = QuickEntry(date: .now, state: WidgetBridge.load())
        // 车况由 App 主动 push 刷新；这里只做个兜底，15 分钟看一次
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - 小组件

struct ZoomFuelQuickWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetBridge.widgetKind, provider: QuickProvider()) { entry in
            WidgetQuickView(entry: entry)
                .containerBackground(WTheme.bg, for: .widget)
                .widgetURL(URL(string: "zoomfuel://home"))
        }
        .configurationDisplayName("快捷控车")
        .description("看到电量续航，点一下就解锁/锁车/开空调，不用打开 App。")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

struct WidgetQuickView: View {
    let entry: QuickEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            // 扩展进程自己判断 App Group：读不到共享容器时给一张明确的提示卡，
            // 而不是让用户对着一块空白猜（r37 就是空白，什么信息都没有）
            if !WidgetBridge.groupAvailable {
                NoSharedView()
            } else {
                switch family {
                case .systemMedium: MediumView(entry: entry)
                default: SmallView(entry: entry)
                }
            }
        }
    }
}

/// 共享容器不可用时的兜底页：不留白，说清原因 + 引导打开 App
private struct NoSharedView: View {
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: "car.side.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(WTheme.accent)
            Text("小组件读不到车况")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(WTheme.text)
            Text("App Group 未生效 · 点此打开 App")
                .font(.system(size: 9))
                .foregroundStyle(WTheme.sub)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 状态块

private struct LockBadge: View {
    let locked: Bool?

    var body: some View {
        let (text, icon, color): (String, String, Color) = {
            switch locked {
            case .some(true):  return ("已锁", "lock.fill", WTheme.green)
            case .some(false): return ("未锁", "lock.open.fill", WTheme.amber)
            case .none:        return ("未知", "questionmark", WTheme.sub)
            }
        }()
        return HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 9, weight: .bold))
            Text(text).font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
    }
}

private struct MetricChip: View {
    let icon: String
    let main: String
    let sub: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
            Text(main)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WTheme.text)
            if !sub.isEmpty {
                Text(sub)
                    .font(.system(size: 9))
                    .foregroundStyle(WTheme.sub)
            }
        }
    }
}

// MARK: - 按键（iOS 17 交互式：点完不打开 App）

private struct IntentTile: View {
    let action: QuickAction
    var compact: Bool = false

    @ViewBuilder private var tile: some View {
        VStack(spacing: compact ? 2 : 4) {
            Image(systemName: action.icon)
                .font(.system(size: compact ? 14 : 15, weight: .semibold))
                .foregroundStyle(action.tint)
            Text(action.title)
                .font(.system(size: compact ? 9 : 10, weight: .medium))
                .foregroundStyle(WTheme.sub)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WTheme.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    var body: some View {
        // iOS 17 交互式小组件：点按钮在当前进程里发请求，不把 App 拉到前台
        switch action.id {
        case "lock":
            Button(intent: LockCarIntent()) { tile }.buttonStyle(.plain)
        case "unlock":
            Button(intent: UnlockCarIntent()) { tile }.buttonStyle(.plain)
        case "climate":
            Button(intent: ClimateIntent()) { tile }.buttonStyle(.plain)
        default:
            Button(intent: FindCarIntent()) { tile }.buttonStyle(.plain)
        }
    }
}

// MARK: - 操作结果提示

private struct ActionNote: View {
    let state: WidgetCarState

    var body: some View {
        if !state.lastAction.isEmpty, Date().timeIntervalSince(state.lastActionAt) < 120 {
            HStack(spacing: 3) {
                Image(systemName: state.lastOK ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 8))
                Text(state.lastAction)
                    .font(.system(size: 9))
                    .lineLimit(1)
            }
            .foregroundStyle(state.lastOK ? WTheme.green : WTheme.amber)
        }
    }
}

// MARK: - 小尺寸

private struct SmallView: View {
    let entry: QuickEntry

    var body: some View {
        let s = entry.state
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(s.updatedAt > .distantPast ? "\(s.soc)%" : "--")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(WTheme.text)
                Text(s.updatedAt > .distantPast ? "\(s.evRange)km" : "点开App同步")
                    .font(.system(size: 10))
                    .foregroundStyle(WTheme.sub)
                Spacer(minLength: 0)
                LockBadge(locked: s.locked)
            }
            ActionNote(state: s)
            HStack(spacing: 5) {
                IntentTile(action: quickActions[0], compact: true)
                IntentTile(action: quickActions[1], compact: true)
            }
            HStack(spacing: 5) {
                IntentTile(action: quickActions[2], compact: true)
                IntentTile(action: quickActions[3], compact: true)
            }
        }
        .padding(10)
    }
}

// MARK: - 中尺寸

private struct MediumView: View {
    let entry: QuickEntry

    var body: some View {
        let s = entry.state
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "car.side.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WTheme.accent)
                Text(s.plate.isEmpty ? "我的车" : s.plate)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WTheme.text)
                LockBadge(locked: s.locked)
                Spacer(minLength: 0)
                ActionNote(state: s)
                if s.updatedAt > .distantPast {
                    Text(s.updatedAt, style: .time)
                        .font(.system(size: 9))
                        .foregroundStyle(WTheme.sub)
                } else {
                    Text("点开 App 同步一次")
                        .font(.system(size: 9))
                        .foregroundStyle(WTheme.amber)
                }
            }
            HStack(spacing: 12) {
                MetricChip(icon: "bolt.fill", main: "\(s.soc)%", sub: "\(s.evRange)km", tint: WTheme.green)
                MetricChip(icon: "drop.fill",
                           main: s.fuelLiters > 0 ? "\(Int(s.fuelLiters.rounded()))L" : "--",
                           sub: s.fuelRange > 0 ? "\(s.fuelRange)km" : "",
                           tint: WTheme.amber)
                if s.charging {
                    Text("充电中")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WTheme.green)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 7) {
                ForEach(quickActions) { a in
                    IntentTile(action: a)
                }
            }
        }
        .padding(12)
    }
}