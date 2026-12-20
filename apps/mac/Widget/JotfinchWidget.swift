import SwiftUI
import WidgetKit

// A shortcut has no private payload. It can remain in the system's cached
// timeline indefinitely without revealing anything about an account.
private struct ShortcutEntry: TimelineEntry {
    let date = Date()
}

private struct ShortcutProvider: TimelineProvider {
    func placeholder(in context: Context) -> ShortcutEntry { ShortcutEntry() }

    func getSnapshot(in context: Context, completion: @escaping (ShortcutEntry) -> Void) {
        completion(ShortcutEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ShortcutEntry>) -> Void) {
        completion(Timeline(entries: [ShortcutEntry()], policy: .never))
    }
}

@main
struct JotfinchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "plus.aimo.jotfinch.widget", provider: ShortcutProvider()) { _ in
            ShortcutsView()
                .widgetURL(WidgetBridge.Action.openList.url)
                .containerBackground(for: .widget) { WidgetPaper() }
        }
        .configurationDisplayName("快速记录")
        .description("新建备忘录、列清单，或打开 Jotfinch。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
