#if os(iOS)
import Foundation
import SwiftUI
import ActivityKit
import UIKit
import ImageIO
import UniformTypeIdentifiers

@MainActor final class LiveBridge: ObservableObject {
    @Published private(set) var pins: [Pinned] = []
    @Published private(set) var activeIDs: Set<String> = []
    @Published var error: String?
    private var reconciling = false

    init() { reload() }

    func reload() {
        do { pins = try PinJournal.locked { try PinLibrary.load(from: PinStore.url).notes } }
        catch { self.error = error.localizedDescription }
        activeIDs = Set(Activity<PinAttributes>.activities.filter { $0.activityState == .active }.map { $0.attributes.noteID ?? $0.id })
    }

    func pin(_ note: VaultNote, source: URL? = nil, imageData: Data? = nil) async throws {
        let old = try PinJournal.locked { try PinLibrary.load(from: PinStore.url).notes.first { $0.id == note.id.uuidString } }
        let image: String?
        if let imageData {
            guard let saved = PinImage.save(imageData) else { throw LiveError.image }
            image = saved
        } else { image = old?.image }
        let saved = Pinned(id: note.id.uuidString, title: "", body: Pin.clean(note.text), image: image, source: source?.absoluteString ?? old?.source)
        try PinJournal.locked {
            var library = try PinLibrary.load(from: PinStore.url)
            library.notes.removeAll { $0.id == saved.id }
            library.notes.insert(saved, at: 0)
            try library.save(to: PinStore.url)
        }
        // Attributes are immutable; restart when a photo or source changes.
        for activity in Activity<PinAttributes>.activities where activity.attributes.noteID == saved.id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        reload()
        do { try show(saved) } catch { self.error = error.localizedDescription }
    }

    private func show(_ pin: Pinned) throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw LiveError.disabled }
        guard !activeIDs.contains(pin.id) else { return }
        let defaults = UserDefaults.standard
        let state = PinContent(body: pin.body, size: defaults.object(forKey: "cardSize") as? Int ?? CardSize.standard.rawValue,
                               centered: defaults.bool(forKey: "cardCentered"), theme: defaults.object(forKey: "cardTheme") as? Int ?? CardTheme.midnight.rawValue, title: "")
        _ = try Activity<PinAttributes>.request(attributes: PinAttributes(title: "", pinnedAt: Date(), source: pin.source, image: pin.image, noteID: pin.id), content: ActivityContent(state: state, staleDate: nil))
        reload()
    }

    func refresh(_ note: VaultNote) async {
        do {
            let text = Pin.clean(note.text)
            let found = try PinJournal.locked { () -> Bool in
                var library = try PinLibrary.load(from: PinStore.url)
                guard !(try PinJournal.read()).contains(where: { $0.noteID == note.id.uuidString }) else { return false }
                guard let index = library.notes.firstIndex(where: { $0.id == note.id.uuidString }) else { return false }
                library.notes[index].body = text
                try library.save(to: PinStore.url)
                return true
            }
            guard found else { return }
            for activity in Activity<PinAttributes>.activities where activity.attributes.noteID == note.id.uuidString {
                var state = activity.content.state
                state.body = text; state.title = ""
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
            reload()
        } catch { self.error = error.localizedDescription }
    }

    /// Call before syncing or refreshing pins. Failed/ambiguous ticks stay durable.
    func reconcile(into store: VaultStore) async throws {
        guard !reconciling else { throw LiveError.busy }
        reconciling = true
        defer { reconciling = false }
        var changed: [UUID: VaultNote] = [:]
        while let tick = try PinJournal.locked({ try PinJournal.read().first }) {
            guard let id = UUID(uuidString: tick.noteID), var note = try await store.notes().first(where: { $0.id == id }),
                  let text = PinJournal.applying(tick, to: note.text) else { throw LiveError.conflict }
            note.text = text
            try await store.save(note)
            try PinJournal.locked {
                var pending = try PinJournal.read()
                pending.removeAll { $0.id == tick.id }
                try PinJournal.write(pending)
            }
            changed[id] = note
        }
        for note in changed.values { await refresh(note) }
    }

    func handle(_ url: URL, store: VaultStore) async throws -> UUID? {
        guard let link = Pin.link(url) else { return nil }
        var result: UUID?
        switch link.action {
        case .compose: break
        case .pin(let text, let attachment):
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
            let note = VaultNote(id: id, path: "\(id.uuidString).md", text: body)
            try await store.saveCapture(note)
            try await pin(note, source: link.back, imageData: data)
            result = id
        case .unpin(let source): try await remove(where: { source == nil || $0.source == source })
        case .go(let target): _ = await UIApplication.shared.open(target)
        case .show(let id): result = UUID(uuidString: id)
        }
        if let back = link.back { _ = await UIApplication.shared.open(back) }
        return result
    }

    func remove(where matches: (Pinned) -> Bool) async throws {
        let removed = try PinJournal.locked { () -> [Pinned] in
            var library = try PinLibrary.load(from: PinStore.url)
            let removed = library.notes.filter(matches)
            let ids = Set(removed.map(\.id))
            library.notes.removeAll { ids.contains($0.id) }
            try library.save(to: PinStore.url)
            return removed
        }
        let ids = Set(removed.map(\.id))
        for activity in Activity<PinAttributes>.activities where ids.contains(activity.attributes.noteID ?? activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        reload()
    }

    func repin(_ pin: Pinned) { do { reload(); try show(pin) } catch { self.error = error.localizedDescription } }
    func unpin(_ pin: Pinned) { Task { do { try await remove { $0.id == pin.id } } catch { self.error = error.localizedDescription } } }
    func unpinAll() { Task { do { try await remove { _ in true } } catch { self.error = error.localizedDescription } } }
}

enum LiveError: LocalizedError {
    case image, disabled, conflict, busy
    var errorDescription: String? {
        switch self {
        case .image: return "Couldn't save the image."
        case .disabled: return "Live Activities are disabled. The note is saved."
        case .conflict: return "A checklist item changed or is ambiguous. Its pending tick was kept."
        case .busy: return "Checklist changes are already being reconciled."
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
                ForEach(bridge.pins) { pin in
                    VStack(spacing: 10) {
                        PinCard(text: pin.body, size: .small, centered: centered, theme: CardTheme(stored: theme), image: PinImage.load(pin.image))
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        HStack(spacing: 10) {
                            if !bridge.activeIDs.contains(pin.id) { button("Pin", "pin") { bridge.repin(pin) } }
                            button("Unpin", "pin.slash") { bridge.unpin(pin) }
                        }
                    }
                    .listRowSeparator(.hidden)
                }
                if !bridge.pins.isEmpty {
                    Button("Unpin all", role: .destructive) { bridge.unpinAll() }
                        .frame(maxWidth: .infinity, minHeight: 44).listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Live pins").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .onAppear { bridge.reload() }
        .alert("Error", isPresented: Binding(get: { bridge.error != nil }, set: { if !$0 { bridge.error = nil } })) { Button("OK") { bridge.error = nil } } message: { Text(bridge.error ?? "") }
    }
    /// The explicit style matters: with the default one, a tap anywhere in a list row presses every button in it.
    private func button(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon).frame(maxWidth: .infinity, minHeight: 30) }.buttonStyle(.bordered)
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
        Section("Live card") {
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
        .onChange(of: size) { restyle() }
        .onChange(of: centered) { restyle() }
        .onChange(of: theme) { restyle() }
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
    private func restyle() {
        let size = size, centered = centered, theme = theme
        Task {
            for activity in Activity<PinAttributes>.activities {
                var state = activity.content.state
                state.size = size; state.centered = centered; state.theme = theme
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
    }
}
#endif
