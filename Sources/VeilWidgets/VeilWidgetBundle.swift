import SwiftUI
import VeilWidgetShared
import WidgetKit

struct VeilWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct VeilWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> VeilWidgetEntry {
        VeilWidgetEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (VeilWidgetEntry) -> Void) {
        let snap = context.isPreview
            ? (WidgetShared.loadSnapshot() ?? .placeholder)
            : (WidgetShared.loadSnapshot() ?? .empty)
        completion(VeilWidgetEntry(date: Date(), snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VeilWidgetEntry>) -> Void) {
        let snap = WidgetShared.loadSnapshot() ?? .empty
        let now = Date()
        let entry = VeilWidgetEntry(date: now, snapshot: snap)
        // Host app pushes immediate reloads on every state change; a 15-minute
        // safety refresh ensures stale state recovers if the host exits.
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: now)
            ?? now.addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct VeilStatusWidget: Widget {
    let kind: String = WidgetShared.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: VeilWidgetProvider()) { entry in
            VeilWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Veil VPN")
        .description("Check tunnel status, connect or disconnect, and switch servers right from your desktop.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct VeilWidgetBundle: WidgetBundle {
    var body: some Widget {
        VeilStatusWidget()
    }
}
