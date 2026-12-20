import SwiftUI
import WidgetKit

struct WidgetPaper: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LinearGradient(colors: scheme == .dark
            ? [Color(red: 0.18, green: 0.17, blue: 0.14), Color(red: 0.11, green: 0.11, blue: 0.1)]
            : [Color(red: 1, green: 0.97, blue: 0.87), Color(red: 1, green: 0.99, blue: 0.97)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// Scaled from the same finch as the application icon. Keep the extension
// self-contained: all shapes are drawn locally, with no external assets.
private struct Finch: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 720, y: size.height / 500)
            let ink = Color(red: 0.2, green: 0.2, blue: 0.14)
            let gold = Color(red: 1, green: 0.72, blue: 0.15)
            var body = Path()
            body.move(to: CGPoint(x: 18, y: 94))
            body.addLine(to: CGPoint(x: 302, y: 208))
            body.addCurve(to: CGPoint(x: 603, y: 146),
                          control1: CGPoint(x: 334, y: -44), control2: CGPoint(x: 584, y: -26))
            body.addLine(to: CGPoint(x: 702, y: 178))
            body.addLine(to: CGPoint(x: 600, y: 217))
            body.addCurve(to: CGPoint(x: 326, y: 440),
                          control1: CGPoint(x: 590, y: 342), control2: CGPoint(x: 498, y: 440))
            body.addCurve(to: CGPoint(x: 18, y: 94),
                          control1: CGPoint(x: 228, y: 433), control2: CGPoint(x: 80, y: 259))
            context.fill(body, with: .color(gold))
            var wing = Path()
            wing.move(to: CGPoint(x: 88, y: 184))
            wing.addLine(to: CGPoint(x: 284, y: 292))
            wing.addLine(to: CGPoint(x: 427, y: 149))
            wing.addLine(to: CGPoint(x: 284, y: 367))
            wing.closeSubpath()
            context.fill(wing, with: .color(ink))
            context.fill(Path(ellipseIn: CGRect(x: 477, y: 92, width: 66, height: 66)), with: .color(ink))
        }
        .frame(width: 27, height: 19)
        .accessibilityHidden(true)
    }
}

struct ShortcutsView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    private var compact: Bool { family == .systemSmall }
    private let gold = Color(red: 1, green: 0.79, blue: 0.27)

    var body: some View {
        VStack(spacing: compact ? 8 : 12) {
            HStack(spacing: 6) {
                Finch()
                Text("Jotfinch").font(.system(size: 14, weight: .semibold, design: .rounded))
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("打开 Jotfinch 列表")
            if compact {
                shortcut(.newNote, "新建备忘录", "square.and.pencil")
                shortcut(.newChecklist, "新建清单", "checklist")
            } else {
                HStack(spacing: 9) {
                    shortcut(.newNote, "新建备忘录", "square.and.pencil")
                    shortcut(.newChecklist, "新建清单", "checklist")
                    shortcut(.openList, "全部备忘录", "list.bullet")
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private func shortcut(_ action: WidgetBridge.Action, _ title: String, _ symbol: String) -> some View {
        let layout = compact ? AnyLayout(HStackLayout(spacing: 7)) : AnyLayout(VStackLayout(spacing: 9))
        let isNote = action == .newNote
        return Link(destination: action.url) {
            layout {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 15 : 23, weight: .medium))
                Text(title).font(.system(size: compact ? 12 : 13, weight: .semibold))
            }
            .foregroundStyle(isNote ? Color(red: 0.22, green: 0.15, blue: 0.03) : .primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isNote ? gold : Color.primary.opacity(scheme == .dark ? 0.12 : 0.055),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
