import SwiftUI

/// 设计语言：深紫渐变底 + 薰衣草紫点缀，圆角卡片，克制留白（与首页 Cockpit 皮肤统一）。
/// 数值参考 APK 里的 Compose 主题（headline / body / caption 三档字重 + 22dp 卡圆角）。
enum Theme {
    // 背景层次
    static let bg = Color(hex: 0x090812)
    static let bgSoft = Color(hex: 0x131024)
    static let bgDeep = Color(hex: 0x1C1430)
    static let card = Color(hex: 0x1A1728)
    static let cardHi = Color(hex: 0x241F38)
    static let stroke = Color(hex: 0x2E2745)

    // 文字
    static let text = Color(hex: 0xF5F3FB)
    static let textSecondary = Color(hex: 0xA79FC0)
    static let textTertiary = Color(hex: 0x6F6787)

    // 语义色
    static let accent = Color(hex: 0x7C5CFF)      // 薰衣草紫（填充按钮用）
    static let accentSoft = Color(hex: 0x9B87FF)  // 图标/文字用
    static let energy = Color(hex: 0x57D3A0)      // 电量/充电
    static let fuel = Color(hex: 0xE9A24A)        // 油量
    static let warn = Color(hex: 0xF2C14E)
    static let danger = Color(hex: 0xE0566B)

    // 尺寸
    static let cardRadius: CGFloat = 22
    static let chipRadius: CGFloat = 12
    static let buttonHeight: CGFloat = 52

    // 字体
    static func title(_ size: CGFloat = 22) -> Font { .system(size: size, weight: .semibold, design: .rounded) }
    static func headline(_ size: CGFloat = 17) -> Font { .system(size: size, weight: .semibold) }
    static func body(_ size: CGFloat = 15) -> Font { .system(size: size, weight: .regular) }
    static func caption(_ size: CGFloat = 12) -> Font { .system(size: size, weight: .medium) }
    static func number(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .rounded) }
}

extension View {
    func screenBackground() -> some View {
        self.background(
            LinearGradient(colors: [Theme.bg, Theme.bgSoft, Theme.bgDeep],
                           startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
        )
    }
}

/// 卡片容器
struct ZoomCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .fill(Theme.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                            .stroke(Theme.stroke, lineWidth: 1)
                    )
            )
    }
}

/// 主按钮：填充
struct ZoomPrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.headline(16))
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity, minHeight: Theme.buttonHeight)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(tint.opacity(configuration.isPressed ? 0.75 : 1))
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 次级按钮：描边
struct ZoomGhostButtonStyle: ButtonStyle {
    var tint: Color = Theme.text

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.headline(15))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.cardHi)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Theme.stroke, lineWidth: 1)
                    )
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// 小胶囊按钮（车控网格里的单个指令）
struct ZoomChipButtonStyle: ButtonStyle {
    var active: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.caption(13))
            .foregroundStyle(active ? Color.white : Theme.text)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                    .fill(active ? Theme.accent : Theme.cardHi)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                            .stroke(active ? Color.clear : Theme.stroke, lineWidth: 1)
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

/// 小标题
struct SectionHeader: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack {
            Text(title).font(Theme.headline(15)).foregroundStyle(Theme.textSecondary)
            Spacer()
            if let trailing {
                Text(trailing).font(Theme.caption()).foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// 列表行（对应 ZoomListRow）
struct ZoomListRow: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var showsChevron: Bool = true
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Theme.cardHi))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.body(15)).foregroundStyle(Theme.text)
                if let subtitle {
                    Text(subtitle).font(Theme.caption()).foregroundStyle(Theme.textTertiary)
                }
            }
            Spacer()
            if let value {
                Text(value).font(Theme.caption(13)).foregroundStyle(Theme.textSecondary)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// 数据小标签
struct StatPill: View {
    let label: String
    let value: String
    var tint: Color = Theme.text

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
            Text(value).font(Theme.number(17)).foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.cardHi)
        )
    }
}

/// 带转圈的单次按钮：忙的时候原地转圈且不可点，避免连点重复下发。
struct SpinnerButton: View {
    let title: String
    var tint: Color = Theme.accent
    var filled: Bool = true
    var busy: Bool = false
    var enabled: Bool = true
    var height: CGFloat = 46
    var corner: CGFloat = 14
    var fontSize: CGFloat = 15
    let action: () -> Void

    var body: some View {
        Button {
            guard !busy, enabled else { return }
            action()
        } label: {
            ZStack {
                Text(title)
                    .font(Theme.headline(fontSize))
                    .opacity(busy ? 0 : 1)
                if busy {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(filled ? .white : tint)
                        .scaleEffect(0.85)
                }
            }
            .foregroundStyle(filled ? Color.white : tint)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(filled ? tint : Theme.cardHi)
                    .overlay(
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .stroke(filled ? Color.clear : Theme.stroke, lineWidth: 1)
                    )
            )
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(busy || !enabled)
        .allowsHitTesting(!busy && enabled)
    }
}

/// 长按确认按钮（危险/必须防误触的指令共用）
struct HoldToConfirmButton: View {
    let title: String
    var subtitle: String? = nil
    var tint: Color = Theme.accent
    var holdSeconds: Double = 1.2
    /// 指令在途时按钮转圈并锁死，防止连着长按重复下发
    var busy: Bool = false
    var onConfirm: () -> Void

    @State private var progress: Double = 0
    @State private var holding = false
    @State private var fired = false
    @State private var timer: Timer?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.cardHi)
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(tint.opacity(0.35))
                    .frame(width: geo.size.width * progress)
            }
            if busy {
                ProgressView().progressViewStyle(.circular).tint(tint).scaleEffect(0.85)
            } else {
                VStack(spacing: 2) {
                    Text(holding ? "继续按住…" : title)
                        .font(Theme.headline(15)).foregroundStyle(Theme.text)
                    if let subtitle {
                        Text(subtitle).font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
        .frame(height: 52)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.stroke, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .allowsHitTesting(!busy)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in startHold() }
                .onEnded { _ in cancelHold() }
        )
    }

    private func startHold() {
        guard !holding, !fired, !busy else { return }
        holding = true
        progress = 0
        timer?.invalidate()
        let step = 0.04
        timer = Timer.scheduledTimer(withTimeInterval: step / holdSeconds, repeats: true) { t in
            progress += step
            if progress >= 1 {
                t.invalidate()
                holding = false
                fired = true
                progress = 0
                onConfirm()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { fired = false }
            }
        }
    }

    private func cancelHold() {
        holding = false
        timer?.invalidate()
        withAnimation(.easeOut(duration: 0.15)) { progress = 0 }
    }
}

/// 顶部 Toast
struct ToastView: View {
    let text: String
    let ok: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            Text(text).font(Theme.body(14)).lineLimit(2)
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            Capsule().fill(ok ? Color(hex: 0x1E3A31) : Color(hex: 0x3A2226))
                .overlay(Capsule().stroke(ok ? Theme.energy.opacity(0.5) : Theme.danger.opacity(0.5)))
        )
        .padding(.horizontal, 24)
    }
}