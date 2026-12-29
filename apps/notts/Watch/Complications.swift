import SwiftUI
import WidgetKit

private struct PinEntry: TimelineEntry {
    let date: Date
    let note: WatchPin?
}

private struct PinProvider: TimelineProvider {
    let showNote: Bool

    func placeholder(in context: Context) -> PinEntry {
        PinEntry(date: .now, note: showNote ? WatchPin(id: UUID(), title: "Packing", text: "Packing\nChargers and passport") : nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (PinEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PinEntry>) -> Void) {
        completion(Timeline(entries: [entry()], policy: .never))
    }

    private func entry() -> PinEntry {
        PinEntry(date: .now, note: showNote ? (try? WatchPinStore.load())?.notes.first : nil)
    }
}

private struct PinShortcut: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NottsPinShortcut", provider: PinProvider(showNote: false)) { _ in
            ZStack {
                AccessoryWidgetBackground()
                NottsRibbon().fill(.foreground).frame(width: 12, height: 18)
            }
            .accessibilityLabel("Notts")
            .containerBackground(.clear, for: .widget)
            .widgetURL(WatchRoute.list.url)
        }
        .configurationDisplayName("Notts")
        .supportedFamilies([.accessoryCircular])
    }
}

private struct PinPreview: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchPins.widgetKind, provider: PinProvider(showNote: true)) { entry in
            VStack(alignment: .leading, spacing: 2) {
                if let note = entry.note {
                    Text(note.title).font(.headline).lineLimit(1).widgetAccentable()
                    if !note.bodyText.isEmpty { Text(note.bodyText).font(.caption).lineLimit(2) }
                } else {
                    Label("No pins", systemImage: "pin.slash").font(.headline)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .privacySensitive(entry.note != nil)
            .containerBackground(.clear, for: .widget)
            .widgetURL((entry.note.map { WatchRoute.note($0.id) } ?? .list).url)
        }
        .configurationDisplayName("Pinned Note")
        .supportedFamilies([.accessoryRectangular])
    }
}

@main struct NottsWatchWidgets: WidgetBundle {
    var body: some Widget {
        PinShortcut()
        PinPreview()
    }
}
