import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct VaultConfig: Codable, Equatable {
    var baseURL: URL
    var username: String
}

struct VaultNote: Codable, Identifiable, Equatable {
    var id: UUID
    var path: String
    var text: String
    /// Only for display. Left out of ==, so a new date alone never counts as an edit to upload.
    var modified: Date?
    /// The first line is the title, whatever the file is called. Set for notes written in Notts; see NoteFrame.
    var titled: Bool?
    init(id: UUID = UUID(), path: String, text: String, modified: Date? = nil, titled: Bool? = nil) {
        self.id = id
        self.path = path
        self.text = text
        self.modified = modified
        self.titled = titled
    }
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.path == b.path && a.text == b.text }
}

enum VaultError: Error {
    case invalidPath, duplicatePath, folderName, folderTaken, folderChanged, invalidOrigin, invalidResponse, missingETag, conflict, busy, unboundCache, differentVault, unsent
    case http(Int)
}

extension VaultError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidPath: return "This name can't be used for a note or file."
        case .duplicatePath: return "Another note or file already has this name."
        case .folderName: return "This name can't be used for a folder."
        case .folderTaken: return "A folder with this name already exists there."
        case .folderChanged: return "The files in this folder changed. Nothing was deleted."
        case .invalidOrigin: return "The vault address is not valid."
        case .invalidResponse, .missingETag: return "The server sent an answer Notts can't read."
        case .conflict: return "The note also changed on the server."
        case .busy: return "A sync is already running."
        case .unboundCache, .differentVault: return "The notes on this iPhone belong to a different vault."
        case .unsent: return "Some changes are not on the old vault yet. Enter its address again and sync first."
        case .http(401), .http(403): return "The server refused the username or password."
        case .http(let status): return "The server answered with error \(status)."
        }
    }
}

/// Where the files of one vault address are under another, when one folder lies inside the other.
struct VaultMove {
    let sameServer: Bool
    private let left: [String]?, added: [String]

    init(from old: VaultConfig, to new: VaultConfig) {
        func server(_ url: URL) -> [String?] { [url.scheme?.lowercased(), url.host?.lowercased(), String(url.port ?? 443)] }
        func folders(_ url: URL) -> [String] { url.path.split(separator: "/").map(String.init) }
        let a = folders(old.baseURL), b = folders(new.baseURL)
        sameServer = server(old.baseURL) == server(new.baseURL) && old.username == new.username
        if sameServer, b.starts(with: a) { left = Array(b.dropFirst(a.count)); added = [] }
        else if sameServer, a.starts(with: b) { left = []; added = Array(a.dropFirst(b.count)) }
        else { left = nil; added = [] }
    }
    /// Nil for a folder the new address doesn't reach.
    func folder(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let left, parts.starts(with: left) else { return nil }
        return (added + parts.dropFirst(left.count)).joined(separator: "/")
    }
    func file(_ path: String) -> String? { folder(path).flatMap { $0.isEmpty ? nil : $0 } }
}

/// Which stored file a link in a note means.
enum AttachmentLookup {
    static func path(_ reference: String, from notePath: String, in paths: [String]) -> String? {
        let raw = reference.split(separator: "|", maxSplits: 1).first.map(String.init) ?? reference
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " <>"))
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        if let found = match(decoded, from: notePath, in: paths) { return found }
        guard let hash = decoded.firstIndex(of: "#") else { return nil }
        return match(String(decoded[..<hash]), from: notePath, in: paths)   // Bill.pdf#page=2
    }

    private static func match(_ target: String, from notePath: String, in paths: [String]) -> String? {
        guard !target.isEmpty, !target.contains(":") else { return nil }
        let keys = paths.map(NoteNaming.pathKey)
        // Next to the note first.
        var folder: [String]? = notePath.split(separator: "/").dropLast().map(String.init)
        for part in target.split(separator: "/") where part != "." {
            if part != ".." { folder?.append(String(part)) }
            else if folder?.isEmpty == false { folder?.removeLast() }
            else { folder = nil }
        }
        if let folder, let index = keys.firstIndex(of: NoteNaming.pathKey(folder.joined(separator: "/"))) { return paths[index] }
        // Then as Obsidian does it: the file of that name anywhere in the vault.
        let parts = target.split(separator: "/").filter { $0 != "." && $0 != ".." }
        guard let name = parts.last else { return nil }
        for tail in [parts.joined(separator: "/"), String(name)] {
            let key = NoteNaming.pathKey(tail)
            let found = paths.indices.filter { keys[$0] == key || keys[$0].hasSuffix("/" + key) }
            if let best = found.min(by: { paths[$0].count < paths[$1].count }) { return paths[best] }
        }
        return nil
    }
}

/// Cloudflare puts W/ before the tag of a file it compressed on the way. The server knows and lists the tag without it.
private func plainTag(_ tag: String) -> String { tag.hasPrefix("W/") ? String(tag.dropFirst(2)) : tag }

private struct NoteRecord: Codable {
    var note: VaultNote
    var etag: String?
    var dirty: Bool
    var revision: UUID = UUID()
    // Absent in pre-1.1 journals: only explicit new captures are eligible.
    var pendingCaptureTitle: Bool?
}
private struct AttachmentRecord: Codable {
    var path: String
    var blob: UUID
    var etag: String?
    var dirty: Bool
    var revision: UUID = UUID()
}
private struct Deletion: Codable {
    var path: String
    var etag: String
}
private struct Journal: Codable {
    var notes: [NoteRecord] = []
    var attachments: [AttachmentRecord] = []
    var deletions: [Deletion] = []
    var vault: VaultConfig?
    var journalVersion: Int? = 1
    var inFlightNote: NoteRecord?
    var removedRemoteNotes: [VaultNote]?
    var folders: [String]?   // on the server at the last sync, so empty ones can be chosen too

    /// Notts 4.5 and older saved tags as they arrived. An edit made before the next sync would become a conflict.
    mutating func cleanTags() {
        for i in notes.indices { notes[i].etag = notes[i].etag.map(plainTag) }
        for i in attachments.indices { attachments[i].etag = attachments[i].etag.map(plainTag) }
        for i in deletions.indices { deletions[i].etag = plainTag(deletions[i].etag) }
        if var pending = inFlightNote { pending.etag = pending.etag.map(plainTag); inFlightNote = pending }
    }
}

private func validPath(_ path: String, markdown: Bool = false) -> Bool {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/"),
          !path.contains("\\"), !path.contains("\0") else { return false }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }) else { return false }
    return !markdown || path.lowercased().hasSuffix(".md")
}

actor VaultStore {
    private let directory: URL
    private var journal: Journal?
    private var syncing = false
    private var activeCapture: UUID?
    private var staged = 0   // downloads in memory that are not in the journal file yet
    private(set) var journalWrites = 0

    init(directory: URL) { self.directory = directory }

    func setActiveCapture(_ id: UUID?) { activeCapture = id }

    private func load() throws -> Journal {
        if let journal = journal { return journal }
        let file = directory.appendingPathComponent("journal.json")
        var result = Journal()
        if FileManager.default.fileExists(atPath: file.path) {
            result = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: file))
            result.cleanTags()
        }
        journal = result
        return result
    }

    private func persist(_ value: Journal) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(value)
        try data.write(to: directory.appendingPathComponent("journal.json"), options: .atomic)
        journal = value
        staged = 0
        journalWrites += 1
    }
    /// The journal holds every note, so writing it after each downloaded file made the first sync very slow.
    /// A download that is lost with the app is simply made again.
    private func stage(_ value: Journal) throws {
        journal = value
        staged += 1
        if staged >= 100 { try persist(value) }
    }
    private func persistStaged() throws {
        if staged > 0, let journal { try persist(journal) }
    }

    private func blobURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("Attachments", isDirectory: true).appendingPathComponent(id.uuidString)
    }

    private func writeBlob(_ data: Data) throws -> UUID {
        let id = UUID()
        let url = blobURL(id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return id
    }

    func notes() throws -> [VaultNote] {
        try load().notes.map(\.note).sorted { $0.path < $1.path }
    }

    func save(_ note: VaultNote) throws {
        var note = note
        guard validPath(note.path, markdown: true) else { throw VaultError.invalidPath }
        var state = try load()
        let key = NoteNaming.pathKey(note.path)
        let samePath = state.notes.contains(where: { $0.note.id == note.id && $0.note.path == note.path })
        if !samePath {
            guard !state.notes.contains(where: { NoteNaming.pathKey($0.note.path) == key && $0.note.id != note.id }),
                  !state.attachments.contains(where: { NoteNaming.pathKey($0.path) == key }) else { throw VaultError.duplicatePath }
        }
        // Reusing a deleted name cancels that tombstone; reconciliation will
        // preserve both the new local note and any existing remote version.
        state.deletions.removeAll { $0.path == note.path }
        if let i = state.notes.firstIndex(where: { $0.note.id == note.id }) {
            let old = state.notes[i]
            if old.note == note { return }
            note.modified = old.note.text == note.text ? old.note.modified : Date()
            if old.note.path != note.path {
                if let etag = old.etag { state.deletions.append(Deletion(path: old.note.path, etag: etag)) }
                state.notes[i] = NoteRecord(note: note, etag: nil, dirty: true)
            } else {
                state.notes[i] = NoteRecord(note: note, etag: old.etag, dirty: true, pendingCaptureTitle: old.pendingCaptureTitle)
            }
        } else {
            note.modified = note.modified ?? Date()
            state.notes.append(NoteRecord(note: note, etag: nil, dirty: true))
        }
        try persist(state)
    }

    /// Still called by its ID, in whichever folder it was started.
    private static func hasCaptureName(_ note: VaultNote) -> Bool {
        (note.path as NSString).lastPathComponent.lowercased() == (note.id.uuidString + ".md").lowercased()
    }

    // Call exactly once for a genuinely new UUID capture, never for imports.
    func saveCapture(_ note: VaultNote) throws {
        guard validPath(note.path, markdown: true), Self.hasCaptureName(note) else { throw VaultError.invalidPath }
        var state = try load()
        let key = NoteNaming.pathKey(note.path)
        guard !state.notes.contains(where: { $0.note.id == note.id || NoteNaming.pathKey($0.note.path) == key }),
              !state.attachments.contains(where: { NoteNaming.pathKey($0.path) == key }),
              !state.deletions.contains(where: { NoteNaming.pathKey($0.path) == key }) else { throw VaultError.duplicatePath }
        var note = note
        note.modified = note.modified ?? Date()
        state.notes.append(NoteRecord(note: note, etag: nil, dirty: true, pendingCaptureTitle: true))
        try persist(state)
    }

    // The editor may have queued an old path before sync or manual rename.
    func saveEditedText(id: UUID, text: String, titled: Bool? = nil) throws {
        let state = try load()
        guard var note = state.notes.first(where: { $0.note.id == id })?.note else { throw VaultError.invalidPath }
        note.text = text
        note.titled = titled ?? note.titled
        try save(note)
    }

    // Explicit renames, including keeping the UUID filename, opt out forever.
    func rename(id: UUID, path: String) throws {
        var state = try load()
        guard let i = state.notes.firstIndex(where: { $0.note.id == id }) else { throw VaultError.invalidPath }
        if state.notes[i].note.path == path {
            if state.notes[i].pendingCaptureTitle == true {
                state.notes[i].pendingCaptureTitle = nil
                state.notes[i].revision = UUID()
                try persist(state)
            }
        } else {
            var note = state.notes[i].note
            note.path = path
            try save(note)
        }
    }

    /// Puts the note in another folder under the same name, or "Name (2)" when that is taken.
    func move(id: UUID, to folder: String) throws {
        var state = try load()
        guard let i = state.notes.firstIndex(where: { $0.note.id == id }) else { throw VaultError.invalidPath }
        let old = state.notes[i]
        guard NoteNaming.folder(old.note.path) != folder else { return }
        let name = ((old.note.path as NSString).lastPathComponent as NSString).deletingPathExtension
        let occupied = state.notes.map { $0.note.path } + state.attachments.map { $0.path }
        var note = old.note
        note.path = NoteNaming.availablePath(stem: NoteNaming.join(folder, name), occupied: occupied)
        guard validPath(note.path, markdown: true) else { throw VaultError.invalidPath }
        // Moving back before a sync: the server still has the file, so continue from that version instead of making a copy.
        let waiting = state.deletions.first { $0.path == note.path }
        state.deletions.removeAll { $0.path == note.path }
        if let etag = old.etag { state.deletions.append(Deletion(path: old.note.path, etag: etag)) }
        // A new note that is still unnamed gets its name in the new folder.
        state.notes[i] = NoteRecord(note: note, etag: waiting?.etag, dirty: true, pendingCaptureTitle: old.pendingCaptureTitle)
        try persist(state)
    }

    /// Every folder a note can go in, without the top of the vault.
    func folders() throws -> [String] {
        let state = try load()
        var found = Set(state.folders ?? [])
        for record in state.notes {
            var folder = NoteNaming.folder(record.note.path)
            while !folder.isEmpty {
                found.insert(folder)
                folder = NoteNaming.folder(folder)
            }
        }
        return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Everything in the folder and in the folders inside it.
    func files(in folder: String) throws -> [String] {
        let state = try load()
        return (state.notes.map { $0.note.path } + state.attachments.map { $0.path }).filter { $0.hasPrefix(folder + "/") }
    }

    /// Renames or moves a folder with all that is in it. Without `to` it is deleted, but only if it holds nothing beyond `confirmed`.
    /// The server does it in one step, which keeps the dates of the notes. Until it has, nothing changes here.
    func changeFolder(_ from: String, to: String?, confirmed: Set<String> = [], config: VaultConfig?, password: String, cellular: Bool = true) async throws {
        guard !syncing else { throw VaultError.busy }
        syncing = true
        defer { syncing = false }
        guard try load().vault == config else { throw VaultError.differentVault }
        let own = NoteNaming.pathKey(from), key = to.map(NoteNaming.pathKey)
        if let to {
            guard validPath(from), validPath(to), to != from, !to.hasPrefix(from + "/") else { throw VaultError.folderName }
        }
        /// "work" and "Work" are the same folder on Windows.
        func taken(_ paths: [String]) -> Bool {
            guard let key, key != own else { return to.map { new in paths.contains { $0 == new || $0.hasPrefix(new + "/") } } ?? false }
            return paths.map(NoteNaming.pathKey).contains { $0 == key || $0.hasPrefix(key + "/") }
        }
        let state = try load()
        guard !taken(state.notes.map { $0.note.path } + state.attachments.map { $0.path }) else { throw VaultError.folderTaken }
        if let config {
            let client = try DAVClient(config: config, password: password, cellular: cellular)
            let listing = try await client.list()
            guard !taken(Array(listing.keys)) else { throw VaultError.folderTaken }
            if to == nil {
                let there = listing.values.filter { !$0.collection && $0.path.hasPrefix(from + "/") }.map { $0.path }
                guard confirmed.isSuperset(of: there) else { throw VaultError.folderChanged }
            }
            if listing[from] != nil {
                if let to { try await client.makeParents(to); try await client.moveFolder(from, to: to) }
                else { try await client.deleteFolder(from) }
            }
        }
        try follow(from, to: to, confirmed: confirmed)
    }
    private func follow(_ from: String, to: String?, confirmed: Set<String>) throws {
        var state = try load(), blobs: [UUID] = []
        func new(_ path: String) -> String? { NoteNaming.following(path, from: from, to: to) }
        state.notes = state.notes.compactMap { record in
            var record = record
            if let path = new(record.note.path) { record.note.path = path; return record }
            // Written after the question was asked, so it was not part of the answer.
            return record.etag == nil && !confirmed.contains(record.note.path) ? record : nil
        }
        state.attachments = state.attachments.compactMap { record in
            var record = record
            if let path = new(record.path) { record.path = path; return record }
            if record.etag == nil && !confirmed.contains(record.path) { return record }
            blobs.append(record.blob)
            return nil
        }
        state.deletions = state.deletions.compactMap { deletion in new(deletion.path).map { Deletion(path: $0, etag: deletion.etag) } }
        state.folders = state.folders?.compactMap(new)
        if let pending = state.inFlightNote { state.inFlightNote = new(pending.note.path).map { var record = pending; record.note.path = $0; return record } }
        try persist(state)
        for blob in blobs { try? FileManager.default.removeItem(at: blobURL(blob)) }
    }

    func updateFolders(_ paths: [String]) throws {
        let found = paths.filter { !$0.split(separator: "/").contains("_attachments") }.sorted()
        var state = try load()
        guard state.folders != found else { return }
        state.folders = found
        try persist(state)
    }

    // sync invokes this only after the remote listing has been verified.
    func prepareCaptureNames(remotePaths: [String], excluding: Set<UUID>) throws {
        var state = try load()
        var occupied = remotePaths + state.notes.map { $0.note.path } + state.attachments.map { $0.path } + state.deletions.map { $0.path }
        var changed = false
        for i in state.notes.indices {
            let record = state.notes[i]
            guard record.pendingCaptureTitle == true, record.etag == nil, record.dirty,
                  !excluding.contains(record.note.id), record.note.id != activeCapture,
                  Self.hasCaptureName(record.note),
                  let stem = NoteNaming.fileStem(record.note.text) else { continue }
            let path = NoteNaming.availablePath(stem: NoteNaming.join(NoteNaming.folder(record.note.path), stem), occupied: occupied)
            state.notes[i].note.path = path
            state.notes[i].pendingCaptureTitle = nil
            state.notes[i].revision = UUID()
            occupied.append(path)
            changed = true
        }
        if changed { try persist(state) }
    }

    func remove(_ id: UUID) throws {
        var state = try load()
        guard let i = state.notes.firstIndex(where: { $0.note.id == id }) else { return }
        let old = state.notes.remove(at: i)
        if let etag = old.etag { state.deletions.append(Deletion(path: old.note.path, etag: etag)) }
        try persist(state)
    }

    func attachment(_ path: String) throws -> Data? {
        guard validPath(path) else { throw VaultError.invalidPath }
        guard let item = try load().attachments.first(where: { $0.path == path }) else { return nil }
        return try Data(contentsOf: blobURL(item.blob), options: .mappedIfSafe)
    }

    func attachment(for reference: String, from notePath: String) throws -> (path: String, data: Data)? {
        let paths = try load().attachments.map(\.path)
        guard let path = AttachmentLookup.path(reference, from: notePath, in: paths), let data = try attachment(path) else { return nil }
        return (path, data)
    }

    func saveAttachment(_ data: Data, at path: String) throws {
        guard validPath(path), !path.lowercased().hasSuffix(".md") else { throw VaultError.invalidPath }
        var state = try load()
        guard !state.notes.contains(where: { $0.note.path == path }) else { throw VaultError.duplicatePath }
        if let i = state.attachments.firstIndex(where: { $0.path == path }) {
            let old = state.attachments[i]
            if try Data(contentsOf: blobURL(old.blob), options: .mappedIfSafe) == data { return }
            state.attachments[i] = AttachmentRecord(path: path, blob: try writeBlob(data), etag: old.etag, dirty: true)
            try persist(state)
            try? FileManager.default.removeItem(at: blobURL(old.blob))
        } else {
            state.attachments.append(AttachmentRecord(path: path, blob: try writeBlob(data), etag: nil, dirty: true))
            try persist(state)
        }
    }

    /// Follows a changed vault address. Nil when it is still the same one. Nothing is removed from a server.
    /// Files both addresses reach stay as they are. The others leave this iPhone, but only once the old address has them.
    func follow(_ config: VaultConfig, password: String, cellular: Bool = true) async throws -> VaultMove? {
        guard let old = try load().vault, old != config else { return nil }
        let move = VaultMove(from: old, to: config)
        // A mistyped address or password fails here, before anything changes.
        _ = try await DAVClient(config: config, password: password, cellular: cellular).list()
        if try hasUnsent(move) {
            // The password belongs to the new address, so it goes to no other server or user.
            guard move.sameServer else { throw VaultError.unsent }
            try await sync(config: old, password: password, cellular: cellular)
            guard try !hasUnsent(move) else { throw VaultError.unsent }
        }
        // No waiting from the check to the end, so no edit can come in between.
        var state = try load()
        let blobs = state.attachments.filter { move.file($0.path) == nil }.map(\.blob)
        state.notes = state.notes.compactMap { record in
            guard let path = move.file(record.note.path) else { return nil }
            var record = record; record.note.path = path; return record
        }
        state.attachments = state.attachments.compactMap { record in
            guard let path = move.file(record.path) else { return nil }
            var record = record; record.path = path; return record
        }
        state.deletions = state.deletions.compactMap { deletion in
            move.file(deletion.path).map { Deletion(path: $0, etag: deletion.etag) }
        }
        state.folders = nil
        state.vault = config
        try persist(state)
        for blob in blobs { try? FileManager.default.removeItem(at: blobURL(blob)) }
        return move
    }
    /// Whether something still has to be uploaded or deleted. With a move, only what the new address doesn't reach counts.
    func hasUnsent(_ move: VaultMove? = nil) throws -> Bool {
        let state = try load()
        func counts(_ path: String) -> Bool { move?.file(path) == nil }
        return state.inFlightNote != nil
            || state.notes.contains { $0.dirty && counts($0.note.path) }
            || state.attachments.contains { $0.dirty && counts($0.path) }
            || state.deletions.contains { counts($0.path) }
    }

    func sync(config: VaultConfig, password: String, excludingCaptureIDs: Set<UUID> = [], cellular: Bool = true) async throws {
        guard !syncing else { throw VaultError.busy }
        syncing = true
        defer { syncing = false }
        let client = try DAVClient(config: config, password: password, cellular: cellular)
        defer { try? persistStaged() }
        let binding = try load()
        if let previous = binding.vault {
            guard previous == config else { throw VaultError.differentVault }
        } else {
            // A legacy cache with remote history cannot be safely attributed to
            // the selected vault. Never guess where its pending edits belong.
            guard binding.journalVersion != nil || (binding.notes.isEmpty && binding.attachments.isEmpty && binding.deletions.isEmpty),
                  binding.deletions.isEmpty,
                  !binding.notes.contains(where: { $0.etag != nil || !$0.dirty }),
                  !binding.attachments.contains(where: { $0.etag != nil || !$0.dirty }) else { throw VaultError.unboundCache }
        }
        // A complete snapshot is required before processing any queued operation.
        let listing = try await client.list()
        for item in listing.values where !item.collection {
            guard item.etag != nil else { throw VaultError.missingETag }
        }
        if binding.vault == nil {
            var state = try load()
            state.vault = config
            state.journalVersion = 1
            try persist(state)
        }
        if let pending = try load().inFlightNote {
            let remoteETag = listing[pending.note.path]?.etag
            let matched: String?
            if let remoteETag, remoteETag != pending.etag,
               try await client.get(pending.note.path, etag: remoteETag) == Data(pending.note.text.utf8) {
                matched = remoteETag
            } else { matched = nil }
            try finishWrite(pending, etag: matched)
        }
        try updateDates(listing.compactMapValues(\.modified))
        try updateFolders(listing.values.filter { $0.collection }.map { $0.path })
        for item in listing.values where !item.collection {
            guard let etag = item.etag else { throw VaultError.missingETag }
            var state = try load()
            if state.deletions.contains(where: { $0.path == item.path }) { continue }
            if item.path.lowercased().hasSuffix(".md") {
                let existing = state.notes.first(where: { $0.note.path == item.path })
                if let existing = existing, existing.etag == etag { continue }
                let data = try await client.get(item.path, etag: etag)
                guard let text = String(data: data, encoding: .utf8) else { throw VaultError.invalidResponse }
                state = try load()
                if state.deletions.contains(where: { $0.path == item.path }) { continue }
                if let i = state.notes.firstIndex(where: { $0.note.path == item.path }) {
                    if state.notes[i].etag == etag { continue }
                    // Being typed in right now: its save comes with the old version, so the next sync keeps both texts.
                    if state.notes[i].note.id == activeCapture, !state.notes[i].dirty { continue }
                    // An unversioned local creation is not the same file merely
                    // because a concurrent remote creation has identical bytes.
                    if state.notes[i].dirty && state.notes[i].etag != nil && state.notes[i].note.text == text {
                        state.notes[i].etag = etag; state.notes[i].dirty = false
                        state.notes[i].pendingCaptureTitle = nil
                        try stage(state); continue
                    }
                    if state.notes[i].dirty {
                        let conflictPath = uniquePath(state.notes[i].note.path, state: state, remote: listing)
                        state.notes[i].note.path = conflictPath
                        state.notes[i].etag = nil
                        state.notes[i].pendingCaptureTitle = nil
                        state.notes[i].revision = UUID()
                        state.notes.append(NoteRecord(note: VaultNote(path: item.path, text: text, modified: item.modified), etag: etag, dirty: false))
                    } else {
                        state.notes[i].note.text = text; state.notes[i].note.modified = item.modified; state.notes[i].etag = etag; state.notes[i].revision = UUID()
                        state.notes[i].pendingCaptureTitle = nil
                    }
                } else { state.notes.append(NoteRecord(note: VaultNote(path: item.path, text: text, modified: item.modified), etag: etag, dirty: false)) }
                try stage(state)
            } else {
                let existing = state.attachments.first(where: { $0.path == item.path })
                if let existing = existing, existing.etag == etag { continue }
                let data = try await client.get(item.path, etag: etag)
                state = try load()
                if let i = state.attachments.firstIndex(where: { $0.path == item.path }) {
                    if state.attachments[i].etag == etag { continue }
                    if state.attachments[i].dirty,
                       try Data(contentsOf: blobURL(state.attachments[i].blob), options: .mappedIfSafe) == data {
                        state.attachments[i].etag = etag; state.attachments[i].dirty = false
                        try persist(state); continue
                    }
                    if state.attachments[i].dirty {
                        let conflictPath = uniquePath(item.path, state: state, remote: listing)
                        state.attachments[i].path = conflictPath
                        state.attachments[i].etag = nil; state.attachments[i].revision = UUID()
                        state.attachments.append(AttachmentRecord(path: item.path, blob: try writeBlob(data), etag: etag, dirty: false))
                    } else {
                        let prior = state.attachments[i].blob
                        state.attachments[i] = AttachmentRecord(path: item.path, blob: try writeBlob(data), etag: etag, dirty: false)
                        try persist(state)
                        try? FileManager.default.removeItem(at: blobURL(prior))
                        continue
                    }
                } else { state.attachments.append(AttachmentRecord(path: item.path, blob: try writeBlob(data), etag: etag, dirty: false)) }
                try stage(state)
            }
        }
        try persistStaged()
        // Confirm disappearance independently; a partial listing must never
        // discard bytes. Keep the original in local recovery storage.
        for record in try load().notes where record.etag != nil && listing[record.note.path] == nil {
            guard try await client.isMissing(record.note.path) else { continue }
            var current = try load()
            guard let index = current.notes.firstIndex(where: {
                $0.note.id == record.note.id && $0.revision == record.revision
            }) else { continue }
            if record.dirty {
                current.notes[index].note.path = uniquePath(record.note.path, state: current, remote: listing)
                current.notes[index].etag = nil
                current.notes[index].revision = UUID()
            } else {
                current.removedRemoteNotes = (current.removedRemoteNotes ?? []) + [record.note]
                current.notes.remove(at: index)
            }
            try persist(current)
        }
        try prepareCaptureNames(remotePaths: Array(listing.keys), excluding: excludingCaptureIDs)
        for record in try load().notes where record.dirty && record.pendingCaptureTitle != true {
            try await client.makeParents(record.note.path)
            var before = try load()
            guard before.notes.contains(where: { $0.note.id == record.note.id && $0.revision == record.revision && $0.dirty }) else { continue }
            before.inFlightNote = record
            try persist(before)
            let response = try await client.put(record.note.path, data: Data(record.note.text.utf8), etag: record.etag)
            if response.status == 412 { try finishWrite(record, etag: nil); throw VaultError.conflict }
            guard (200...299).contains(response.status) else { throw VaultError.http(response.status) }
            let etag: String?
            if let value = response.etag { etag = value }
            else { etag = try await client.receipt(record.note.path, content: Data(record.note.text.utf8)) }
            // If another writer changed it after PUT, reconcile before advancing.
            guard let etag else { return }
            try finishWrite(record, etag: etag)
        }
        for record in try load().attachments where record.dirty {
            try await client.makeParents(record.path)
            guard try load().attachments.contains(where: { $0.path == record.path && $0.revision == record.revision && $0.dirty }) else { continue }
            let data = try Data(contentsOf: blobURL(record.blob), options: .mappedIfSafe)
            let response = try await client.put(record.path, data: data, etag: record.etag)
            if response.status == 412 { throw VaultError.conflict }
            guard (200...299).contains(response.status) else { throw VaultError.http(response.status) }
            let etag: String?
            if let value = response.etag { etag = value }
            else { etag = try await client.receipt(record.path, content: data) }
            guard let etag else { continue }
            var s = try load()
            if let i = s.attachments.firstIndex(where: { $0.path == record.path }) {
                s.attachments[i].etag = etag
                if s.attachments[i].revision == record.revision { s.attachments[i].dirty = false }
                try persist(s)
            }
        }
        // Complete uploads first, so a failed rename never deletes its source.
        let beforeDeletes = try load()
        if !beforeDeletes.notes.contains(where: { $0.dirty }) && !beforeDeletes.attachments.contains(where: { $0.dirty }) {
            for deletion in beforeDeletes.deletions {
                let current = try load()
                guard current.deletions.contains(where: { $0.path == deletion.path && $0.etag == deletion.etag }),
                      !current.notes.contains(where: { $0.note.path == deletion.path }),
                      !current.attachments.contains(where: { $0.path == deletion.path }) else { continue }
                if let item = listing[deletion.path], item.etag == deletion.etag {
                    let status = try await client.delete(deletion.path, etag: deletion.etag)
                    if status == 412 { throw VaultError.conflict }
                    guard status == 404 || (200...299).contains(status) else { throw VaultError.http(status) }
                }
                var s = try load()
                s.deletions.removeAll { $0.path == deletion.path && $0.etag == deletion.etag }
                try persist(s)
            }
        }
    }

    /// Server dates for notes without a local edit waiting; an unsynced edit is newer than the server's date.
    func updateDates(_ dates: [String: Date]) throws {
        var state = try load()
        var changed = false
        for i in state.notes.indices where !state.notes[i].dirty {
            guard let date = dates[state.notes[i].note.path], date != state.notes[i].note.modified else { continue }
            state.notes[i].note.modified = date
            changed = true
        }
        if changed { try persist(state) }
    }

    private func finishWrite(_ record: NoteRecord, etag: String?) throws {
        var state = try load()
        if let etag {
            if let i = state.notes.firstIndex(where: { $0.note.path == record.note.path }) {
                if state.notes[i].note.id == record.note.id {
                    state.notes[i].etag = etag
                    state.notes[i].pendingCaptureTitle = nil
                    if state.notes[i].revision == record.revision { state.notes[i].dirty = false }
                }
            } else {
                state.deletions.removeAll { $0.path == record.note.path }
                state.deletions.append(Deletion(path: record.note.path, etag: etag))
            }
        }
        state.inFlightNote = nil
        try persist(state)
    }

    private func uniquePath(_ path: String, state: Journal, remote: [String: DAVItem]) -> String {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension
        let base = ext.isEmpty ? path : String(path.dropLast(ext.count + 1))
        var candidate: String
        repeat {
            candidate = base + " (conflict " + UUID().uuidString + ")" + (ext.isEmpty ? "" : "." + ext)
        } while remote[candidate] != nil || state.notes.contains(where: { $0.note.path == candidate }) || state.attachments.contains(where: { $0.path == candidate })
        return candidate
    }

    /// Brings the bookmarks of this iPhone and of the server together: the whole list, and the part that is on the server now.
    /// Nil while there is no list on the server. Only the Windows app can start its file.
    func syncBookmarks(_ local: [String], since synced: [String]?, config: VaultConfig, password: String, cellular: Bool = true, device: String) async throws -> (all: [String], synced: [String])? {
        let client = try DAVClient(config: config, password: password, cellular: cellular)
        // A new note gets its name when it is uploaded; until then the server knows no such file.
        let unsent = Set(try load().notes.filter { $0.etag == nil }.map { $0.note.path })
        for _ in 1...3 {
            guard let file = try await client.bookmarks() else { return nil }
            let remote = try Bookmarks.read(file.data), all = Bookmarks.merge(local, remote, since: synced)
            let sent = all.filter { !unsent.contains($0) || remote.contains($0) }
            if sent == remote { return (all, sent) }
            let status = try await client.put(Bookmarks.file, data: Bookmarks.write(sent, into: file.data, device: device), etag: file.etag).status
            if (200...299).contains(status) { return (all, sent) }
            guard status == 412 else { throw VaultError.http(status) }
        }
        throw VaultError.conflict
    }
}

/// The bookmarks of the Windows app. They lie in the file it shares its settings with, which holds much more than them.
enum Bookmarks {
    static let file = ".plainva/sync/settings.json"

    /// What was added and removed on either side since both lists were the same. Without that knowledge nothing is removed.
    static func merge(_ local: [String], _ remote: [String], since synced: [String]?) -> [String] {
        guard let synced else { return remote + local.filter { !remote.contains($0) } }
        if local == synced { return remote }
        if remote == synced { return local }
        let removed = Set(synced).subtracting(local)
        return remote.filter { !removed.contains($0) } + local.filter { !synced.contains($0) && !remote.contains($0) }
    }
    static func read(_ data: Data) throws -> [String] {
        guard let entry = try document(data).entries["bookmarks"] as? [String: Any], entry["deleted"] as? Bool != true else { return [] }
        guard let paths = entry["value"] as? [String] else { throw VaultError.invalidResponse }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }
    /// Changes the bookmarks and nothing else. The higher number makes the Windows app take them.
    static func write(_ paths: [String], into data: Data, device: String, at date: Date = Date()) throws -> Data {
        var (all, entries, rev) = try document(data)
        rev += 1
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp: [String: Any] = ["rev": rev, "updatedAt": format.string(from: date), "deviceId": device]
        var entry = stamp, values = all["values"] as? [String: Any] ?? [:]
        // The Windows app writes an empty list as a deleted setting.
        if paths.isEmpty { entry["deleted"] = true; values.removeValue(forKey: "bookmarks") }
        else { entry["value"] = paths; values["bookmarks"] = paths }
        entries["bookmarks"] = entry
        all["entries"] = entries; all["values"] = values
        all.merge(stamp) { _, new in new }
        return try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
    private static func document(_ data: Data) throws -> (all: [String: Any], entries: [String: Any], rev: Int) {
        guard let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], all["format"] as? String == "plainva-profile",
              all["version"] as? Int == 2, let rev = all["rev"] as? Int, let entries = all["entries"] as? [String: Any] else { throw VaultError.invalidResponse }
        return (all, entries, rev)
    }
}

struct DAVItem {
    var path: String
    var collection: Bool
    var etag: String?
    var modified: Date?
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

final class DAVClient {
    private let root: URL
    private let authorization: String
    private let session: URLSession
    /// Lets the tests stand in for the server.
    static var protocols: [AnyClass] = []
    init(config: VaultConfig, password: String, cellular: Bool = true) throws {
        guard var components = URLComponents(url: config.baseURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", components.host != nil,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil else { throw VaultError.invalidOrigin }
        if !components.path.hasSuffix("/") { components.path += "/" }
        guard let url = components.url else { throw VaultError.invalidOrigin }
        root = url
        authorization = "Basic " + Data((config.username + ":" + password).utf8).base64EncodedString()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.allowsCellularAccess = cellular
        configuration.protocolClasses = Self.protocols + (configuration.protocolClasses ?? [])
        session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }
    private func url(_ path: String) throws -> URL {
        guard validPath(path) || path == Bookmarks.file else { throw VaultError.invalidPath }
        return path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
    }
    private func request(_ url: URL, method: String, headers: [String: String] = [:], body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw VaultError.invalidResponse }
        return (data, http)
    }
    private func tag(_ response: HTTPURLResponse) -> String? { response.value(forHTTPHeaderField: "ETag").map(plainTag) }
    func get(_ path: String, etag: String) async throws -> Data {
        let (data, response) = try await request(url(path), method: "GET", headers: ["If-Match": etag])
        guard response.statusCode == 200 else { throw VaultError.http(response.statusCode) }
        return data
    }
    func bookmarks() async throws -> (data: Data, etag: String)? {
        let (data, response) = try await request(url(Bookmarks.file), method: "GET", headers: ["Cache-Control": "no-cache"])
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else { throw VaultError.http(response.statusCode) }
        guard let etag = tag(response) else { throw VaultError.missingETag }
        return (data, etag)
    }
    func delete(_ path: String, etag: String) async throws -> Int {
        try await request(url(path), method: "DELETE", headers: ["If-Match": etag]).1.statusCode
    }
    /// Never replaces a folder that is already there.
    func moveFolder(_ path: String, to: String) async throws {
        let headers = ["Destination": try url(to).appendingPathComponent("").absoluteString, "Overwrite": "F"]
        let status = try await request(url(path).appendingPathComponent(""), method: "MOVE", headers: headers).1.statusCode
        if status == 412 { throw VaultError.folderTaken }
        guard (200...299).contains(status) else { throw VaultError.http(status) }
    }
    func deleteFolder(_ path: String) async throws {
        let status = try await request(url(path).appendingPathComponent(""), method: "DELETE").1.statusCode
        guard status == 404 || (200...299).contains(status) else { throw VaultError.http(status) }
    }
    func isMissing(_ path: String) async throws -> Bool {
        let (_, response) = try await request(url(path), method: "HEAD", headers: ["Cache-Control": "no-cache"])
        if response.statusCode == 404 { return true }
        guard response.statusCode == 200 else { throw VaultError.http(response.statusCode) }
        return false
    }
    func receipt(_ path: String, content: Data) async throws -> String? {
        let (body, response) = try await request(url(path), method: "GET", headers: ["Cache-Control": "no-cache"])
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else { throw VaultError.http(response.statusCode) }
        return body == content ? tag(response) : nil
    }
    func put(_ path: String, data: Data, etag: String?) async throws -> (status: Int, etag: String?) {
        let headers = etag.map { ["If-Match": $0] } ?? ["If-None-Match": "*"]
        let (_, response) = try await request(url(path), method: "PUT", headers: headers, body: data)
        return (response.statusCode, tag(response))
    }
    func makeParents(_ path: String) async throws {
        let parts = path.split(separator: "/").dropLast()
        var parent = ""
        for part in parts {
            parent = parent.isEmpty ? String(part) : parent + "/" + part
            let (_, response) = try await request(url(parent), method: "MKCOL")
            guard (200...299).contains(response.statusCode) || response.statusCode == 405 else { throw VaultError.http(response.statusCode) }
        }
    }
    func list() async throws -> [String: DAVItem] {
        var result: [String: DAVItem] = [:]
        var directories = [""]
        var visited = Set<String>()
        while let directory = directories.popLast() {
            guard visited.insert(directory).inserted else { throw VaultError.invalidResponse }
            let target = directory.isEmpty ? root : try url(directory).appendingPathComponent("")
            let body = Data("<?xml version=\"1.0\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/><d:getetag/><d:getlastmodified/></d:prop></d:propfind>".utf8)
            let (data, response) = try await request(target, method: "PROPFIND", headers: ["Depth": "1", "Content-Type": "application/xml"], body: body)
            guard response.statusCode == 207 else { throw VaultError.http(response.statusCode) }
            let parser = DAVParser(root: root, directory: directory)
            let items = try parser.parse(data)
            for item in items {
                guard result[item.path] == nil else { throw VaultError.invalidResponse }
                result[item.path] = item
                if item.collection { directories.append(item.path) }
            }
        }
        return result
    }
}

final class DAVParser: NSObject, XMLParserDelegate {
    private let root: URL
    private let directory: String
    private var stack: [String] = []
    private var text = ""
    private var href: String?
    private var etag: String?
    private var modified: Date?
    private var collection = false
    private var status: String?
    private var bad = false
    private var items: [DAVItem] = []
    private var sawSelf = false
    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()
    init(root: URL, directory: String) { self.root = root; self.directory = directory }
    func parse(_ data: Data) throws -> [DAVItem] {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        guard parser.parse(), !bad, sawSelf else { throw VaultError.invalidResponse }
        return items
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        stack.append((namespaceURI ?? "") + "|" + elementName)
        text = ""
        if namespaceURI == "DAV:" && elementName == "response" { href = nil; etag = nil; modified = nil; collection = false; status = nil }
        if namespaceURI == "DAV:" && elementName == "collection" { collection = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        defer { if !stack.isEmpty { stack.removeLast() }; text = "" }
        guard namespaceURI == "DAV:" else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "href": href = value
        case "getetag": etag = value.isEmpty ? nil : plainTag(value)
        case "getlastmodified": modified = Self.dates.date(from: value)
        case "status": if !value.contains(" 200 ") { bad = true }; status = value
        case "response":
            guard status != nil, let href = href, let parsed = URL(string: href, relativeTo: root)?.absoluteURL,
                  let base = URLComponents(url: root, resolvingAgainstBaseURL: false),
                  let candidate = URLComponents(url: parsed, resolvingAgainstBaseURL: false),
                  candidate.scheme?.lowercased() == base.scheme?.lowercased(),
                  candidate.host?.lowercased() == base.host?.lowercased(),
                  (candidate.port ?? 443) == (base.port ?? 443), candidate.user == nil, candidate.password == nil,
                  candidate.query == nil, candidate.fragment == nil else { bad = true; return }
            let rootPath = base.percentEncodedPath
            let path = candidate.percentEncodedPath
            guard path.hasPrefix(rootPath), let decoded = String(path.dropFirst(rootPath.count)).removingPercentEncoding else { bad = true; return }
            let relative = decoded.hasSuffix("/") ? String(decoded.dropLast()) : decoded
            if relative == directory {
                guard !sawSelf && collection else { bad = true; return }
                sawSelf = true; return
            }
            guard validPath(relative), relative.split(separator: "/").dropLast().joined(separator: "/") == directory else {
                // Ignore hidden metadata only when it is a direct child.
                let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
                if parts.last?.hasPrefix(".") == true && parts.dropLast().joined(separator: "/") == directory { return }
                bad = true; return
            }
            items.append(DAVItem(path: relative, collection: collection, etag: etag, modified: modified))
        default: break
        }
    }
}
