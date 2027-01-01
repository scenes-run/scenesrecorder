import SwiftUI

/// The colours of the Scenes prompter stage.
enum Theme {
    static let stage = Color(red: 0.051, green: 0.047, blue: 0.043)
    static let raised = Color(red: 0.965, green: 0.957, blue: 0.941).opacity(0.05)
    static let raisedHover = Color(red: 0.965, green: 0.957, blue: 0.941).opacity(0.09)
    static let line = Color(red: 0.965, green: 0.957, blue: 0.941).opacity(0.12)
    static let text = Color(red: 0.965, green: 0.957, blue: 0.941)
    static let muted = text.opacity(0.64)
    static let faint = text.opacity(0.40)
    static let accent = Color(red: 0.961, green: 0.722, blue: 0.239)
    static let record = Color(red: 1.0, green: 0.357, blue: 0.31)
    static let good = Color(red: 0.498, green: 0.831, blue: 0.608)

    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func rounded(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}

/// A key of a shortcut, drawn as a keycap.
struct Keycaps: View {
    let shortcut: Shortcut
    var tint: Color = Theme.muted

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(shortcut.symbols.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .padding(.horizontal, symbol.count > 1 ? 4 : 0)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.14)))
            }
        }
    }
}

/// A quiet icon button for the bars.
struct BarButton: View {
    let symbol: String
    let label: String
    var tint: Color = Theme.muted
    var badge: Int = 0
    var badgeColor: Color = Theme.accent
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hover ? Theme.text : tint)
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Theme.raisedHover : .clear))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.stage)
                            .padding(.horizontal, 3.5)
                            .frame(minWidth: 13, minHeight: 13)
                            .background(Capsule().fill(badgeColor))
                            .offset(x: 2, y: -1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .onHover { hover = $0 }
    }
}

/// The main action button of a screen.
struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent
    var filled = true
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11.5 : 13, weight: .semibold))
            .foregroundStyle(filled ? Theme.stage : tint)
            .padding(.horizontal, compact ? 10 : 14)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? 24 : 34)
            .background(
                RoundedRectangle(cornerRadius: compact ? 6 : 9)
                    .fill(filled ? tint : tint.opacity(0.12))
                    .opacity(configuration.isPressed ? 0.8 : 1))
            .contentShape(Rectangle())
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .background(
                RoundedRectangle(cornerRadius: 9).fill(Theme.raised)
                    .opacity(configuration.isPressed ? 0.6 : 1))
            .contentShape(Rectangle())
    }
}

/// A labelled row of the setup screen.
struct FieldRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(Theme.faint)
            content
        }
    }
}

/// The closed state of a field that opens a menu or a list.
struct FieldLabel: View {
    let title: String
    var detail: String = ""
    var dot: Color?
    @State private var hover = false

    var body: some View {
        HStack(spacing: 7) {
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6)
            }
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Theme.faint)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Theme.raisedHover : Theme.raised))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

/// A menu that looks like a field.
struct FieldMenu<Content: View>: View {
    let title: String
    var detail: String = ""
    var dot: Color?
    @ViewBuilder let content: Content

    var body: some View {
        Menu {
            content
        } label: {
            FieldLabel(title: title, detail: detail, dot: dot)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

extension View {
    /// Text that reads in the dark stage colours.
    func stageText(_ size: CGFloat, weight: Font.Weight = .regular, color: Color = Theme.text) -> some View {
        font(.system(size: size, weight: weight)).foregroundStyle(color)
    }
}
