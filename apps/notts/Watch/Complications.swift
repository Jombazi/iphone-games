import SwiftUI
import WidgetKit
import OSLog

/// Fetches the pinned note, and tells the server where Apple reaches this complication.
private enum PinServer {
    private static let log = Logger(subsystem: "com.jombazi.nottsnotes", category: "Complication")
    private static let tokenKey = "pushToken"
    private static let file = WatchPinStore.file?.deletingLastPathComponent().appendingPathComponent(WatchFace.filename)
    private struct Ask: Encodable {
        let token: String?
        let environment: String
        /// The Watch app this complication belongs to: Apple needs its ID for every push.
        let app: String?
    }

    static func load() -> WatchFace? {
        guard let file else { return nil }
        return (try? WatchFile.load(WatchFace.self, from: file)) ?? nil
    }
    /// The system hands over a token once, so it is saved first and then goes along with every request.
    static func keep(_ token: Data) {
        UserDefaults.standard.set(token.map { String(format: "%02x", $0) }.joined(), forKey: tokenKey)
    }
    static func refresh() async {
        guard let push = WatchPush.shared, let file else { return }
        do {
            let ask = Ask(token: UserDefaults.standard.string(forKey: tokenKey), environment: "production",
                          app: Bundle.main.bundleIdentifier.map { String($0.dropLast(".widget".count)) })
            let answer = try await push.put("widget", try JSONEncoder().encode(ask))
            try WatchFile.save(try JSONDecoder().decode(WatchFace.self, from: answer), to: file)
        } catch { log.error("Could not fetch the pin: \(error.localizedDescription, privacy: .private)") }
    }
}

@available(watchOS 26.0, *)
struct PinPushHandler: WidgetPushHandler {
    init() {}
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        PinServer.keep(pushInfo.token)
        Task { await PinServer.refresh() }
    }
}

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
        guard showNote else { return completion(Timeline(entries: [entry()], policy: .never)) }
        Task {
            await PinServer.refresh()
            completion(Timeline(entries: [entry()], policy: .after(.now + 30 * 60)))
        }
    }

    private func entry() -> PinEntry {
        PinEntry(date: .now, note: showNote ? WatchFace.shown(pins: try? WatchPinStore.load(), face: PinServer.load()) : nil)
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
        if #available(watchOS 26.0, *) {
            return configuration.pushHandler(PinPushHandler.self)
        } else {
            return configuration
        }
    }
    private var configuration: some WidgetConfiguration {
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
