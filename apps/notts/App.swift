import Foundation
#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Security

@main struct NottsApp: App {
    @StateObject private var model = NotesModel()
    var body: some Scene { WindowGroup { EditorScreen().environmentObject(model) } }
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
    private var bookmarkImported = UserDefaults.standard.bool(forKey: "bookmarksImported")
    private let demo = ProcessInfo.processInfo.arguments.contains("-demo")

    init() {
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
            notes = loaded
            if updateEditor, let id = selected, let note = loaded.first(where: { $0.id == id }) { text = note.text }
        } catch { self.error = error.localizedDescription }
    }
    func edited(_ value: String) {
        text = value
        guard selected != nil || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let id = selected ?? UUID(); selected = id
        let path = notes.first(where: { $0.id == id })?.path ?? "\(id.uuidString).md"
        let item = VaultNote(id: id, path: path, text: value)
        if let i = notes.firstIndex(where: { $0.id == id }) { notes[i] = item } else { notes.insert(item, at: 0) }
        revision += 1
        guard !demo else { return }
        let previous = pending
        pending = Task {
            await previous?.value
            do { try await store.save(item) } catch { self.error = error.localizedDescription }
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
        var item = note; item.path = path
        let previous = pending
        pending = Task {
            await previous?.value
            do {
                try await store.save(item)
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
            do { try await store.sync(config: config, password: password); await reload() }
            catch { self.error = error.localizedDescription }
        } while syncAgain
        syncing = false
    }
    func addAttachment(_ data: Data, name: String) async {
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        let path = "_attachments/\(UUID().uuidString)-\(safeName)"
        do { try await store.saveAttachment(data, at: path); edited(text + (text.isEmpty ? "" : "\n") + "![[\(path)]]") }
        catch { self.error = error.localizedDescription }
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
    @AppStorage("idleSeconds") private var idleSeconds = 300.0
    @State private var inactiveAt: Date?
    @State private var showLibrary = false
    @State private var showSettings = ProcessInfo.processInfo.arguments.contains("-demoSettings")
    @State private var showPins = false
    @State private var showImporter = false
    @State private var showAttachments = false
    @State private var focused = true
    private var current: VaultNote? { model.notes.first { $0.id == model.selected } }
    var body: some View {
        NavigationStack {
            NoteField(text: Binding(get: { model.text }, set: { model.edited($0) }), focused: $focused, onPasteImage: { data in Task { await model.addAttachment(data, name: "image.png") } })
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button { showLibrary = true } label: { Image(systemName: "sidebar.left") }.accessibilityLabel("Library") }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if let note = current {
                            Button { model.favorite(note) } label: { Image(systemName: model.favorites.contains(note.path) ? "star.fill" : "star") }.accessibilityLabel("Favorite")
                            Button { Task { await model.flush(); do { try await live.pin(note, source: nil, imageData: await model.pinPhoto(for: note)) } catch { model.error = error.localizedDescription } } } label: { Image(systemName: "pin") }.accessibilityLabel("Pin")
                        }
                        Menu {
                            Button { model.newNote(); focused = true } label: { Label("New note", systemImage: "square.and.pencil") }
                            Button { showImporter = true } label: { Label("Add attachment", systemImage: "paperclip") }
                            Button { showAttachments = true } label: { Label("Attachments", systemImage: "photo") }
                            Button { showPins = true } label: { Label("Live pins", systemImage: "pin") }
                            Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                        } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("More")
                    }
                }
                .task(id: phase) {
                    guard phase == .active else { return }
                    if let last = inactiveAt, Date().timeIntervalSince(last) >= idleSeconds { model.newNote(); focused = true }
                    inactiveAt = nil
                    while !Task.isCancelled {
                        await reconcileAndSync()
                        try? await Task.sleep(nanoseconds: 30_000_000_000)
                    }
                }
                .task(id: model.text) {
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
                .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data]) { result in
                    switch result {
                    case .success(let url):
                        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                        do { let data = try Data(contentsOf: url); Task { await model.addAttachment(data, name: url.lastPathComponent) } } catch { model.error = error.localizedDescription }
                    case .failure(let error): model.error = error.localizedDescription
                    }
                }
                .sheet(isPresented: $showLibrary) { LibraryScreen().environmentObject(model) }
                .sheet(isPresented: $showSettings, onDismiss: { Task { await reconcileAndSync() } }) { SettingsScreen().environmentObject(model) }
                .sheet(isPresented: $showPins) { LivePinsScreen(bridge: live) }
                .sheet(isPresented: $showAttachments) { AttachmentsScreen(text: model.text, notePath: current?.path ?? "", store: model.store) }
                .alert("Error", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
        }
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
    }
}

struct LibraryScreen: View {
    @EnvironmentObject var model: NotesModel
    @Environment(\.dismiss) var dismiss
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
            .toolbar { ToolbarItem(placement: .topBarLeading) { EditButton() }; ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .alert("Rename", isPresented: Binding(get: { renameNote != nil }, set: { if !$0 { renameNote = nil } })) {
                TextField("Path", text: $path)
                Button("Save") { if let note = renameNote { model.rename(note, path: path) }; renameNote = nil }
                Button("Cancel", role: .cancel) { renameNote = nil }
            }
        }
    }
    func row(_ note: VaultNote) -> some View {
        Button { model.open(note); dismiss() } label: { Text(note.path).lineLimit(2) }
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
        let patterns = ["!\\[\\[([^\\]]+)\\]\\]", "!\\[[^\\]]*\\]\\(([^)]+)\\)"]
        let ns = text as NSString
        var seen = Set<String>()
        return patterns.flatMap { pattern in
            (try? NSRegularExpression(pattern: pattern))?.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) } ?? []
        }.filter { seen.insert($0).inserted }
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
    var paths: [String] { NoteAttachments.paths(text) }
    var body: some View {
        NavigationStack {
            List(paths, id: \.self) { path in
                VStack(alignment: .leading) {
                    Text(path)
                    if let image = images[path] { Image(uiImage: image).resizable().scaledToFit() }
                }
            }.navigationTitle("Attachments")
                .toolbar { Button("Done") { dismiss() } }
                .task { for path in paths { if let data = try? await NoteAttachments.data(path, relativeTo: notePath, store: store), let image = UIImage(data: data) { images[path] = image } } }
        }
    }
}
struct NoteStyle: Equatable {
    var size: CGFloat = 17
    var ink = UIColor(red: 0.945, green: 0.949, blue: 0.965, alpha: 1)
    var accent = UIColor(red: 1.0, green: 0.624, blue: 0.102, alpha: 1)
    var centered = false

    init() {}
    var font: UIFont { .systemFont(ofSize: size, weight: .semibold) }
    var attributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = centered ? .center : .natural
        paragraph.paragraphSpacing = size * 0.22
        return [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
    }
}


struct NoteField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var style = NoteStyle()
    var onPasteImage: ((Data) -> Void)? = nil

    /// Accepts pasted images (handed to `onPasteImage`) as well as text.
    final class PasteView: UITextView {
        var onPasteImage: ((Data) -> Void)?

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)) && onPasteImage != nil && UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            let board = UIPasteboard.general
            if let onPasteImage, board.hasImages, let data = board.data(forPasteboardType: UTType.image.identifier)
                ?? board.image?.jpegData(compressionQuality: 0.9) {
                onPasteImage(data)
            }
            if board.hasStrings { super.paste(sender) }
        }
    }

    /// A checkbox inside the text; stands for `- [ ]` or `- [x]`.
    final class Box: NSTextAttachment {
        let done: Bool

        init(done: Bool, style: NoteStyle) {
            self.done = done
            super.init(data: nil, ofType: nil)
            let config = UIImage.SymbolConfiguration(pointSize: style.font.pointSize * 1.05, weight: .semibold)
            let symbol = UIImage(systemName: done ? "checkmark.square.fill" : "square", withConfiguration: config)
            image = symbol?.withTintColor(done ? style.accent : style.ink.withAlphaComponent(0.8), renderingMode: .alwaysOriginal)
            let size = image?.size ?? .zero
            bounds = CGRect(x: 0, y: (style.font.capHeight - size.height) / 2, width: size.width, height: size.height)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }

    static func box(_ done: Bool, _ style: NoteStyle) -> NSAttributedString {
        let box = NSMutableAttributedString(attachment: Box(done: done, style: style))
        box.addAttributes(style.attributes, range: NSRange(location: 0, length: box.length))
        return box
    }

    /// Note text → text box contents.
    static func styled(_ text: String, _ style: NoteStyle) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let attributes = style.attributes
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 { out.append(NSAttributedString(string: "\n", attributes: attributes)) }
            if let item = Pin.item(line) {
                out.append(box(item.done, style))
                out.append(NSAttributedString(string: " " + item.text, attributes: attributes))
            } else {
                out.append(NSAttributedString(string: line, attributes: attributes))
            }
        }
        updateCompletionStyles(in: out)
        return out
    }

    static func updateCompletionStyles(in text: NSMutableAttributedString) {
        let full = NSRange(location: 0, length: text.length)
        guard full.length > 0 else { return }
        let string = text.string as NSString
        var completed: [NSRange] = []
        text.enumerateAttribute(.attachment, in: full) { attachment, range, _ in
            guard let box = attachment as? Box, box.done else { return }
            for index in range.location..<NSMaxRange(range)
                where index == 0 || string.character(at: index - 1) == 10 {
                var end = 0
                string.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: index, length: 0))
                if end > index + 1 { completed.append(NSRange(location: index + 1, length: end - index - 1)) }
            }
        }
        text.beginEditing()
        text.removeAttribute(.strikethroughStyle, range: full)
        for range in completed { text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        text.endEditing()
    }

    /// Text box contents → note text.
    static func plain(_ styled: NSAttributedString) -> String {
        var out = ""
        let string = styled.string as NSString
        styled.enumerateAttribute(.attachment, in: NSRange(location: 0, length: styled.length)) { value, range, _ in
            if let box = value as? Box {
                // Only a box at the start of a line is an item; a box merged into a line is dropped.
                for index in range.location..<NSMaxRange(range)
                    where index == 0 || string.character(at: index - 1) == 10 {
                    out += box.done ? "- [x]" : "- [ ]"
                }
            } else {
                out += string.substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
            }
        }
        return out
    }

    func makeUIView(context: Context) -> UITextView {
        let view = PasteView()
        view.onPasteImage = onPasteImage
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.keyboardAppearance = .dark
        view.autocapitalizationType = .sentences
        view.alwaysBounceVertical = false
        view.delegate = context.coordinator
        view.accessibilityLabel = "Note"
        view.tintColor = style.ink
        view.attributedText = Self.styled(text, style)
        view.typingAttributes = style.attributes
        context.coordinator.applied = style

        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.barStyle = .black
        let checklist = UIBarButtonItem(image: UIImage(systemName: "checklist"), style: .plain,
                                        target: context.coordinator, action: #selector(Coordinator.checklist))
        checklist.tintColor = UIColor(red: 1.0, green: 0.624, blue: 0.102, alpha: 1)
        checklist.accessibilityLabel = "Checklist"
        bar.items = [checklist, UIBarButtonItem(systemItem: .flexibleSpace)]
        bar.sizeToFit()
        view.inputAccessoryView = bar

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        context.coordinator.view = view
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        let restyle = context.coordinator.applied != style
        if view.markedTextRange == nil && (restyle || Self.plain(view.attributedText) != text) {
            let selection = view.selectedRange
            view.attributedText = Self.styled(text, style)
            view.typingAttributes = style.attributes
            view.tintColor = style.ink
            context.coordinator.applied = style
            view.selectedRange = NSRange(location: min(selection.location, view.textStorage.length), length: min(selection.length, max(0, view.textStorage.length - min(selection.location, view.textStorage.length))))
        }
        if !focused && view.isFirstResponder { view.resignFirstResponder() }
        if focused && !view.isFirstResponder { DispatchQueue.main.async { view.becomeFirstResponder() } }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: NoteField
        var applied: NoteStyle?
        weak var view: UITextView?
        var style: NoteStyle { parent.style }
        init(_ parent: NoteField) { self.parent = parent }

        /// Sends the text up; typed or pasted `- [ ]` become boxes.
        func changed(_ view: UITextView) {
            let text = NoteField.plain(view.attributedText)
            if view.markedTextRange == nil {
                let styled = NoteField.styled(text, style)
                if styled.length != view.attributedText.length {
                    var selection = view.selectedRange
                    selection.location = max(0, min(styled.length, selection.location - (view.attributedText.length - styled.length)))
                    selection.length = 0
                    view.attributedText = styled
                    view.selectedRange = selection
                } else {
                    NoteField.updateCompletionStyles(in: view.textStorage)
                }
            }
            view.typingAttributes = style.attributes
            parent.text = text
        }

        func textViewDidChange(_ view: UITextView) { changed(view) }

        func textViewDidChangeSelection(_ view: UITextView) {
            if view.markedTextRange == nil { view.typingAttributes = style.attributes }
        }

        func textViewDidBeginEditing(_ view: UITextView) { parent.focused = true }
        func textViewDidEndEditing(_ view: UITextView) { parent.focused = false }

        func isBox(_ view: UITextView, _ index: Int) -> Bool {
            index >= 0 && index < view.textStorage.length && view.textStorage.attribute(.attachment, at: index, effectiveRange: nil) is Box
        }

        /// Return on an item starts a new item; Return on an empty item ends the list.
        /// Backspace next to a box removes the box and its space together, leaving a plain line.
        func removeBox(_ view: UITextView, deleting range: NSRange) -> Bool {
            guard range.length == 1 else { return false }
            let storage = view.textStorage
            let string = storage.string as NSString
            let at = range.location
            func space(_ index: Int) -> Int { index < string.length && string.character(at: index) == 32 ? 1 : 0 }
            var cut: NSRange
            if isBox(view, at) {                                         // the box itself
                cut = NSRange(location: at, length: 1 + space(at + 1))
            } else if string.character(at: at) == 32 && isBox(view, at - 1) {   // the space after it
                cut = NSRange(location: at - 1, length: 2)
            } else if string.character(at: at) == 10 && isBox(view, at + 1) {   // joining an item line upward
                cut = NSRange(location: at, length: 2 + space(at + 2))
            } else {
                return false
            }
            storage.deleteCharacters(in: cut)
            view.selectedRange = NSRange(location: cut.location, length: 0)
            changed(view)
            return true
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText string: String) -> Bool {
            if string.isEmpty, view.markedTextRange == nil, removeBox(view, deleting: range) { return false }
            guard string == "\n", range.length == 0, view.markedTextRange == nil else { return true }
            let storage = view.textStorage
            let line = (storage.string as NSString).lineRange(for: NSRange(location: range.location, length: 0))
            guard isBox(view, line.location), range.location > line.location else { return true }
            let content = (storage.string as NSString).substring(with: line)
                .replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if content.isEmpty {
                let end = (storage.string as NSString).substring(with: line).hasSuffix("\n") ? line.length - 1 : line.length
                storage.replaceCharacters(in: NSRange(location: line.location, length: end), with: "")
                view.selectedRange = NSRange(location: line.location, length: 0)
            } else {
                let insert = NSMutableAttributedString(string: "\n", attributes: style.attributes)
                insert.append(NoteField.box(false, style))
                insert.append(NSAttributedString(string: " ", attributes: style.attributes))
                storage.replaceCharacters(in: range, with: insert)
                view.selectedRange = NSRange(location: range.location + insert.length, length: 0)
            }
            changed(view)
            return false
        }

        /// Keyboard bar: makes the selected lines checklist items, or plain lines if they all are.
        @objc func checklist() {
            guard let view else { return }
            let storage = view.textStorage
            let string = storage.string as NSString
            let lines = string.lineRange(for: view.selectedRange)
            var starts: [Int] = []
            var location = lines.location
            repeat {
                let line = string.lineRange(for: NSRange(location: location, length: 0))
                starts.append(line.location)
                location = NSMaxRange(line)
            } while location < NSMaxRange(lines)
            let adding = starts.contains { !isBox(view, $0) }
            var selection = view.selectedRange
            for start in starts.reversed() {
                if adding && !isBox(view, start) {
                    let insert = NSMutableAttributedString(attributedString: NoteField.box(false, style))
                    insert.append(NSAttributedString(string: " ", attributes: style.attributes))
                    storage.insert(insert, at: start)
                    if start <= selection.location { selection.location += insert.length }
                    else if start < NSMaxRange(selection) { selection.length += insert.length }
                } else if !adding {
                    let length = start + 1 < storage.length && (storage.string as NSString).character(at: start + 1) == 32 ? 2 : 1
                    storage.deleteCharacters(in: NSRange(location: start, length: length))
                    if start < selection.location { selection.location -= min(length, selection.location - start) }
                    else if start < NSMaxRange(selection) { selection.length = max(0, selection.length - length) }
                }
            }
            view.selectedRange = selection
            changed(view)
        }

        /// The box under a tap, if any.
        func box(at point: CGPoint, in view: UITextView) -> Int? {
            guard let position = view.closestPosition(to: point) else { return nil }
            let offset = view.offset(from: view.beginningOfDocument, to: position)
            for index in [offset, offset - 1] where isBox(view, index) {
                guard let start = view.position(from: view.beginningOfDocument, offset: index),
                      let end = view.position(from: start, offset: 1),
                      let range = view.textRange(from: start, to: end) else { continue }
                if view.firstRect(for: range).insetBy(dx: -12, dy: -8).contains(point) { return index }
            }
            return nil
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view, let index = box(at: gesture.location(in: view), in: view),
                  let box = view.textStorage.attribute(.attachment, at: index, effectiveRange: nil) as? Box else { return }
            let selection = view.selectedRange
            view.textStorage.replaceCharacters(in: NSRange(location: index, length: 1), with: NoteField.box(!box.done, style))
            view.selectedRange = selection
            changed(view)
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let view else { return false }
            return box(at: gesture.location(in: view), in: view) != nil
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

#endif
