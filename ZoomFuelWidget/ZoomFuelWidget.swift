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

// MARK: - Timeline

struct QuickEntry: TimelineEntry {
    let date: Date
    let state: WidgetCarState
}

struct QuickProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickEntry {
        var s = WidgetCarState()
        s.soc = 88; s.evRange = 172; s.fuelLiters = 33; s.fuelRange = 657
        s.locked = true; s.charging = true
        return QuickEntry(date: .now, state: s)
    }

    func getSnapshot(in context: Context, completion: @escaping (QuickEntry) -> Void) {
        // 快照必须秒回，不能等网络
        completion(QuickEntry(date: .now, state: WidgetBridge.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickEntry>) -> Void) {
        // 主源：中转服务器（不依赖 App Group，共享证书也能用）
        // 兜底：App Group 里有数据就读本地共享容器
        Task {
            var state: WidgetCarState
            if let dict = await Relay.fetchState() {
                state = WidgetCarState(dict: dict)
            } else {
                state = WidgetBridge.load()
            }
            // 本机正在执行的指令优先保留，用于画转圈
            let local = WidgetBridge.load()
            if !local.busyAction.isEmpty,
               Date().timeIntervalSince(local.busyAt) < 45 {
                state.busyAction = local.busyAction
                state.busyAt = local.busyAt
            }
            let entry = QuickEntry(date: .now, state: state)
            // 3 分钟一轮：比默认 15 分钟快得多，又不至于很快烧光 WidgetKit 预算
            let gap: TimeInterval = state.updatedAt == .distantPast ? 60 : 180
            completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(gap))))
        }
    }
}

// MARK: - 小组件

struct ZoomFuelQuickWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetBridge.widgetKind, provider: QuickProvider()) { entry in
            WidgetQuickView(entry: entry)
                .containerBackground(WTheme.bg, for: .widget)
        }
        .configurationDisplayName("快捷控车")
        .description("看到电量续航和充电状态，点一下就解闭锁/开空调/开尾门/寻车，不用打开 App。")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

struct WidgetQuickView: View {
    let entry: QuickEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .systemMedium: MediumView(entry: entry)
            default: SmallView(entry: entry)
            }
        }
        // 没数据时点一下直接打开 App 同步
        .widgetURL(URL(string: "zoomfuel://home"))
    }
}

// MARK: - 状态徽标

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

/// 充电状态：充电中 / 未充电（和主页充电行同一口径）
private struct ChargeBadge: View {
    let charging: Bool
    let synced: Bool

    var body: some View {
        if synced {
            HStack(spacing: 3) {
                Image(systemName: charging ? "bolt.fill" : "bolt.slash")
                    .font(.system(size: 9, weight: .bold))
                Text(charging ? "充电中" : "未充电")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(charging ? WTheme.green : WTheme.sub)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background((charging ? WTheme.green : WTheme.sub).opacity(0.14), in: Capsule())
        }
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

// MARK: - 圆形按键（照主页 QuickCircle：描边圆 + 图标 + 文字）

enum QuickKind {
    case toggleLock, climate, trunk, find
}

private struct CircleTile: View {
    let kind: QuickKind
    let locked: Bool?
    var busyAction: String = ""
    var diameter: CGFloat = 42
    var iconSize: CGFloat = 15

    private var isBusy: Bool {
        switch kind {
        case .toggleLock: return busyAction == "lock" || busyAction == "unlock"
        case .climate:    return busyAction == "climate"
        case .trunk:      return busyAction == "trunk"
        case .find:       return busyAction == "find"
        }
    }

    private var title: String {
        switch kind {
        case .toggleLock: return locked == true ? "解锁" : "锁车"
        case .climate:    return "空调"
        case .trunk:      return "尾门"
        case .find:       return "寻车"
        }
    }

    private var icon: String {
        switch kind {
        case .toggleLock: return locked == true ? "lock.open.fill" : "lock.fill"
        case .climate:    return "wind"
        case .trunk:      return "car.rear"
        case .find:       return "light.beacon.max"
        }
    }

    private var label: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        Circle().stroke(Color.white.opacity(0.10), lineWidth: 1)
                    )
                    .frame(width: diameter, height: diameter)
                if isBusy {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(WTheme.accent)
                        .scaleEffect(0.62)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: iconSize, weight: .medium))
                        .foregroundStyle(WTheme.text)
                }
            }
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(WTheme.sub)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        // iOS 17 交互式：点按钮在扩展进程里发请求，不把 App 拉到前台
        switch kind {
        case .toggleLock: Button(intent: ToggleLockIntent()) { label }.buttonStyle(.plain)
        case .climate:    Button(intent: ClimateIntent()) { label }.buttonStyle(.plain)
        case .trunk:      Button(intent: TrunkIntent()) { label }.buttonStyle(.plain)
        case .find:       Button(intent: FindCarIntent()) { label }.buttonStyle(.plain)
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

// MARK: - 自检（只在没数据时出现）

private struct SelfCheck: View {
    let state: WidgetCarState

    var body: some View {
        if state.updatedAt == .distantPast {
            let groupOK = WidgetBridge.groupAvailable
            Text(groupOK ? "共享✓ 数据✗" : "共享✗ 无权限")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(WTheme.amber)
        }
    }
}

// MARK: - 小尺寸

private struct SmallView: View {
    let entry: QuickEntry

    var body: some View {
        let s = entry.state
        let synced = s.updatedAt > .distantPast
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(synced ? "\(s.soc)%" : "--")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(WTheme.text)
                Text(synced ? "\(s.evRange)km" : "未同步")
                    .font(.system(size: 10))
                    .foregroundStyle(WTheme.sub)
                Spacer(minLength: 0)
                LockBadge(locked: s.locked)
            }
            HStack(spacing: 4) {
                ChargeBadge(charging: s.charging, synced: synced)
                ActionNote(state: s)
                SelfCheck(state: s)
                Spacer(minLength: 0)
                if synced {
                    Text(s.updatedAt, style: .time)
                        .font(.system(size: 9))
                        .foregroundStyle(WTheme.sub)
                }
            }
            HStack(spacing: 4) {
                CircleTile(kind: .toggleLock, locked: s.locked, busyAction: s.busyAction, diameter: 38, iconSize: 14)
                CircleTile(kind: .climate, locked: s.locked, busyAction: s.busyAction, diameter: 38, iconSize: 14)
                CircleTile(kind: .trunk, locked: s.locked, busyAction: s.busyAction, diameter: 38, iconSize: 14)
                CircleTile(kind: .find, locked: s.locked, busyAction: s.busyAction, diameter: 38, iconSize: 14)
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
        let synced = s.updatedAt > .distantPast
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "car.side.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WTheme.accent)
                Text(s.plate.isEmpty ? "我的车" : s.plate)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WTheme.text)
                LockBadge(locked: s.locked)
                ChargeBadge(charging: s.charging, synced: synced)
                Spacer(minLength: 0)
                ActionNote(state: s)
                if synced {
                    Text(s.updatedAt, style: .time)
                        .font(.system(size: 9))
                        .foregroundStyle(WTheme.sub)
                } else {
                    SelfCheck(state: s)
                }
            }
            HStack(spacing: 12) {
                MetricChip(icon: "bolt.fill", main: "\(s.soc)%", sub: "\(s.evRange)km", tint: WTheme.green)
                MetricChip(icon: "drop.fill",
                           main: s.fuelLiters > 0 ? "\(Int(s.fuelLiters.rounded()))L" : "--",
                           sub: s.fuelRange > 0 ? "\(s.fuelRange)km" : "",
                           tint: WTheme.amber)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                CircleTile(kind: .toggleLock, locked: s.locked, busyAction: s.busyAction, diameter: 40, iconSize: 15)
                CircleTile(kind: .climate, locked: s.locked, busyAction: s.busyAction, diameter: 40, iconSize: 15)
                CircleTile(kind: .trunk, locked: s.locked, busyAction: s.busyAction, diameter: 40, iconSize: 15)
                CircleTile(kind: .find, locked: s.locked, busyAction: s.busyAction, diameter: 40, iconSize: 15)
            }
        }
        .padding(12)
    }
}
