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
        completion(Timeline(entries: [entry()], policy: showNote ? .after(.now + 30 * 60) : .never))
    }

    private func entry() -> PinEntry {
        PinEntry(date: .now, note: showNote ? (try? WatchPinStore.load())?.notes.first : nil)
    }
}

/// A small round button.
private struct RoundButton<Symbol: View>: View {
    let label: LocalizedStringKey, route: WatchRoute
    @ViewBuilder let symbol: Symbol
    var body: some View {
        ZStack { AccessoryWidgetBackground(); symbol }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .containerBackground(.clear, for: .widget)
            .widgetURL(route.url)
    }
}

private struct NotesButton: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NottsPinShortcut", provider: PinProvider(showNote: false)) { _ in
            RoundButton(label: "Notes", route: .list) { NottsRibbon().fill(.foreground).frame(width: 12, height: 18) }
        }
        .configurationDisplayName("Notes")
        .supportedFamilies([.accessoryCircular])
    }
}

private struct DictateButton: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NottsDictate", provider: PinProvider(showNote: false)) { _ in
            RoundButton(label: "New Note", route: .new) { Image(systemName: "mic.fill").font(.title3) }
        }
        .configurationDisplayName("New Note")
        .supportedFamilies([.accessoryCircular])
    }
}

private struct PinPreview: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchPins.widgetKind, provider: PinProvider(showNote: true)) { entry in
            PinCard(note: entry.note)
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
        NotesButton()
        DictateButton()
        PinPreview()
    }
}
