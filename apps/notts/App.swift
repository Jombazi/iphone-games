import Foundation
#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Security

@main struct NottsApp: App {
    @StateObject private var model = NotesModel.shared
    init() {
        // A box ticked on the Lock Screen goes into its note right away, even while Notts is in the background.
        PinStore.carry = { await NotesModel.shared.carryTicks() }
        // The Watch can start Notts in the background to hand over a dictated note.
        WatchPhone.received = { Task { await NotesModel.shared.dictated() } }
        WatchPhone.prepare = { await NotesModel.shared.refreshWatch() }
        _ = LiveBridge.shared
    }
    var body: some Scene {
        WindowGroup { EditorScreen().environmentObject(model).preferredColorScheme(.dark).tint(Color(Theme.tint)) }
    }
}

/// Asks iOS to keep the app running for a moment after it is closed.
@MainActor final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid
    init() { id = UIApplication.shared.beginBackgroundTask(withName: "Sync") { self.end() } }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

@MainActor final class NotesModel: ObservableObject {
    static let shared = NotesModel()
    @Published var notes: [VaultNote] = []
    /// The open note as the editor shows it; NoteFrame knows how that differs from the file.
    @Published var text = ""
    @Published var selected: UUID?
    private var frame = NoteFrame()
    private var summaries: [UUID: (note: VaultNote, summary: NoteNaming.Summary)] = [:]
    @Published var error: String?
    @Published var settingsOpen = ProcessInfo.processInfo.arguments.contains("-demoSettings")
    /// Paths, in the order of the list. The Windows app also bookmarks other files; they are kept but not listed.
    @Published var bookmarks = UserDefaults.standard.stringArray(forKey: "favorites") ?? []
    /// The bookmarks as this iPhone and the server last agreed on them. Up to 4.6 that was another file, under another key.
    private var syncedBookmarks = UserDefaults.standard.stringArray(forKey: "bookmarksShared")
    @Published var folders: [String] = []
    /// Where the open, still empty note will go.
    @Published var newFolder = NotesModel.defaultFolder
    private static var defaultFolder: String { UserDefaults.standard.string(forKey: "newNoteFolder") ?? "" }
    @Published var endpoint = UserDefaults.standard.string(forKey: "endpoint") ?? ""
    @Published var username = UserDefaults.standard.string(forKey: "username") ?? ""
    @Published var password = ""
    let store: VaultStore
    private var pending: Task<Void, Never>?
    /// The newest text of a note whose save hasn't started. Every save writes the whole journal, so letters are saved in groups.
    private final class Unsaved {
        var note: VaultNote
        let isNew: Bool
        init(_ note: VaultNote, isNew: Bool) { self.note = note; self.isNew = isNew }
    }
    private var unsaved: Unsaved?
    @Published private(set) var syncing = false
    /// Why the last sync failed, until one works again.
    @Published private(set) var syncProblem: String?
    @Published private(set) var lastSync = UserDefaults.standard.object(forKey: "lastSync") as? Date
    private var syncAgain = false
    /// Notes deleted, renamed, moved or bookmarked so far. Each one is followed by a sync.
    @Published private(set) var changes = 0
    /// Nobody types while the app is away, so a sync then takes the open note too.
    private var away = false
    private var revision = 0
    private var lastEditAt: Date?
    private var savedPassword = ""
    private let demo = ProcessInfo.processInfo.arguments.contains("-demo")

    init() {
        #if targetEnvironment(simulator)
        let pairVault = FileManager.default.temporaryDirectory.appendingPathComponent("PairVault")
        if ProcessInfo.processInfo.arguments.contains("-pairVault") {
            UserDefaults.standard.set(true, forKey: "pairVault")
        } else if UserDefaults.standard.bool(forKey: "pairVault"), !ProcessInfo.processInfo.arguments.contains("-nottsUITests") {
            // Started by the Watch in the pair test, so without arguments.
            store = VaultStore(directory: pairVault)
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-nottsUITests") {
            store = VaultStore(directory: ProcessInfo.processInfo.arguments.contains("-pairVault") ? pairVault : FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            bookmarks = []; syncedBookmarks = nil; endpoint = ""; username = ""
            Prefs.reset()
            UserDefaults.standard.removeObject(forKey: "sourceMode")
            #if NOTTS_TESTS
            if ProcessInfo.processInfo.arguments.contains("-nottsImmediateIdle") {
                UserDefaults.standard.set(0.0, forKey: "idleSeconds")
            }
            if TestServer.start() { endpoint = TestServer.address; username = "test"; password = "test"; savedPassword = "test" }
            #endif
            if ProcessInfo.processInfo.arguments.contains("-nottsSamples") { addSamples() }
            for old in WatchInbox.phone.notes() { try? WatchInbox.phone.remove(old.id) }
            if ProcessInfo.processInfo.arguments.contains("-nottsDictated"), let note = WatchPin(dictated: "Buy bread") { try? WatchInbox.phone.add(note) }
            if ProcessInfo.processInfo.arguments.contains("-pairTest") { followPairTest() }
            if ProcessInfo.processInfo.arguments.contains("-nottsCode") {
                pending = Task {
                    try? await store.save(VaultNote(path: "Commands.md", text: "Commands\n```sh\nls -la\ncd /opt\n```\nUse `git pull` then `git push`\nكلمة السر `abc 123`\nA longer line that goes on to the next one and ends with `docker compose up -d`\nEnd"))
                    notes = (try? await store.notes()) ?? []
                }
            }
            return
        }
        #endif
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notts", isDirectory: true)
        store = VaultStore(directory: dir)
        password = Self.keychainRead(); savedPassword = password
        if demo {
            let sample = VaultNote(path: "Projects/Welcome.md", text: "Notts\n- [ ] First task\n- [x] Completed task")
            notes = [sample, VaultNote(path: "Ideas/Ideas.md", text: "Ideas")]
            selected = sample.id; text = sample.text; bookmarks = [sample.path]
        }
    }
    #if targetEnvironment(simulator)
    /// Changes the vault when the pair test asks for it with a file, while the Watch app is open or closed.
    private func followPairTest() {
        Task {
            @MainActor func step(_ name: String) async {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                while !FileManager.default.fileExists(atPath: file.path) { try? await Task.sleep(for: .milliseconds(300)) }
                try? FileManager.default.removeItem(at: file)
            }
            @MainActor func write(_ text: String) async throws {
                let id = UUID()
                try await store.saveCapture(VaultNote(id: id, path: "\(id.uuidString).md", text: text, titled: true))
                await reload(); changes += 1
            }
            do {
                LiveBridge.shared.unpinAll()
                for i in 1...150 { try await store.save(VaultNote(path: "Many/Note \(i).md", text: "Note \(i)\n" + String(repeating: "سطر line ", count: 60))) }
                await reload(); changes += 1
                await step("pin")
                if let note = notes.first(where: { $0.path == "Obsidian/Heating.md" }) { try? await LiveBridge.shared.pin(note) }
                await step("later"); try await write("Added later")
                await step("closed"); try await write("While closed"); LiveBridge.shared.unpinAll()
            } catch { self.error = error.localizedDescription }
        }
    }
    /// Notes like the ones Obsidian and Joplin leave in a vault, for the UI tests.
    private func addSamples() {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 500)).pngData { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 500))
            UIColor.systemOrange.setFill(); context.cgContext.fillEllipse(in: CGRect(x: 300, y: 100, width: 300, height: 300))
        }
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            for page in 1...3 {
                context.beginPage()
                ("Page \(page)" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 40)])
            }
        }
        pending = Task {
            do {
                try await store.saveAttachment(picture, at: "Obsidian/_attachments/Door.png")
                try await store.saveAttachment(pdf, at: "Obsidian/_attachments/Manual.pdf")
                try await store.save(VaultNote(path: "Obsidian/Heating.md", text: "![[Manual.pdf]]\nBoiler"))
                try await store.save(VaultNote(path: "Obsidian/Router.md", text: "---\njoplin_id: \"1\"\ntags:\n  - FAV\n---\n\nHallway **shelf**\n- [ ] ~~Old~~ password"))
                try await store.save(VaultNote(path: "Obsidian/Door.md", text: "![[Door.png]]\nFront door"))
                try await store.save(VaultNote(path: "Obsidian/Empty.md", text: ""))
                try await store.save(VaultNote(path: "Obsidian/رحلة.md", text: "- [ ] جواز السفر\n- [x] شاحن iPhone\n1. الخروج الساعة 7 صباحا ثم الاتصال بالفندق قبل الوصول بوقت كاف\n> مهم\n- Milk 2%\n- حليب 2%\n2026\nBring the map"))
                notes = try await store.notes()
            } catch { self.error = error.localizedDescription }
        }
    }
    #endif
    func summary(_ note: VaultNote) -> NoteNaming.Summary {
        if let old = summaries[note.id], old.note == note, old.note.titled == note.titled { return old.summary }
        let new = NoteNaming.summary(note)
        summaries[note.id] = (note, new)
        return new
    }
    func reload(updateEditor: Bool = false) async {
        guard !demo else { return }
        let before = revision
        await pending?.value
        do {
            let loaded = try await store.notes()
            guard before == revision else { return }
            show(loaded)
            // Compared as files: what the editor shows can differ from the file without being a change.
            if updateEditor, let id = selected, let note = loaded.first(where: { $0.id == id }), frame.file(text).text != note.text {
                text = frame.shown(note.text)
            }
        } catch { self.error = error.localizedDescription }
    }
    /// Bookmarks are kept by path, so they follow notes that got another name or folder.
    private func show(_ loaded: [VaultNote]) {
        let old = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0.path) })
        let paths = Set(loaded.map(\.path))
        var renamed: [String: String] = [:]
        // A copy made because of a conflict leaves the bookmark to the note that kept the name.
        for note in loaded { if let path = old[note.id], path != note.path, !paths.contains(path) { renamed[path] = note.path } }
        if !renamed.isEmpty { bookmarks = bookmarks.map { renamed[$0] ?? $0 }; persistBookmarks() }
        notes = loaded
        stale = false
        // The open note's title is its file name: a new name goes on its first line.
        if let old = frame.name, let note = loaded.first(where: { $0.id == selected }), let new = NoteFrame.fileName(note), new != old {
            let file = frame.file(text)
            guard file.named else { return }
            frame.name = new
            text = frame.shown(file.text)
        }
    }
    func edited(_ value: String) {
        text = value
        guard selected != nil || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        lastEditAt = Date()
        let id = selected ?? UUID(), index = notes.firstIndex { $0.id == id }, old = index.map { notes[$0] }
        // Also when the open note was deleted elsewhere: what is typed then becomes a new note.
        if old == nil { frame = NoteFrame(); selected = id; remember(id) }
        let file = frame.file(value)
        if !file.named { frame.name = nil }
        let item = VaultNote(id: id, path: old?.path ?? NoteNaming.join(newFolder, "\(id.uuidString).md"), text: file.text,
                             modified: Date(), titled: file.named ? old?.titled : true)
        if let index { notes[index] = item } else { notes.insert(item, at: 0) }
        revision += 1
        guard !demo else { return }
        if let unsaved, unsaved.note.id == id { unsaved.note = item; return }
        let next = Unsaved(item, isNew: old == nil), previous = pending
        unsaved = next
        Task { await store.setActiveCapture(id) }
        pending = Task {
            await previous?.value
            try? await Task.sleep(for: .milliseconds(300))
            if unsaved === next { unsaved = nil }
            do {
                if next.isNew { try await store.saveCapture(next.note) }
                else { try await store.saveEditedText(id: next.note.id, text: next.note.text, titled: next.note.titled) }
            } catch { self.error = error.localizedDescription }
        }
    }
    func flush() async { await pending?.value }
    func open(_ note: VaultNote) {
        frame = NoteFrame(note)
        selected = note.id; text = frame.shown(note.text)
        remember(note.id)
    }
    private func remember(_ id: UUID) { UserDefaults.standard.set(id.uuidString, forKey: "lastNote") }
    /// False when there is no such note any more, or something is already open.
    func openLast() -> Bool {
        guard selected == nil, text.isEmpty, let id = UserDefaults.standard.string(forKey: "lastNote"),
              let note = notes.first(where: { $0.id.uuidString == id }) else { return false }
        open(note)
        return true
    }
    func newNote() { frame = NoteFrame(); selected = nil; text = ""; newFolder = Self.defaultFolder }
    func carryTicks() async {
        await flush()
        do { try await LiveBridge.shared.reconcile(into: store) } catch { self.error = error.localizedDescription }
    }
    /// The last notes that came from the Watch, so that one sent twice, or deleted since, isn't made again.
    var dictatedIDs: [UUID] { (UserDefaults.standard.stringArray(forKey: "dictated") ?? []).compactMap(UUID.init(uuidString:)) }
    /// True until the vault is loaded, and while it has a dictated note that `notes` lacks.
    private var stale = true
    private var taking: Task<Bool, Never>?
    /// Puts notes dictated on the Watch in the vault. True when there were any.
    @discardableResult func takeDictated() async -> Bool {
        guard !demo else { return false }
        while let taking { _ = await taking.value }
        let task = Task { () -> Bool in
            defer { taking = nil }
            return await takeNew()
        }
        taking = task
        return await task.value
    }
    private func takeNew() async -> Bool {
        var found = false
        do {
            while let new = WatchInbox.phone.notes().first {
                let known = try await store.notes().contains { $0.id == new.id }
                if !known, !dictatedIDs.contains(new.id) {
                    stale = true
                    try await store.saveCapture(VaultNote(id: new.id, path: NoteNaming.join(Self.defaultFolder, "\(new.id.uuidString).md"),
                                                          text: new.text, modified: new.date ?? Date(), titled: true))
                    found = true
                }
                UserDefaults.standard.set((dictatedIDs.filter { $0 != new.id }.map(\.uuidString) + [new.id.uuidString]).suffix(200) as [String], forKey: "dictated")
                try WatchInbox.phone.remove(new.id)
            }
        } catch { self.error = error.localizedDescription }
        return found
    }
    /// The Watch must never be told about a dictated note before `notes` has it, or the note disappears there.
    func refreshWatch(file: Bool = false) async {
        if await takeDictated() { changes += 1 }
        for _ in 0..<5 where stale { await reload() }
        guard !stale else { return }
        await LiveBridge.shared.sendNotes(notes, file: file)
    }
    func dictated() async {
        let time = BackgroundTime()
        await refreshWatch(file: true)
        // In the background nothing else would sync it.
        let automatic = (UserDefaults.standard.object(forKey: "syncSeconds") as? Double ?? 30) > 0
        if automatic, !settingsOpen, UIApplication.shared.applicationState != .active { await sync(); await synced() }
        time.end()
    }
    func loadFolders() async {
        await flush()
        do { folders = try await store.folders() } catch { self.error = error.localizedDescription }
    }
    /// The top of the vault first.
    func folderChoices(including folder: String) -> [String] {
        [""] + (folder.isEmpty || folders.contains(folder) ? folders : folders + [folder])
    }
    func bookmark(_ note: VaultNote) {
        if let i = bookmarks.firstIndex(of: note.path) { bookmarks.remove(at: i) } else { bookmarks.append(note.path) }
        persistBookmarks(); changes += 1
    }
    func moveBookmarks(_ from: IndexSet, _ to: Int, visible: [String]) {
        var ordered = visible; ordered.move(fromOffsets: from, toOffset: to)
        var iterator = ordered.makeIterator()
        bookmarks = bookmarks.map { visible.contains($0) ? (iterator.next() ?? $0) : $0 }
        persistBookmarks(); changes += 1
    }
    private func persistBookmarks() {
        UserDefaults.standard.set(bookmarks, forKey: "favorites")
        UserDefaults.standard.set(syncedBookmarks, forKey: "bookmarksShared")
    }
    /// Runs after the notes, so that the server has the files the bookmarks name.
    private func syncBookmarks(_ config: VaultConfig, cellular: Bool) async throws {
        let before = bookmarks
        let result = try await store.syncBookmarks(before, since: syncedBookmarks, config: config, password: password, cellular: cellular)
        // What was changed here meanwhile stays, and goes with the next sync.
        let all = Bookmarks.merge(bookmarks, result.all, since: before)
        guard all != bookmarks || result.synced != syncedBookmarks else { return }
        bookmarks = all; syncedBookmarks = result.synced
        persistBookmarks()
    }
    func rename(_ note: VaultNote, path: String) { change { try await $0.rename(id: note.id, path: path) } }
    func move(_ note: VaultNote, to folder: String) { change { try await $0.move(id: note.id, to: folder) } }
    func remove(_ note: VaultNote) {
        change { [self] store in
            try await store.remove(note.id)
            bookmarks.removeAll { $0 == note.path }; persistBookmarks()
            if selected == note.id { newNote() }
        }
    }
    func files(in folder: String) async -> [String] {
        await flush()
        do { return try await store.files(in: folder) } catch { self.error = error.localizedDescription; return [] }
    }
    func renameFolder(_ folder: String, name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard NoteNaming.isFolderName(name) else { error = VaultError.folderName.localizedDescription; return }
        changeFolder(folder, to: NoteNaming.join(NoteNaming.folder(folder), name))
    }
    /// Renames or moves the folder, or deletes it without `to`. A sync comes first, so the server has all that is in it.
    func changeFolder(_ from: String, to: String?, confirmed: [String] = []) {
        guard from != to, !demo else { return }
        Task {
            await carryTicks()
            if config != nil {
                await sync(asked: true)
                await synced()
                guard !password.isEmpty else { return }
                if let syncProblem { error = syncProblem; return }
            }
            await flush()
            await synced()
            syncing = true
            defer { syncing = false }
            do {
                let cellular = UserDefaults.standard.object(forKey: "syncCellular") as? Bool ?? true
                try await store.changeFolder(from, to: to, confirmed: Set(confirmed), config: config, password: password, cellular: cellular)
                followFolder(from, to: to)
                await reload()
                if let selected, !notes.contains(where: { $0.id == selected }) { newNote() }
                changes += 1
            } catch { self.error = error.localizedDescription }
        }
    }
    /// Bookmarks and settings that name the folder.
    private func followFolder(_ from: String, to: String?) {
        func new(_ path: String) -> String? { NoteNaming.following(path, from: from, to: to) }
        bookmarks = bookmarks.compactMap(new)
        persistBookmarks()
        let defaults = UserDefaults.standard
        defaults.set(new(Self.defaultFolder) ?? "", forKey: "newNoteFolder")
        newFolder = new(newFolder) ?? ""
        // The list keeps closed folders with a slash in front.
        for (key, start) in [("listHidden", "")] {
            guard let old = defaults.string(forKey: key) else { continue }
            let lines = old.components(separatedBy: "\n").compactMap { line in
                line.hasPrefix(start) ? new(String(line.dropFirst(start.count))).map { start + $0 } : line
            }
            defaults.set(lines.joined(separator: "\n"), forKey: key)
        }
    }
    /// Runs after every edit made so far is saved, then shows the result in the list.
    private func change(_ work: @escaping @MainActor (VaultStore) async throws -> Void) {
        let previous = pending, before = revision
        pending = Task {
            await previous?.value
            do {
                try await work(store)
                changes += 1
                let loaded = try await store.notes()
                // Something typed meanwhile is not in the store yet; the reload after that edit shows both.
                if before == revision { show(loaded) }
            } catch { self.error = error.localizedDescription }
        }
    }
    func saveSettings() {
        UserDefaults.standard.set(endpoint, forKey: "endpoint"); UserDefaults.standard.set(username, forKey: "username")
        guard password != savedPassword else { return }
        if Self.keychainWrite(password) { savedPassword = password } else { error = "Could not save password." }
    }
    var config: VaultConfig? {
        guard let url = URL(string: endpoint), url.scheme?.lowercased() == "https", url.host != nil, !username.isEmpty else { return nil }
        return VaultConfig(baseURL: url, username: username)
    }
    /// The vault address changed: new notes keep going to the same folder, and a note out of reach is closed.
    private func moved(_ move: VaultMove) async {
        let folder = move.folder(newFolder) ?? ""
        UserDefaults.standard.set(move.folder(Self.defaultFolder) ?? "", forKey: "newNoteFolder")
        newFolder = folder
        // The new address has a list of its own. Bookmarks of notes that stay here are added to it.
        let staying = Set(notes.map(\.path).filter { move.file($0) != nil })
        bookmarks.removeAll { !staying.contains($0) }
        syncedBookmarks = nil
        persistBookmarks()
        await reload()
        if let selected, !notes.contains(where: { $0.id == selected }) { newNote() }
    }
    func sync(asked: Bool = false) async {
        guard let config, !password.isEmpty, !demo else {
            if asked { error = "Enter the vault password first." }
            return
        }
        if syncing { syncAgain = true; return }
        syncing = true
        var retried = false
        repeat {
            syncAgain = false
            await flush()
            let typing = !away && lastEditAt.map { Date().timeIntervalSince($0) < 2 } == true
            let editingID = typing ? selected : nil
            await store.setActiveCapture(editingID)
            let excluded = Set(editingID.map { [$0] } ?? [])
            do {
                let cellular = UserDefaults.standard.object(forKey: "syncCellular") as? Bool ?? true
                if let move = try await store.follow(config, password: password, cellular: cellular) { await moved(move) }
                try await store.sync(config: config, password: password, excludingCaptureIDs: excluded, cellular: cellular)
                lastSync = Date(); UserDefaults.standard.set(lastSync, forKey: "lastSync")
                await reload()
                try await syncBookmarks(config, cellular: cellular)
                syncProblem = nil
            } catch VaultError.conflict where !retried {
                // The note changed on the server in this very moment. Another round keeps both texts.
                retried = true; syncAgain = true
            } catch {
                // No connection is normal and passes by itself. Anything else is reported once, not at every try.
                let message = error.localizedDescription
                if asked || (!(error is URLError) && syncProblem != message) { self.error = message }
                syncProblem = message
            }
        } while syncAgain
        syncing = false
    }
    /// Asked for by pulling the list down. On its own, because a list that changes breaks off its pull.
    func pulled() async {
        await Task {
            await carryTicks()
            await sync(asked: true)
            await synced()
        }.value
    }
    private func synced() async { while syncing { try? await Task.sleep(for: .milliseconds(100)) } }
    private func unsent() async -> Bool {
        if let syncedBookmarks, bookmarks != syncedBookmarks { return true }
        return (try? await store.hasUnsent()) == true
    }
    func returned() { away = false }
    /// Uploads what is left in the time iOS allows after the app is closed. The rest goes with the next sync.
    func leave() {
        away = true
        let time = BackgroundTime()
        Task {
            await carryTicks()
            let automatic = (UserDefaults.standard.object(forKey: "syncSeconds") as? Double ?? 30) > 0
            // Never send the login to an address that is still being typed.
            if automatic, !settingsOpen, await unsent() { await sync() }
            await synced()
            time.end()
        }
    }
    func storeAttachments(_ items: [NottsAttachment]) async throws -> String {
        let forbidden = CharacterSet(charactersIn: "\\/:*?\"<>|[]#").union(.controlCharacters)
        var links: [String] = []
        let size = Prefs.PhotoSize(rawValue: UserDefaults.standard.string(forKey: "photoSize") ?? "") ?? .original
        for original in items {
            let item = await Task.detached { NottsPicture.resized(original, to: size.pixels) }.value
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
    /// Which note a folder is being chosen for.
    private enum FolderPick: Identifiable {
        case newNote, move(VaultNote), folder(String)
        var id: String {
            switch self {
            case .newNote: return "new"
            case .move(let note): return note.id.uuidString
            case .folder(let path): return "folder." + path
            }
        }
    }
    @EnvironmentObject var model: NotesModel
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var live = LiveBridge.shared
    @StateObject private var editing = NottsEditingSession()
    @AppStorage("sourceMode") private var sourceMode = false
    var prefs = Prefs()
    @State private var started = false
    @State private var inactiveAt: Date?
    @State private var showLibrary = false
    @State private var libraryVisible = false
    @State private var showPins = false
    @State private var attachmentAction: NottsAttachmentAction?
    @State private var inlineImages: [String: UIImage] = [:]
    @State private var restoreKeyboard = false
    @State private var showAttachments = false
    @State private var preview: AttachmentPreview?
    @State private var focused = EditorScreen.startsTyping
    @State private var picking: FolderPick?
    @State private var renaming: VaultNote?
    @State private var newPath = ""
    @State private var deleting: VaultNote?
    @State private var renamingFolder: String?
    @State private var deletingFolder: FolderDeletion?

    /// The keyboard comes up by itself only for a new note.
    private static var startsTyping: Bool {
        let defaults = UserDefaults.standard
        return defaults.string(forKey: "startWith") != Prefs.Start.last.rawValue && (defaults.object(forKey: "newNoteKeyboard") as? Bool ?? true)
    }
    private var current: VaultNote? { model.notes.first { $0.id == model.selected } }
    private var folder: String { current.map { NoteNaming.folder($0.path) } ?? model.newFolder }
    private var sheetOpen: Bool {
        if model.settingsOpen || showPins || showAttachments { return true }
        if attachmentAction != nil || preview != nil || picking != nil { return true }
        return renaming != nil || deleting != nil || renamingFolder != nil || deletingFolder != nil
    }

    var body: some View {
        running
            .sheet(item: $attachmentAction) { action in
                NottsAttachmentSheet(action: action) { result in
                    attachmentAction = nil
                    switch result {
                    case .success(let items): addAttachments(items)
                    case .failure(let error): model.error = error.localizedDescription
                    }
                }
            }
            .sheet(isPresented: $model.settingsOpen, onDismiss: { model.saveSettings(); Task { await reconcileAndSync() } }) { SettingsScreen().environmentObject(model) }
            .sheet(isPresented: $showPins) { LivePinsScreen(bridge: live) }
            .sheet(isPresented: $showAttachments) { AttachmentsScreen(text: model.text, notePath: current?.path ?? "", store: model.store) }
            .sheet(item: $picking) { pick in FolderPicker(model: model, chosen: chosenFolder(pick), moving: movedFolder(pick)) { choose($0, for: pick) } }
            .modifier(FolderAlerts(model: model, renaming: $renamingFolder, name: $newPath, deleting: $deletingFolder))
            .attachmentPreview($preview)
            .alert("File name", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { note in
                TextField("Path", text: $newPath)
                Button("Save") { model.rename(note, path: newPath) }
                Button("Cancel", role: .cancel) { }
            }
            .alert("Delete note?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { note in
                Button("Delete", role: .destructive) { model.remove(note) }
                Button("Cancel", role: .cancel) { }
            } message: { Text(NoteNaming.display($0)) }
            .alert("Error", isPresented: Binding(get: { model.error != nil && !sheetOpen }, set: { if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
    }
    private struct Edits: Equatable { let text: String, changes: Int }
    private var running: some View {
        panels
            .ignoresSafeArea()
            .task(id: phase) {
                guard phase == .active else { return }
                await resume()
                while !Task.isCancelled {
                    await reconcileAndSync()
                    try? await Task.sleep(for: .seconds(prefs.syncSeconds > 0 ? prefs.syncSeconds : 30))
                }
            }
            .task(id: Edits(text: model.text, changes: model.changes)) {
                await loadInlineImages()
                guard phase == .active else { return }
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                await reconcileAndSync()
            }
            .onChange(of: phase) {
                switch phase {
                case .active: model.returned()
                case .background:
                    inactiveAt = Date(); model.leave()
                    Task {
                        let time = BackgroundTime()
                        await model.flush(); live.refreshWatchPins(from: model.notes)
                        await model.refreshWatch(file: true)
                        time.end()
                    }
                default: Task { await model.flush() }
                }
            }
            .onChange(of: prefs.keepAwake, initial: true) { UIApplication.shared.isIdleTimerDisabled = prefs.keepAwake }
            .onChange(of: prefs.newNoteFolder) { if model.selected == nil { model.newFolder = prefs.newNoteFolder } }
            .onReceive(NotificationCenter.default.publisher(for: PinStore.changed)) { _ in
                guard phase == .active else { return }
                Task { await reconcile(updateEditor: true) }
            }
            .onOpenURL { url in Task { await open(url) } }
            .onChange(of: model.selected) { old, new in
                if old != nil || model.text.isEmpty { editing.reset() }
                if old != new { inlineImages = [:] }
            }
    }
    private var panels: some View {
        NottsPanels(libraryOpen: $showLibrary, onDragStart: { libraryVisible = true }, onSettle: librarySettled) {
            LibraryScreen(model: model, visible: libraryVisible, pinned: live.pinIDs, hasPins: !live.displayedPins.isEmpty,
                          close: { closeLibrary(typing: model.selected == nil && prefs.newNoteKeyboard) },
                          open: { note in if model.selected != note.id { model.open(note) }; closeLibrary(typing: false) },
                          newNote: { model.newNote(); closeLibrary(typing: prefs.newNoteKeyboard) },
                          openSettings: { model.settingsOpen = true }, openPins: { showPins = true },
                          togglePin: togglePin, move: { picking = .move($0) }, rename: rename, delete: delete,
                          renameFolder: { newPath = ($0 as NSString).lastPathComponent; renamingFolder = $0 }, moveFolder: { picking = .folder($0) }, deleteFolder: deleteFolder).equatable()
        } editor: {
            NavigationStack {
                NottsEditor(
                    text: Binding(get: { model.text }, set: { model.edited($0) }), focused: $focused,
                    covered: showLibrary || sheetOpen, session: editing, sourceMode: sourceMode,
                    style: prefs.style,
                    onPasteImage: { data in addAttachments([NottsAttachment(name: "Pasted Image.png", data: data, isImage: true)]) },
                    onAttach: { attachmentAction = $0 }, onOpen: openAttachment,
                    inlineImages: prefs.showPictures ? inlineImages : [:]
                )
                    .background(Color(Theme.textBackground))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(Color(Theme.textBackground), for: .navigationBar)
                    .toolbarBackground(.visible, for: .navigationBar)
                    .toolbar { bar }
            }
        }
    }
    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: openLibrary) { Image(systemName: "sidebar.left") }.accessibilityLabel("Library").accessibilityIdentifier("library.open")
        }
        ToolbarItem(placement: .principal) {
            Button { picking = current.map { FolderPick.move($0) } ?? FolderPick.newNote } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                    Text((NoteNaming.folderName(folder) as NSString).lastPathComponent).lineLimit(1)
                }
                .font(.subheadline)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Folder").accessibilityValue(NoteNaming.folderName(folder)).accessibilityIdentifier("editor.folder")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { editing.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!editing.canUndo).accessibilityLabel("Undo").accessibilityIdentifier("editor.undo")
            Button { editing.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!editing.canRedo).accessibilityLabel("Redo").accessibilityIdentifier("editor.redo")
            Menu { noteMenu } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("More")
            Button(action: startNote) { Image(systemName: "square.and.pencil") }.accessibilityLabel("New note")
        }
    }
    @ViewBuilder private var noteMenu: some View {
        if let note = current {
            let marked = model.bookmarks.contains(note.path), pinned = live.pinIDs.contains(note.id.uuidString)
            ControlGroup {
                Button { model.bookmark(note) } label: { Label(marked ? "Remove bookmark" : "Add bookmark", systemImage: marked ? "bookmark.slash" : "bookmark") }
                Button { togglePin(note) } label: { Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") }
                Button { rename(note) } label: { Label("File name", systemImage: "pencil") }
            }
            Button { picking = .move(note) } label: { Label("Move", systemImage: "folder") }
            Button { showAttachments = true } label: { Label("Attachments", systemImage: "photo.on.rectangle") }
                .disabled(NoteAttachments.paths(model.text).isEmpty)
        }
        Button { sourceMode.toggle() } label: { Label(sourceMode ? "Live Preview" : "Source", systemImage: "text.alignleft") }
        if let note = current {
            Button(role: .destructive) { delete(note) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    /// Runs each time the app comes to the front.
    private func resume() async {
        if !started {
            started = true
            if prefs.start == .last, model.selected == nil {
                await model.reload()
                if !model.openLast(), model.selected == nil { focused = prefs.newNoteKeyboard && !libraryVisible }
            }
        } else if attachmentAction == nil, prefs.idleSeconds >= 0, let last = inactiveAt, Date().timeIntervalSince(last) >= prefs.idleSeconds {
            startNote()
        }
        inactiveAt = nil
        live.reload()
    }
    private func startNote() {
        model.newNote()
        if showLibrary { closeLibrary(typing: prefs.newNoteKeyboard) } else { focused = prefs.newNoteKeyboard && !libraryVisible }
    }
    private func open(_ url: URL) async {
        do {
            await model.flush()
            guard let id = try await live.handle(url, store: model.store) else { return }
            await model.reload()
            guard let note = model.notes.first(where: { $0.id == id }) else { return }
            focused = false
            model.open(note)
            showLibrary = false
        } catch { model.error = error.localizedDescription }
    }
    private func openAttachment(_ reference: String) {
        if let note = NoteNaming.linked(reference, in: model.notes) {
            if note.id != model.selected { focused = false; model.open(note) }
            return
        }
        let path = current?.path ?? ""
        Task {
            do { preview = try await AttachmentPreview.make(reference, from: path, store: model.store) }
            catch { model.error = error.localizedDescription }
        }
    }
    private func togglePin(_ note: VaultNote) {
        if live.pinIDs.contains(note.id.uuidString) { live.unpin(note.id.uuidString); return }
        Task {
            await model.flush()
            do { try await live.pin(note, source: nil, imageData: await model.pinPhoto(for: note)) }
            catch { model.error = error.localizedDescription }
        }
    }
    private func chosenFolder(_ pick: FolderPick) -> String {
        switch pick {
        case .newNote: return model.newFolder
        case .move(let note): return NoteNaming.folder(note.path)
        case .folder(let path): return NoteNaming.folder(path)
        }
    }
    private func movedFolder(_ pick: FolderPick) -> String? {
        if case .folder(let path) = pick { return path }
        return nil
    }
    private func choose(_ folder: String, for pick: FolderPick) {
        switch pick {
        case .newNote: model.newFolder = folder
        case .move(let note): model.move(note, to: folder)
        case .folder(let path): model.changeFolder(path, to: NoteNaming.join(folder, (path as NSString).lastPathComponent))
        }
    }
    private func rename(_ note: VaultNote) { newPath = note.path; renaming = note }
    private func delete(_ note: VaultNote) { if prefs.confirmDelete { deleting = note } else { model.remove(note) } }
    private func deleteFolder(_ folder: String) {
        Task { deletingFolder = FolderDeletion(folder: folder, files: await model.files(in: folder)) }
    }
    /// Focus is dropped here because a change made while SwiftUI is already updating the panel would be lost.
    private func openLibrary() { libraryVisible = true; focused = false; showLibrary = true }
    private func closeLibrary(typing: Bool) { restoreKeyboard = typing; showLibrary = false }
    private func librarySettled(_ open: Bool) {
        libraryVisible = open
        // Discard pending editor focus only if the opening swipe completes.
        if open { focused = false; return }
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
        let id = model.selected, path = current?.path ?? "", refs = NoteAttachments.paths(model.text)
        var loaded = inlineImages.filter { refs.contains($0.key) }
        for ref in refs where loaded[ref] == nil {
            if Task.isCancelled { return }
            if let data = try? await NoteAttachments.data(ref, relativeTo: path, store: model.store), let image = await NottsPicture.load(data) { loaded[ref] = image }
        }
        if !Task.isCancelled, id == model.selected, Set(loaded.keys) != Set(inlineImages.keys) { inlineImages = loaded }
    }
    @discardableResult private func reconcile(updateEditor: Bool) async -> Bool {
        await model.flush()
        await model.takeDictated()
        do { try await live.reconcile(into: model.store); await model.reload(updateEditor: updateEditor); return true }
        catch { model.error = error.localizedDescription; return false }
    }
    private func reconcileAndSync() async {
        guard await reconcile(updateEditor: true) else { return }
        live.refreshWatchPins(from: model.notes)
        // Never send the login to an address that is still being typed; closing Settings syncs.
        guard !model.settingsOpen else { return }
        if prefs.syncSeconds > 0 {
            // On its own, so typing or leaving the app doesn't break it off halfway.
            await Task { await model.sync() }.value
            live.refreshWatchPins(from: model.notes)
        }
        for note in model.notes where live.activeIDs.contains(note.id.uuidString) { await live.refresh(note) }
        await loadInlineImages()
        await model.refreshWatch()
    }
}

struct FolderPicker: View {
    @ObservedObject var model: NotesModel
    let chosen: String
    /// A folder can't go into itself.
    var moving: String?
    let choose: (String) -> Void
    private var choices: [String] {
        model.folderChoices(including: chosen).filter { folder in moving.map { folder != $0 && !folder.hasPrefix($0 + "/") } ?? true }
    }
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(choices, id: \.self) { folder in
                Button { choose(folder); dismiss() } label: {
                    HStack {
                        Label(NoteNaming.folderName(folder), systemImage: "folder")
                        Spacer()
                        if folder == chosen { Image(systemName: "checkmark").accessibilityLabel("Selected") }
                    }
                    .frame(minHeight: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("folder." + folder)
                .listRowBackground(Color(Theme.background)).listRowSeparatorTint(Color(Theme.border))
            }
            .themed()
            .navigationTitle("Folder").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .tint(Color(Theme.tint))
        .presentationDetents([.medium, .large])
        .task { await model.loadFolders() }
    }
}

struct FolderDeletion {
    let folder: String
    let files: [String]
    var summary: String {
        let notes = files.filter { $0.lowercased().hasSuffix(".md") }.count, others = files.count - notes
        let counts = [notes == 1 ? "1 note" : "\(notes) notes"] + (others == 0 ? [] : [others == 1 ? "1 other file" : "\(others) other files"])
        return folder + "\n" + counts.joined(separator: ", ")
    }
}
private struct FolderAlerts: ViewModifier {
    let model: NotesModel
    @Binding var renaming: String?
    @Binding var name: String
    @Binding var deleting: FolderDeletion?
    func body(content: Content) -> some View {
        content
            .alert("Folder name", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { folder in
                TextField("Name", text: $name)
                Button("Save") { model.renameFolder(folder, name: name) }
                Button("Cancel", role: .cancel) { }
            }
            .alert("Delete folder?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
                Button("Delete", role: .destructive) { model.changeFolder(item.folder, to: nil, confirmed: item.files) }
                Button("Cancel", role: .cancel) { }
            } message: { Text($0.summary) }
    }
}

private struct PullToSync: ViewModifier {
    let on: Bool
    let model: NotesModel
    func body(content: Content) -> some View {
        if on { content.refreshable { await model.pulled() } } else { content }
    }
}

struct LibraryScreen: View, Equatable {
    let model: NotesModel
    let visible: Bool
    let pinned: Set<String>
    let hasPins: Bool
    let close: () -> Void
    let open: (VaultNote) -> Void
    let newNote: () -> Void
    let openSettings: () -> Void
    let openPins: () -> Void
    let togglePin: (VaultNote) -> Void
    let move: (VaultNote) -> Void
    let rename: (VaultNote) -> Void
    let delete: (VaultNote) -> Void
    let renameFolder: (String) -> Void
    let moveFolder: (String) -> Void
    let deleteFolder: (String) -> Void
    var prefs = Prefs()
    /// The panel always exists, so typing must not rebuild the whole list while it is off screen.
    nonisolated static func == (a: Self, b: Self) -> Bool { !a.visible && !b.visible }
    @State private var search = ""
    @State private var found: [VaultNote] = []
    /// The folder whose notes are listed. Nil: every note.
    @State private var folder: String?
    @State private var showsBookmarks = false
    @State private var editMode = EditMode.inactive
    @FocusState private var searchFocused: Bool
    /// 1 at the standard text size.
    @ScaledMetric(relativeTo: .body) private var unit: CGFloat = 1

    private struct FolderCount: Identifiable { let id: String; let count: Int }
    private struct Place: Hashable { let folder: String?, bookmarks: Bool, layout: Prefs.Layout }
    private var tiles: Bool { prefs.layout == .tiles }
    private var bookmarks: [VaultNote] {
        model.bookmarks.compactMap { path in model.notes.first { $0.path == path } }
    }
    private func counted(_ listed: [VaultNote]) -> [FolderCount] {
        guard prefs.folders else { return [] }
        let counts = Dictionary(grouping: listed) { NoteNaming.folder($0.path) }.mapValues(\.count)
        // The top of the vault alone would only repeat the whole list.
        guard counts.keys.contains(where: { !$0.isEmpty }) else { return [] }
        return counts.keys.sorted().map { FolderCount(id: $0, count: counts[$0] ?? 0) }
    }
    private struct Query: Equatable { let text: String, notes: [VaultNote] }
    /// Reads every note, so it stays off the main thread.
    private func find() async {
        let text = search, notes = model.notes
        guard !text.isEmpty else { found = []; return }
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        let matches = await Task.detached(priority: .userInitiated) {
            notes.filter { $0.text.localizedCaseInsensitiveContains(text) || $0.path.localizedCaseInsensitiveContains(text) }
        }.value
        if !Task.isCancelled { found = sorted(prefs.listed(matches)) }
    }
    private func sorted(_ notes: [VaultNote]) -> [VaultNote] {
        let result: [VaultNote]
        if prefs.sort == .title {
            result = notes.map { (title: model.summary($0).title, note: $0) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.map { $0.note }
        } else {
            result = notes.sorted { ($0.modified ?? .distantPast, $1.path) > ($1.modified ?? .distantPast, $0.path) }
        }
        return prefs.reversed ? result.reversed() : result
    }
    private func pinnedFirst(_ notes: [VaultNote]) -> [VaultNote] {
        notes.filter { pinned.contains($0.id.uuidString) } + notes.filter { !pinned.contains($0.id.uuidString) }
    }

    var body: some View {
        let listed = prefs.listed(model.notes), groups = counted(listed)
        let inBookmarks = showsBookmarks && prefs.bookmarks
        let current = groups.contains { $0.id == folder } ? folder : nil
        GeometryReader { area in
            VStack(spacing: 0) {
                searchField
                if tiles {
                    tileSection(groups, current: current, inBookmarks: inBookmarks, tallest: area.size.height * 0.34)
                } else {
                    barSection(groups, current: current, inBookmarks: inBookmarks, width: area.size.width)
                }
                list(listed, current: current, inBookmarks: inBookmarks)
                    .id(Place(folder: current, bookmarks: inBookmarks, layout: prefs.layout))
                if !searchFocused { footer }
            }
        }
        .background(Color(Theme.list).ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(Color(Theme.listTint))
        .accessibilityAction(.escape) { close() }
        .task(id: Query(text: search, notes: search.isEmpty ? [] : model.notes)) { await find() }
        .onChange(of: visible) { if !visible { searchFocused = false; search = ""; editMode = .inactive } }
    }
    /// Only the bookmarks have an order of their own.
    private func toggleEditing() {
        if !editMode.isEditing { searchFocused = false; search = ""; showsBookmarks = true }
        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
    }
    private func show(bookmarks: Bool, folder: String?) {
        editMode = .inactive
        showsBookmarks = bookmarks
        self.folder = folder
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField("Search", text: $search, prompt: Text("Search").foregroundStyle(Color(Theme.listCaption)))
                .focused($searchFocused).autocorrectionDisabled().submitLabel(.search).foregroundStyle(.white).accessibilityLabel("Search")
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark").frame(width: 34, height: 34).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search").padding(.trailing, -9)
            }
        }
        .font(.system(size: 15 * unit)).foregroundStyle(Color(Theme.listCaption))
        .padding(.horizontal, 9).frame(minHeight: 34)
        .background(Color(Theme.listField), in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle()).onTapGesture { searchFocused = true }
        .padding(.horizontal, 14).padding(.top, 3)
    }

    // MARK: Tiles

    private func tileSection(_ groups: [FolderCount], current: String?, inBookmarks: Bool, tallest: CGFloat) -> some View {
        let height = CGFloat(groups.count) * 30.5 * unit
        return VStack(spacing: 11) {
            if prefs.bookmarks {
                HStack(spacing: 9) {
                    tab(groups.isEmpty ? "All notes" : "Folders", "folder", on: !inBookmarks) { show(bookmarks: false, folder: current) }
                    tab("Bookmarks", "bookmark", on: inBookmarks) { show(bookmarks: true, folder: current) }
                }
                .padding(.horizontal, 14)
            }
            if !inBookmarks, !groups.isEmpty {
                ScrollView {
                    VStack(spacing: 1.5 * unit) { ForEach(groups) { tile($0, on: $0.id == current) } }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(height, max(tallest, 61 * unit)))
                .padding(.horizontal, 12)
            }
        }
        .padding(.top, 10).padding(.bottom, 9)
    }
    private func tab(_ title: String, _ icon: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).accessibilityHidden(true)
                Text(title).lineLimit(1).minimumScaleFactor(0.7)
            }
            .font(.system(size: 14.5 * unit, weight: .semibold))
            .foregroundStyle(on ? Color(Theme.listInk) : .white)
            .frame(maxWidth: .infinity, minHeight: 32.5)
            .background(Color(on ? Theme.listTint : Theme.listControl), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func tile(_ group: FolderCount, on: Bool) -> some View {
        folderButton(group, on: on) {
            HStack(spacing: 0) {
                Image(systemName: "folder").frame(width: 21 * unit).padding(.trailing, 17)
                Text(NoteNaming.folderName(group.id)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(String(group.count)).monospacedDigit().foregroundStyle(on ? .white : Color(Theme.listCount)).padding(.trailing, 9)
                Image(systemName: "chevron.right").font(.system(size: 12 * unit, weight: .semibold))
            }
            .font(.system(size: 14 * unit, weight: on ? .semibold : .medium))
            .padding(.leading, 18).padding(.trailing, 12)
            .frame(height: 29 * unit)
            .background(Color(on ? Theme.listChosen : Theme.listControl), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    // MARK: Bar

    @ViewBuilder private func barSection(_ groups: [FolderCount], current: String?, inBookmarks: Bool, width: CGFloat) -> some View {
        let room = width - 28 - 8 - (prefs.bookmarks ? 82 * unit + 10 : 0)
        let share = groups.isEmpty ? 0 : room / CGFloat(groups.count), fits = share >= 54 * unit
        if prefs.bookmarks || !groups.isEmpty {
            HStack(spacing: 10) {
                if prefs.bookmarks { bookmarksButton(on: inBookmarks, current: current) }
                if !groups.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(groups) { barFolder($0, on: !inBookmarks && $0.id == current, width: fits ? share : 62 * unit) }
                        }
                    }
                    .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .padding(4)
                    .background(Color(Theme.listControl), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 9)
        } else {
            Color.clear.frame(height: 9)
        }
    }
    private func bookmarksButton(on: Bool, current: String?) -> some View {
        Button { show(bookmarks: !on, folder: current) } label: {
            VStack(spacing: 7) {
                Image(systemName: "bookmark.fill").font(.system(size: 19 * unit)).accessibilityHidden(true)
                Text("Bookmarks").font(.system(size: 12.5 * unit, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(Color(on ? Theme.listInk : Theme.listTint))
            .frame(width: 82 * unit, height: 74 * unit)
            .background(Color(on ? Theme.listTint : Theme.listControl), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Bookmarks").accessibilityAddTraits(on ? .isSelected : [])
    }
    private func barFolder(_ group: FolderCount, on: Bool, width: CGFloat) -> some View {
        folderButton(group, on: on) {
            VStack(spacing: 6) {
                Image(systemName: "folder").font(.system(size: 17 * unit)).frame(height: 19 * unit)
                    .foregroundStyle(Color(on ? Theme.listInk : Theme.listIcon))
                Text(NoteNaming.folderName(group.id)).font(.system(size: 12.5 * unit, weight: on ? .bold : .medium))
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                    .foregroundStyle(on ? Color(Theme.listInk) : .white)
                Spacer(minLength: 0)
            }
            .padding(.top, 9).padding(.horizontal, 3)
            .frame(width: width, height: 66 * unit)
            .background(on ? Color(Theme.listTint) : .clear, in: RoundedRectangle(cornerRadius: 11))
        }
    }

    /// Tap: only this folder's notes, or all again. Hold: rename, move or delete it.
    private func folderButton<Label: View>(_ group: FolderCount, on: Bool, @ViewBuilder label: () -> Label) -> some View {
        Button { show(bookmarks: false, folder: on ? nil : group.id) } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .contextMenu {
                // The top of the vault is no folder.
                if !group.id.isEmpty {
                    Button { renameFolder(group.id) } label: { SwiftUI.Label("Rename", systemImage: "pencil") }
                    Button { moveFolder(group.id) } label: { SwiftUI.Label("Move", systemImage: "folder") }
                    Button(role: .destructive) { deleteFolder(group.id) } label: { SwiftUI.Label("Delete", systemImage: "trash") }
                }
            }
            .accessibilityLabel(NoteNaming.folderName(group.id)).accessibilityValue("\(group.count)")
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Notes

    private func list(_ listed: [VaultNote], current: String?, inBookmarks: Bool) -> some View {
        List {
            if !search.isEmpty {
                rows(pinnedFirst(found))
            } else if inBookmarks {
                let marked = pinnedFirst(bookmarks)
                ForEach(marked) { row($0, canReorder: marked.count > 1 && !editMode.isEditing) }
                    .onMove { model.moveBookmarks($0, $1, visible: marked.map(\.path)) }
                if marked.isEmpty { nothing }
            } else {
                rows(pinnedFirst(sorted(inside(current, listed))), inFolder: current != nil)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollDismissesKeyboard(.immediately)
        .modifier(PullToSync(on: prefs.pullToSync, model: model))
        .environment(\.editMode, $editMode)
    }
    private func inside(_ folder: String?, _ notes: [VaultNote]) -> [VaultNote] {
        guard let folder else { return notes }
        return notes.filter { NoteNaming.folder($0.path) == folder }
    }
    @ViewBuilder private func rows(_ notes: [VaultNote], inFolder: Bool = false) -> some View {
        ForEach(notes) { row($0, inFolder: inFolder) }
        if notes.isEmpty { nothing }
    }
    private var nothing: some View {
        Text("No notes").font(.system(size: 15 * unit)).foregroundStyle(Color(Theme.listCaption))
            .padding(.vertical, 18).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
    /// A list of one folder does not repeat its name on every note.
    private func row(_ note: VaultNote, canReorder: Bool = false, inFolder: Bool = false) -> some View {
        let marked = model.bookmarks.contains(note.path), pin = pinned.contains(note.id.uuidString)
        let summary = model.summary(note), preview = prefs.previewLines > 0 ? summary.preview : ""
        let date = prefs.dates ? note.modified.map { NoteNaming.when($0) } : nil
        let folder = inFolder ? nil : (NoteNaming.folderName(NoteNaming.folder(note.path)) as NSString).lastPathComponent
        let spoken = [summary.title, pin ? "Pinned" : nil, marked ? "Bookmarked" : nil, date, preview.isEmpty ? nil : preview, folder.map { "Folder " + $0 }]
        return Button { open(note) } label: { card(title: summary.title, preview: preview, date: date, folder: folder, pin: pin, marked: marked) }
            .buttonStyle(.plain)
            .accessibilityLabel(spoken.compactMap { $0 }.joined(separator: ", "))
            .listRowInsets(tiles ? EdgeInsets(top: 0, leading: 12, bottom: 3.4, trailing: 9) : EdgeInsets())
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            .contextMenu {
                Button { togglePin(note) } label: { Label(pin ? "Unpin" : "Pin", systemImage: pin ? "pin.slash" : "pin") }
                Button { model.bookmark(note) } label: { Label(marked ? "Remove bookmark" : "Add bookmark", systemImage: marked ? "bookmark.slash" : "bookmark") }
                if canReorder {
                    Button(action: toggleEditing) { Label("Reorder bookmarks", systemImage: "line.3.horizontal") }
                }
                Button { move(note) } label: { Label("Move", systemImage: "folder") }
                Button { rename(note) } label: { Label("File name", systemImage: "pencil") }
                Button(role: .destructive) { delete(note) } label: { Label("Delete", systemImage: "trash") }
            }
    }
    private func card(title: String, preview: String, date: String?, folder: String?, pin: Bool, marked: Bool) -> some View {
        let small = (tiles ? 12.6 : 13.5) * unit
        return HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 4) {
                if pin { Image(systemName: "pin.fill").foregroundStyle(Color(Theme.listPin)) }
                if marked { Image(systemName: "bookmark.fill").foregroundStyle(Color(Theme.listTint)) }
            }
            .font(.system(size: (pin && marked ? 11 : 13) * unit)).padding(.top, 2)
            .frame(width: 40)
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title).font(.system(size: (tiles ? 15 : 16) * unit, weight: .semibold)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let date { Text(date).font(.system(size: 13 * unit)).foregroundStyle(Color(Theme.listCaption)).fixedSize() }
                }
                if !preview.isEmpty || folder != nil {
                    // The stack offers the folder half of the line at most, and the preview gets what is left.
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(preview).lineLimit(max(prefs.previewLines, 1))
                            .foregroundStyle(Color(tiles ? Theme.listPreview : Theme.listFaint))
                            .multilineTextAlignment(side(preview) == .trailing ? .trailing : .leading)
                            .frame(maxWidth: .infinity, alignment: side(preview))
                        if let folder {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Image(systemName: "folder").imageScale(.small)
                                Text(folder).lineLimit(1)
                            }
                            .foregroundStyle(Color(Theme.listTint))
                        }
                    }
                    .font(.system(size: small))
                }
            }
        }
        .padding(.top, tiles ? 6 : 9).padding(.bottom, tiles ? 7 : 10).padding(.trailing, 14)
        .frame(minHeight: tiles ? 36 : 44, alignment: .top)
        .background {
            if tiles { RoundedRectangle(cornerRadius: 10).fill(Color(Theme.listCard)) }
        }
        .overlay(alignment: .bottom) {
            if !tiles { Color(Theme.listLine).frame(height: 1).padding(.leading, 40) }
        }
        .contentShape(Rectangle())
    }
    /// Arabic and Hebrew previews start at the right.
    private func side(_ text: String) -> Alignment {
        Pin.readsFromRight(text) == true ? .trailing : .leading
    }

    private var footer: some View {
        Group {
            if editMode.isEditing {
                action("Done", "checkmark", main: true, toggleEditing)
            } else {
                HStack(spacing: 7) {
                    action("Settings", "gearshape", openSettings)
                    action("Live pins", "pin", openPins).disabled(!hasPins)
                    if let problem = model.syncProblem {
                        Button { model.error = problem } label: {
                            Image(systemName: "exclamationmark.icloud").frame(width: 42, height: 42)
                                .background(Color(Theme.listControl), in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain).foregroundStyle(Color(Theme.listPin)).accessibilityLabel("Sync problem")
                    }
                    action("New note", "square.and.pencil", main: true, newNote)
                }
            }
        }
        .padding(.horizontal, 10).padding(.top, 9).padding(.bottom, 4)
    }
    private func action(_ title: String, _ icon: String, main: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 7) {
                Image(systemName: icon).accessibilityHidden(true)
                Text(title).lineLimit(1).minimumScaleFactor(0.6)
            }
            .font(.system(size: 14 * min(unit, 1.3), weight: .semibold))
            .foregroundStyle(main ? Color(Theme.listInk) : .white)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(Color(main ? Theme.listTint : Theme.listControl), in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(ListAction()).accessibilityLabel(title)
    }
    /// Dims the button when it can't be used.
    private struct ListAction: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(!enabled ? 0.4 : configuration.isPressed ? 0.65 : 1)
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
        try await store.attachment(for: reference, from: notePath)?.data
    }
}

/// A copy under the file's real name, which the preview shows and shares.
struct AttachmentPreview: Identifiable {
    let id = UUID()
    let directory: URL
    let url: URL
    static func make(_ reference: String, from notePath: String, store: VaultStore) async throws -> AttachmentPreview {
        guard let found = try await store.attachment(for: reference, from: notePath) else { throw Missing() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NottsPreview-\(UUID().uuidString)", isDirectory: true)
        let url = directory.appendingPathComponent((found.path as NSString).lastPathComponent, isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do { try found.data.write(to: url, options: .atomic) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        return AttachmentPreview(directory: directory, url: url)
    }
    private struct Missing: LocalizedError { var errorDescription: String? { "Not available offline." } }
}
extension View {
    func attachmentPreview(_ item: Binding<AttachmentPreview?>) -> some View {
        sheet(item: item) { preview in
            NottsFilePreview(url: preview.url).onDisappear { try? FileManager.default.removeItem(at: preview.directory) }
        }
    }
}

struct AttachmentsScreen: View {
    let text: String
    let notePath: String
    let store: VaultStore
    @Environment(\.dismiss) private var dismiss
    @State private var images: [String: UIImage] = [:]
    @State private var preview: AttachmentPreview?
    @State private var previewError: String?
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
                .task { for path in paths { if let data = try? await NoteAttachments.data(path, relativeTo: notePath, store: store), let image = await NottsPicture.load(data) { images[path] = image } } }
                .attachmentPreview($preview)
                .alert("Error", isPresented: Binding(get: { previewError != nil }, set: { if !$0 { previewError = nil } })) {
                    Button("OK") { previewError = nil }
                } message: { Text(previewError ?? "") }
        }
    }
    private func open(_ reference: String) async {
        do { preview = try await AttachmentPreview.make(reference, from: notePath, store: store) }
        catch { previewError = error.localizedDescription }
    }
}
#endif
