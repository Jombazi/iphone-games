#if os(iOS)
import Foundation
import SwiftUI
import ActivityKit
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Lock Screen cards are transient; Watch pins persist until unpinned in Notts.
@MainActor final class LiveBridge: ObservableObject {
    static let shared = LiveBridge()
    @Published private(set) var pins: [Pinned] = []
    @Published private(set) var activeIDs: Set<String> = []
    @Published private(set) var watchPins = WatchPins()
    @Published var error: String?
    private let phone = WatchPhone()
    private var reconciling = false
    private var watches: [String: Task<Void, Never>] = [:]
    private var ended: Set<String> = []   // cards this app took down; the system may still list them for a moment

    init() {
        do { watchPins = try WatchPins.load(from: WatchPhone.file) }
        catch { self.error = error.localizedDescription }
        reload()
    }

    var pinIDs: Set<String> { activeIDs.union(watchPins.notes.map { $0.id.uuidString }) }
    var displayedPins: [Pinned] {
        pins + watchPins.notes.filter { !activeIDs.contains($0.id.uuidString) }.map {
            Pinned(id: $0.id.uuidString, title: "", body: $0.text, image: nil, source: nil)
        }
    }

    private func updateWatchPins(_ change: (inout WatchPins) -> Bool) throws {
        var next = watchPins
        guard change(&next) else { return }
        try next.save(to: WatchPhone.file)
        watchPins = next
        phone.send(next)
    }

    nonisolated private static func watchPin(_ note: VaultNote) -> WatchPin {
        let title = NoteNaming.display(note)
        let text = NoteNaming.card(note).trimmingCharacters(in: .whitespacesAndNewlines)
        return WatchPin(id: note.id, title: title, text: text.isEmpty ? title : text)
    }

    func refreshWatchPins(from notes: [VaultNote]) {
        do {
            let pinned = Set(watchPins.notes.map(\.id))
            try updateWatchPins { snapshot in
                let original = snapshot
                for note in notes where pinned.contains(note.id) { _ = snapshot.edit(Self.watchPin(note)) }
                return original != snapshot
            }
        } catch { self.error = error.localizedDescription }
    }

    private var cards: [UUID: (note: VaultNote, card: WatchPin)] = [:]
    private var turn = 0
    private var lastFile = Date.distantPast
    /// Keeps the Watch's copy of every note ready. A file follows when Notts closes, or every 10 minutes.
    func sendNotes(_ notes: [VaultNote], file: Bool = false) async {
        guard phone.wanted else { return }
        turn += 1
        let old = cards, mine = turn, received = NotesModel.shared.dictatedIDs
        let new = await Task.detached {
            var new: [UUID: (note: VaultNote, card: WatchPin)] = [:]
            for note in notes {
                if let same = old[note.id], same.note == note, same.note.titled == note.titled, same.note.modified == note.modified { new[note.id] = same; continue }
                var card = Self.watchPin(note)
                card.date = note.modified
                new[note.id] = (note, card)
            }
            return new
        }.value
        // A later call has newer notes.
        guard mine == turn else { return }
        cards = new
        let due = file || Date().timeIntervalSince(lastFile) > 600
        if due { lastFile = Date() }
        phone.send(notes: notes.compactMap { new[$0.id]?.card }, received: received, file: due)
    }

    private static func noteID(_ activity: Activity<PinAttributes>) -> String { activity.attributes.noteID ?? activity.id }

    func reload() {
        phone.send(watchPins)
        let running = Activity<PinAttributes>.activities.filter {
            ($0.activityState == .active || $0.activityState == .stale) && !ended.contains($0.id)
        }
        for activity in running where watches[activity.id] == nil {
            watches[activity.id] = Task { [weak self] in
                for await state in activity.activityStateUpdates where state != .active && state != .stale { break }
                self?.watches[activity.id] = nil
                self?.reload()
            }
        }
        let ids = Set(running.map(Self.noteID))
        do {
            pins = try PinJournal.locked {
                var library = try PinLibrary.load(from: PinStore.url)
                let saved = library.notes.map(\.id)
                library.notes.removeAll { !ids.contains($0.id) }
                for activity in running where !library.notes.contains(where: { $0.id == Self.noteID(activity) }) {
                    library.notes.append(Pinned(activity))
                }
                if library.notes.map(\.id) != saved { try library.save(to: PinStore.url) }
                return library.notes
            }
        } catch { self.error = error.localizedDescription }
        if activeIDs != ids { activeIDs = ids }
    }

    /// An empty note is pinned by its name.
    private static func text(_ note: VaultNote) -> String {
        let text = Pin.clean(NoteNaming.card(note))
        return text.isEmpty ? NoteNaming.display(note) : text
    }

    func pin(_ note: VaultNote, source: URL? = nil, imageData: Data? = nil) async throws {
        try updateWatchPins { $0.pin(Self.watchPin(note)) }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let id = note.id.uuidString
        let old = pins.first { $0.id == id }
        var image = old?.image
        if let imageData {
            guard let saved = PinImage.save(imageData) else { throw LiveError.image }
            image = saved
        }
        let pin = Pinned(id: id, title: "", body: Self.text(note), image: image, source: source?.absoluteString ?? old?.source)
        // Attributes are immutable, so a pinned note gets a new card.
        await end { $0 == id }
        let look = Self.look
        let state = PinContent(body: pin.body, size: look.size, centered: look.centered, theme: look.theme, title: "")
        let attributes = PinAttributes(title: "", pinnedAt: Date(), source: pin.source, image: pin.image, noteID: id)
        _ = try Activity<PinAttributes>.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil))
        try PinJournal.locked {
            var library = try PinLibrary.load(from: PinStore.url)
            library.notes.removeAll { $0.id == id }
            library.notes.insert(pin, at: 0)
            try library.save(to: PinStore.url)
        }
        reload()
    }

    private static var look: (size: Int, centered: Bool, theme: Int) {
        let defaults = UserDefaults.standard
        return (defaults.object(forKey: "cardSize") as? Int ?? CardSize.standard.rawValue, defaults.bool(forKey: "cardCentered"),
                defaults.object(forKey: "cardTheme") as? Int ?? CardTheme.midnight.rawValue)
    }
    /// Gives the cards that are already up the look chosen in Settings.
    static func restyle() {
        let look = Self.look
        Task {
            for activity in Activity<PinAttributes>.activities {
                var state = activity.content.state
                state.size = look.size; state.centered = look.centered; state.theme = look.theme
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
    }

    private func end(_ matches: (String) -> Bool) async {
        for activity in Activity<PinAttributes>.activities where matches(Self.noteID(activity)) {
            ended.insert(activity.id)
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Puts the note's current text on its card.
    func refresh(_ note: VaultNote) async {
        let id = note.id.uuidString, text = Self.text(note)
        do {
            let found = try PinJournal.locked { () -> Bool in
                var library = try PinLibrary.load(from: PinStore.url)
                guard !(try PinJournal.read()).contains(where: { $0.noteID == id }),
                      let index = library.notes.firstIndex(where: { $0.id == id }) else { return false }
                guard library.notes[index].body != text else { return true }
                library.notes[index].body = text
                try library.save(to: PinStore.url)
                return true
            }
            guard found else { return }
            for activity in Activity<PinAttributes>.activities where Self.noteID(activity) == id && activity.content.state.body != text {
                var state = activity.content.state
                state.body = text; state.title = ""
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
            reload()
        } catch { self.error = error.localizedDescription }
    }

    /// Writes boxes ticked on the Lock Screen into their notes. Call before syncing or refreshing pins.
    func reconcile(into store: VaultStore) async throws {
        guard !reconciling else { return }
        reconciling = true
        defer { reconciling = false }
        var changed: [UUID: VaultNote] = [:]
        while let tick = try PinJournal.locked({ try PinJournal.read().first }) {
            // A tick for a deleted note or item has nowhere to go; keeping it would block every later one.
            if let id = UUID(uuidString: tick.noteID), var note = try await store.notes().first(where: { $0.id == id }),
               let text = Pin.apply(tick, to: note.text, words: NoteNaming.plain) {
                if text != note.text { try await store.saveEditedText(id: id, text: text) }
                note.text = text
                changed[id] = note
            }
            try PinJournal.locked {
                var pending = try PinJournal.read()
                pending.removeAll { $0.id == tick.id }
                try PinJournal.write(pending)
            }
        }
        refreshWatchPins(from: Array(changed.values))
        for note in changed.values { await refresh(note) }
    }

    func handle(_ url: URL, store: VaultStore) async throws -> UUID? {
        guard let link = Pin.link(url) else { return nil }
        var result: UUID?
        switch link.action {
        case .compose: break
        case .save(let text, let attachment), .pin(let text, let attachment):
            let data: Data?
            switch attachment {
            case .data(let value): data = value
            case .file(let name):
                guard let file = PinImage.url(name) else { throw LiveError.image }
                data = try Data(contentsOf: file)
            case nil: data = nil
            }
            let id = UUID()
            var body = text
            if let data {
                guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
                      let type = CGImageSourceGetType(imageSource),
                      let ext = UTType(type as String)?.preferredFilenameExtension else { throw LiveError.image }
                let path = "_attachments/\(id.uuidString).\(ext)"
                try await store.saveAttachment(data, at: path)
                body += (body.isEmpty ? "" : "\n") + "![image](\(path))"
            }
            let folder = UserDefaults.standard.string(forKey: "newNoteFolder") ?? ""
            let note = VaultNote(id: id, path: NoteNaming.join(folder, "\(id.uuidString).md"), text: body, titled: true)
            try await store.saveCapture(note)
            if case .pin = link.action { try await pin(note, source: link.back, imageData: data) }
            result = id
        case .unpin(let source): try await remove(where: { source == nil || $0.source == source })
        case .go(let target): _ = await UIApplication.shared.open(target)
        case .show(let id): result = UUID(uuidString: id)
        }
        if let back = link.back { _ = await UIApplication.shared.open(back) }
        return result
    }

    func remove(where matches: (Pinned) -> Bool) async throws {
        let ids = Set(displayedPins.filter(matches).map(\.id))
        try updateWatchPins { $0.remove(Set(ids.compactMap(UUID.init(uuidString:)))) }
        await end { ids.contains($0) }
        reload()
    }

    func unpin(_ id: String) { Task { do { try await remove { $0.id == id } } catch { self.error = error.localizedDescription } } }
    func unpinAll() { Task { do { try await remove { _ in true } } catch { self.error = error.localizedDescription } } }
}

enum LiveError: LocalizedError {
    case image
    var errorDescription: String? {
        switch self {
        case .image: return "Couldn't save the image."
        }
    }
}

struct LivePinsScreen: View {
    @ObservedObject var bridge: LiveBridge
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cardCentered") private var centered = false
    @AppStorage("cardTheme") private var theme = CardTheme.midnight.rawValue
    var body: some View {
        NavigationStack {
            List {
                ForEach(bridge.displayedPins) { pin in
                    VStack(spacing: 10) {
                        PinCard(text: pin.body, size: .small, centered: centered, theme: CardTheme(stored: theme), image: PinImage.load(pin.image))
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        // The explicit style matters: with the default one, a tap anywhere in the row presses the button.
                        Button { bridge.unpin(pin.id) } label: {
                            Label("Unpin", systemImage: "pin.slash").frame(maxWidth: .infinity, minHeight: 30)
                        }
                        .buttonStyle(.bordered)
                    }
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
                }
                if !bridge.displayedPins.isEmpty {
                    Button("Unpin all", role: .destructive) { bridge.unpinAll() }
                        .frame(maxWidth: .infinity, minHeight: 44).listRowSeparator(.hidden).listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain).themed()
            .navigationTitle("Live pins").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .onAppear { bridge.reload() }
        .alert("Error", isPresented: Binding(get: { bridge.error != nil }, set: { if !$0 { bridge.error = nil } })) { Button("OK") { bridge.error = nil } } message: { Text(bridge.error ?? "") }
    }
}

/// Same controls as LivePin's settings, as sections of the Settings form.
struct LiveCardSettings: View {
    @AppStorage("cardSize") private var size = CardSize.standard.rawValue
    @AppStorage("cardCentered") private var centered = false
    @AppStorage("cardTheme") private var theme = CardTheme.midnight.rawValue
    private let muted = Color(red: 0.620, green: 0.643, blue: 0.718)
    private let amber = Color(red: 1.0, green: 0.624, blue: 0.102)
    private var cardSize: CardSize { CardSize(stored: size) }
    var body: some View {
        Section {
            PinCard(text: "Trip\n- [x] Seat 12A, car 5\n- [ ] Platform 3, departs 18:40",
                    size: cardSize, centered: centered, theme: CardTheme(stored: theme))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .accessibilityHidden(true)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        Section {
            sizes
            Picker("Alignment", selection: $centered) {
                Text("Left").tag(false)
                Text("Center").tag(true)
            }
            .pickerStyle(.segmented)
            colours
        }
        .onChange(of: size) { LiveBridge.restyle() }
        .onChange(of: centered) { LiveBridge.restyle() }
        .onChange(of: theme) { LiveBridge.restyle() }
    }
    private var sizes: some View {
        HStack(spacing: 12) {
            Button { size = max(cardSize.rawValue - 1, 0) } label: {
                Image(systemName: "textformat.size.smaller").frame(width: 44, height: 32)
            }
            .disabled(cardSize == .small)
            .accessibilityLabel("Smaller text")
            Text(cardSize.name).font(.headline).frame(maxWidth: .infinity)
            Button { size = min(cardSize.rawValue + 1, CardSize.allCases.count - 1) } label: {
                Image(systemName: "textformat.size.larger").frame(width: 44, height: 32)
            }
            .disabled(cardSize == .extraLarge)
            .accessibilityLabel("Larger text")
        }
        .font(.title3.weight(.semibold))
        .buttonStyle(.bordered).tint(amber)
    }
    private var colours: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 6), spacing: 4) {
            ForEach(CardTheme.choices(for: theme), id: \.rawValue) { option in
                Button { theme = option.rawValue } label: {
                    Circle().fill(option.fill)
                        .overlay(Circle().stroke(muted.opacity(0.6), lineWidth: 1))
                        .frame(width: 34, height: 34)
                        .overlay(Circle().stroke(Color.primary, lineWidth: theme == option.rawValue ? 3 : 0).padding(-5))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.name)
                .accessibilityAddTraits(theme == option.rawValue ? .isSelected : [])
            }
        }
    }
}
#endif
