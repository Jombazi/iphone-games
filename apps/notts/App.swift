import Foundation
#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Security

@main struct NottsApp: App {
    @StateObject private var model = NotesModel()
    var body: some Scene { WindowGroup { EditorScreen().environmentObject(model).preferredColorScheme(.dark) } }
}

@MainActor final class NotesModel: ObservableObject {
    @Published var notes: [VaultNote] = []
    @Published var text = ""
    @Published var selected: UUID?
    @Published var error: String?
    @Published var favorites = UserDefaults.standard.stringArray(forKey: "favorites") ?? []
    @Published var recents = UserDefaults.standard.stringArray(forKey: "recents") ?? []
    @Published var endpoint = UserDefaults.standard.string(forKey: "endpoint") ?? ""
    @Published var username = UserDefaults.standard.string(forKey: "username") ?? ""
    @Published var password = ""
    let store: VaultStore
    private var pending: Task<Void, Never>?
    private var syncing = false
    private var syncAgain = false
    private var revision = 0
    private var lastEditAt: Date?
    private var bookmarkImported = UserDefaults.standard.bool(forKey: "bookmarksImported")
    private let demo = ProcessInfo.processInfo.arguments.contains("-demo")

    init() {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-nottsUITests") {
            store = VaultStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            favorites = []; recents = []; endpoint = ""; username = ""
            return
        }
        #endif
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notts", isDirectory: true)
        store = VaultStore(directory: dir)
        password = Self.keychainRead()
        if demo {
            let sample = VaultNote(path: "Projects/Welcome.md", text: "Notts\n- [ ] First task\n- [x] Completed task")
            notes = [sample, VaultNote(path: "Ideas/Ideas.md", text: "Ideas")]
            selected = sample.id; text = sample.text; favorites = [sample.path]
        }
    }
    func reload(updateEditor: Bool = false) async {
        guard !demo else { return }
        let before = revision
        await pending?.value
        do {
            let loaded = try await store.notes()
            guard before == revision else { return }
            let oldPaths = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0.path) })
            let renamed = Dictionary(uniqueKeysWithValues: loaded.compactMap { note -> (String, String)? in
                guard let old = oldPaths[note.id], old != note.path else { return nil }
                return (old, note.path)
            })
            if !renamed.isEmpty {
                favorites = favorites.map { renamed[$0] ?? $0 }; persistFavorites()
                recents = recents.map { renamed[$0] ?? $0 }; UserDefaults.standard.set(recents, forKey: "recents")
            }
            notes = loaded
            if updateEditor, let id = selected, let note = loaded.first(where: { $0.id == id }) { text = note.text }
        } catch { self.error = error.localizedDescription }
    }
    func edited(_ value: String) {
        text = value
        guard selected != nil || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        lastEditAt = Date()
        let isNew = selected == nil
        let id = selected ?? UUID(); selected = id
        let path = notes.first(where: { $0.id == id })?.path ?? "\(id.uuidString).md"
        let item = VaultNote(id: id, path: path, text: value)
        if let i = notes.firstIndex(where: { $0.id == id }) { notes[i] = item } else { notes.insert(item, at: 0) }
        revision += 1
        guard !demo else { return }
        let previous = pending
        pending = Task {
            await previous?.value
            do {
                if isNew { try await store.saveCapture(item) }
                else { try await store.saveEditedText(id: id, text: value) }
            } catch { self.error = error.localizedDescription }
        }
    }
    func flush() async { await pending?.value }
    func open(_ note: VaultNote) {
        selected = note.id; text = note.text
        recents.removeAll { $0 == note.path }; recents.insert(note.path, at: 0)
        UserDefaults.standard.set(recents, forKey: "recents")
    }
    func newNote() { selected = nil; text = "" }
    func favorite(_ note: VaultNote) {
        if let i = favorites.firstIndex(of: note.path) { favorites.remove(at: i) } else { favorites.append(note.path) }
        persistFavorites()
    }
    func moveFavorites(_ from: IndexSet, _ to: Int, visible: [String]) {
        var ordered = visible; ordered.move(fromOffsets: from, toOffset: to)
        var iterator = ordered.makeIterator()
        favorites = favorites.map { visible.contains($0) ? (iterator.next() ?? $0) : $0 }
        persistFavorites()
    }
    func persistFavorites() { UserDefaults.standard.set(favorites, forKey: "favorites") }
    func rename(_ note: VaultNote, path: String) {
        let previous = pending
        pending = Task {
            await previous?.value
            do {
                try await store.rename(id: note.id, path: path)
                favorites = favorites.map { $0 == note.path ? path : $0 }; persistFavorites()
                recents = recents.map { $0 == note.path ? path : $0 }; UserDefaults.standard.set(recents, forKey: "recents")
                await reloadAfterWrite()
            } catch { self.error = error.localizedDescription }
        }
    }
    private func reloadAfterWrite() async {
        do { notes = try await store.notes() } catch { self.error = error.localizedDescription }
    }
    func remove(_ note: VaultNote) {
        let previous = pending
        pending = Task {
            await previous?.value
            do {
                try await store.remove(note.id)
                favorites.removeAll { $0 == note.path }; persistFavorites()
                recents.removeAll { $0 == note.path }; UserDefaults.standard.set(recents, forKey: "recents")
                if selected == note.id { newNote() }
                await reloadAfterWrite()
            } catch { self.error = error.localizedDescription }
        }
    }
    func saveSettings() {
        UserDefaults.standard.set(endpoint, forKey: "endpoint"); UserDefaults.standard.set(username, forKey: "username")
        if !Self.keychainWrite(password) { error = "Could not save password." }
    }
    var config: VaultConfig? {
        guard let url = URL(string: endpoint), url.scheme?.lowercased() == "https", url.host != nil, !username.isEmpty else { return nil }
        return VaultConfig(baseURL: url, username: username)
    }
    func importBookmarksOnce() async {
        guard !bookmarkImported, let config, !password.isEmpty, !demo else { return }
        do {
            for path in try await store.bookmarks(config: config, password: password) where !favorites.contains(path) { favorites.append(path) }
            persistFavorites(); bookmarkImported = true; UserDefaults.standard.set(true, forKey: "bookmarksImported")
        } catch { self.error = error.localizedDescription }
    }
    func sync() async {
        guard let config, !password.isEmpty, !demo else { return }
        if syncing { syncAgain = true; return }
        syncing = true
        repeat {
            syncAgain = false
            await flush()
            let editingID = lastEditAt.map { Date().timeIntervalSince($0) < 2 } == true ? selected : nil
            await store.setActiveCapture(editingID)
            let excluded = Set(editingID.map { [$0] } ?? [])
            do { try await store.sync(config: config, password: password, excludingCaptureIDs: excluded); await reload() }
            catch { self.error = error.localizedDescription }
        } while syncAgain
        syncing = false
    }
    func storeAttachments(_ items: [NottsAttachment]) async throws -> String {
        let forbidden = CharacterSet(charactersIn: "\\/:*?\"<>|[]#").union(.controlCharacters)
        var links: [String] = []
        for item in items {
            let base = URL(fileURLWithPath: item.name).lastPathComponent
            let safe = base.components(separatedBy: forbidden).joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            let name = safe.isEmpty ? "Attachment" : safe
            let path = "_attachments/\(UUID().uuidString)/\(name)"
            try await store.saveAttachment(item.data, at: path)
            links.append((item.isImage || name.lowercased().hasSuffix(".pdf") ? "!" : "") + "[[\(path)|\(name)]]")
        }
        return links.joined(separator: "\n")
    }
    func pinPhoto(for note: VaultNote) async -> Data? {
        for path in NoteAttachments.paths(note.text) {
            if let data = try? await NoteAttachments.data(path, relativeTo: note.path, store: store), UIImage(data: data) != nil { return data }
        }
        return nil
    }
    private static let service = "com.jombazi.notts.vault"
    private static var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "password"] }
    private static func keychainRead() -> String {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    private static func keychainWrite(_ value: String) -> Bool {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query; q[kSecValueData as String] = data; q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}

struct EditorScreen: View {
    @EnvironmentObject var model: NotesModel
    @Environment(\.scenePhase) private var phase
    @StateObject private var live = LiveBridge()
    @StateObject private var editing = NottsEditingSession()
    @AppStorage("idleSeconds") private var idleSeconds = 300.0
    @AppStorage("sourceMode") private var sourceMode = false
    @State private var inactiveAt: Date?
    @State private var showLibrary = false
    @State private var libraryVisible = false
    @State private var showSettings = ProcessInfo.processInfo.arguments.contains("-demoSettings")
    @State private var showPins = false
    @State private var attachmentAction: NottsAttachmentAction?
    @State private var inlineImages: [String: UIImage] = [:]
    @State private var restoreKeyboard = false
    @State private var showAttachments = false
    @State private var focused = true
    private var current: VaultNote? { model.notes.first { $0.id == model.selected } }
    private var sheetOpen: Bool { showSettings || showPins || showAttachments || attachmentAction != nil }
    var body: some View {
        NottsPanels(libraryOpen: $showLibrary, onDragStart: { libraryVisible = true }, onSettle: librarySettled) {
            LibraryScreen(model: model, visible: libraryVisible, close: closeLibrary).equatable()
        } editor: {
            NavigationStack {
                NottsEditor(
                    text: Binding(get: { model.text }, set: { model.edited($0) }), focused: $focused,
                    covered: sheetOpen, session: editing, sourceMode: sourceMode,
                    onPasteImage: { data in addAttachments([NottsAttachment(name: "Pasted Image.png", data: data, isImage: true)]) },
                    onAttach: { attachmentAction = $0 }, inlineImages: inlineImages
                )
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { Button(action: openLibrary) { Image(systemName: "sidebar.left") }.accessibilityLabel("Library").accessibilityIdentifier("library.open") }
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button { editing.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                                .disabled(!editing.canUndo).accessibilityLabel("Undo").accessibilityIdentifier("editor.undo")
                            Button { editing.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                                .disabled(!editing.canRedo).accessibilityLabel("Redo").accessibilityIdentifier("editor.redo")
                            if let note = current {
                                Button { model.favorite(note) } label: { Image(systemName: model.favorites.contains(note.path) ? "star.fill" : "star") }.accessibilityLabel("Favorite")
                                Button { Task { await model.flush(); do { try await live.pin(note, source: nil, imageData: await model.pinPhoto(for: note)) } catch { model.error = error.localizedDescription } } } label: { Image(systemName: "pin") }.accessibilityLabel("Pin")
                            }
                            Menu {
                                Button { model.newNote(); focused = true } label: { Label("New note", systemImage: "square.and.pencil") }
                                Button { attachmentAction = .file } label: { Label("Attach File", systemImage: "paperclip") }
                                Button { showAttachments = true } label: { Label("Attachments", systemImage: "photo") }
                                Button { sourceMode.toggle() } label: { Label(sourceMode ? "Live Preview" : "Source", systemImage: "text.alignleft") }
                                Button { showPins = true } label: { Label("Live pins", systemImage: "pin") }
                                Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                            } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("More")
                        }
                    }
            }
        }
        .ignoresSafeArea()
        .task(id: phase) {
            guard phase == .active else { return }
            if attachmentAction == nil, let last = inactiveAt, Date().timeIntervalSince(last) >= idleSeconds { model.newNote(); focused = true }
            inactiveAt = nil
            while !Task.isCancelled {
                await reconcileAndSync()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        .task(id: model.text) {
            await loadInlineImages()
            guard phase == .active else { return }
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            await reconcileAndSync()
        }
        .onChange(of: phase) { value in if value == .background { inactiveAt = Date() } }
        .onReceive(NotificationCenter.default.publisher(for: PinStore.changed)) { _ in
            guard phase == .active else { return }
            Task { await reconcile(updateEditor: true) }
        }
        .onOpenURL { url in Task { do { await model.flush(); if let id = try await live.handle(url, store: model.store) { await model.reload(); if let note = model.notes.first(where: { $0.id == id }) { model.open(note) } } } catch { model.error = error.localizedDescription } } }
        .onChange(of: model.selected) { old, new in
            if old != nil || model.text.isEmpty { editing.reset() }
            if old != new { inlineImages = [:] }
        }
        .sheet(item: $attachmentAction) { action in
            NottsAttachmentSheet(action: action) { result in
                attachmentAction = nil
                switch result {
                case .success(let items): addAttachments(items)
                case .failure(let error): model.error = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: { Task { await reconcileAndSync() } }) { SettingsScreen().environmentObject(model) }
        .sheet(isPresented: $showPins) { LivePinsScreen(bridge: live) }
        .sheet(isPresented: $showAttachments) { AttachmentsScreen(text: model.text, notePath: current?.path ?? "", store: model.store) }
        .alert("Error", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
    }
    private func openLibrary() { libraryVisible = true; showLibrary = true }
    private func closeLibrary() { restoreKeyboard = true; showLibrary = false }
    private func librarySettled(_ open: Bool) {
        libraryVisible = open
        guard !open else { return }
        if restoreKeyboard { focused = true }
        restoreKeyboard = false
    }
    private func addAttachments(_ items: [NottsAttachment]) {
        guard !items.isEmpty else { return }
        let destination = model.selected
        Task {
            do {
                let links = try await model.storeAttachments(items)
                if model.selected == destination { editing.insert("\n" + links + "\n") }
                else if let destination,
                        let note = try await model.store.notes().first(where: { $0.id == destination }) {
                    try await model.store.saveEditedText(id: destination, text: note.text + "\n" + links + "\n")
                    await model.reload()
                }
                await loadInlineImages()
                await reconcileAndSync()
            } catch { model.error = error.localizedDescription }
        }
    }
    private func loadInlineImages() async {
        let body = model.text, path = current?.path ?? ""
        var loaded: [String: UIImage] = [:]
        for ref in NoteAttachments.paths(body) {
            if Task.isCancelled { return }
            if let data = try? await NoteAttachments.data(ref, relativeTo: path, store: model.store),
               let image = UIImage(data: data) { loaded[ref] = image }
        }
        if !Task.isCancelled && body == model.text { inlineImages = loaded }
    }
    @discardableResult private func reconcile(updateEditor: Bool) async -> Bool {
        await model.flush()
        do { try await live.reconcile(into: model.store); await model.reload(updateEditor: updateEditor); return true }
        catch { model.error = error.localizedDescription; return false }
    }
    private func reconcileAndSync() async {
        guard await reconcile(updateEditor: true) else { return }
        await model.importBookmarksOnce()
        await model.sync()
        if let note = current { await live.refresh(note) }
        await loadInlineImages()
    }
}

struct LibraryScreen: View, Equatable {
    let model: NotesModel
    let visible: Bool
    let close: () -> Void
    /// The panel always exists, so typing must not rebuild the whole list while it is off screen.
    nonisolated static func == (a: Self, b: Self) -> Bool { !a.visible && !b.visible }
    @State private var search = ""
    @State private var renameNote: VaultNote?
    @State private var path = ""
    var filtered: [VaultNote] { model.notes.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) || $0.path.localizedCaseInsensitiveContains(search) } }
    var favoritePaths: [String] { model.favorites.filter { p in filtered.contains { $0.path == p } } }
    var folders: [String] { Array(Set(filtered.map { ($0.path as NSString).deletingLastPathComponent })).sorted() }
    var body: some View {
        NavigationStack {
            List {
                Section("Favorites") {
                    ForEach(favoritePaths, id: \.self) { path in if let note = filtered.first(where: { $0.path == path }) { row(note) } }
                        .onMove { model.moveFavorites($0, $1, visible: favoritePaths) }
                }
                Section("Recents") { ForEach(model.recents, id: \.self) { path in if let note = filtered.first(where: { $0.path == path }) { row(note) } } }
                ForEach(folders, id: \.self) { folder in
                    Section(folder.isEmpty ? "Notes" : folder) {
                        ForEach(filtered.filter { ($0.path as NSString).deletingLastPathComponent == folder }) { row($0) }
                    }
                }
            }
            .searchable(text: $search).navigationTitle("Notes")
            .toolbar { ToolbarItem(placement: .topBarLeading) { EditButton() }; ToolbarItem(placement: .topBarTrailing) { Button("Done") { close() } } }
            .alert("Rename", isPresented: Binding(get: { renameNote != nil }, set: { if !$0 { renameNote = nil } })) {
                TextField("Path", text: $path)
                Button("Save") { if let note = renameNote { model.rename(note, path: path) }; renameNote = nil }
                Button("Cancel", role: .cancel) { renameNote = nil }
            }
        }
    }
    func row(_ note: VaultNote) -> some View {
        Button { if model.selected != note.id { model.open(note) }; close() } label: { Text(NoteNaming.display(note)).lineLimit(2) }
            .contextMenu {
                Button { model.favorite(note) } label: { Label("Favorite", systemImage: "star") }
                Button { renameNote = note; path = note.path } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) { model.remove(note) } label: { Label("Delete", systemImage: "trash") }
            }
    }
}

struct SettingsScreen: View {
    @EnvironmentObject var model: NotesModel
    @Environment(\.dismiss) var dismiss
    @AppStorage("idleSeconds") private var idleSeconds = 300.0
    var body: some View {
        NavigationStack {
            Form {
                TextField("HTTPS URL", text: $model.endpoint).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("Username", text: $model.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $model.password)
                Stepper("Idle timeout: \(Int(idleSeconds)) seconds", value: $idleSeconds, in: 0...86400, step: 60)
                NavigationLink("Live card") { LiveCardSettings() }
            }.navigationTitle("Settings")
                .toolbar { Button("Done") { model.saveSettings(); dismiss() } }
        }
    }
}

private enum NoteAttachments {
    static func paths(_ text: String) -> [String] {
        let patterns = ["!\\[\\[([^\\]]+)\\]\\]", "\\[\\[(_attachments/[^\\]]+)\\]\\]", "!?\\[[^\\]]*\\]\\(([^)]+)\\)"]
        let ns = text as NSString
        var seen = Set<String>()
        return patterns.flatMap { pattern in
            (try? NSRegularExpression(pattern: pattern))?.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) } ?? []
        }.filter { ref in
            let base = ref.split(separator: "|", maxSplits: 1).first.map(String.init) ?? ref
            return !base.contains(":") && !base.lowercased().hasSuffix(".md") && seen.insert(ref).inserted
        }
    }
    static func data(_ reference: String, relativeTo notePath: String, store: VaultStore) async throws -> Data? {
        guard let target = reference.split(separator: "|", maxSplits: 1).first?.removingPercentEncoding,
              !target.isEmpty, !target.hasPrefix("/"), !target.contains(":") else { return nil }
        var parts = notePath.split(separator: "/").dropLast().map(String.init)
        for component in target.split(separator: "/") {
            if component == "." { continue }
            if component == ".." { guard !parts.isEmpty else { return nil }; parts.removeLast() }
            else { parts.append(String(component)) }
        }
        let relative = parts.joined(separator: "/")
        if let data = try await store.attachment(relative) { return data }
        if !target.contains(".."), target != relative, let data = try await store.attachment(target) { return data }
        if !target.contains("/") { return try await store.attachment("_attachments/" + target) }
        return nil
    }
}
struct AttachmentsScreen: View {
    let text: String
    let notePath: String
    let store: VaultStore
    @Environment(\.dismiss) private var dismiss
    @State private var images: [String: UIImage] = [:]
    @State private var preview: Preview?
    @State private var previewError: String?
    struct Preview: Identifiable { let id = UUID(); let directory: URL; let url: URL }
    var paths: [String] { NoteAttachments.paths(text) }
    var body: some View {
        NavigationStack {
            List(paths, id: \.self) { path in
                Button { Task { await open(path) } } label: {
                    VStack(alignment: .leading) {
                        Text(path.split(separator: "|").last?.description ?? path)
                        if let image = images[path] { Image(uiImage: image).resizable().scaledToFit() }
                    }
                }
            }.navigationTitle("Attachments")
                .toolbar { Button("Done") { dismiss() } }
                .task { for path in paths { if let data = try? await NoteAttachments.data(path, relativeTo: notePath, store: store), let image = UIImage(data: data) { images[path] = image } } }
                .sheet(item: $preview, onDismiss: cleanPreview) { item in NottsFilePreview(url: item.url) }
                .alert("Error", isPresented: Binding(get: { previewError != nil }, set: { if !$0 { previewError = nil } })) {
                    Button("OK") { previewError = nil }
                } message: { Text(previewError ?? "") }
        }
    }
    @State private var previewDirectory: URL?
    private func cleanPreview() {
        if let directory = previewDirectory { try? FileManager.default.removeItem(at: directory) }
        previewDirectory = nil
    }
    private func open(_ reference: String) async {
        do {
            guard let data = try await NoteAttachments.data(reference, relativeTo: notePath, store: store) else {
                previewError = "Attachment not available offline."
                return
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NottsPreview-\(UUID().uuidString)", isDirectory: true)
            let original = reference.split(separator: "|").first.map(String.init) ?? "Attachment"
            let name = URL(fileURLWithPath: original.removingPercentEncoding ?? original).lastPathComponent
            let safe = name == "." || name == ".." || name.isEmpty ? "Attachment" : name
            let url = dir.appendingPathComponent(safe, isDirectory: false)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            do { try data.write(to: url, options: .atomic) }
            catch { try? FileManager.default.removeItem(at: dir); throw error }
            previewDirectory = dir
            preview = Preview(directory: dir, url: url)
        } catch { previewError = error.localizedDescription }
    }
}
#endif
