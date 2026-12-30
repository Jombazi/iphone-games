import Foundation

struct WatchPin: Codable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let text: String
    /// When the note last changed. Pins keep their own order and leave it out.
    var date: Date? = nil
}

extension WatchPin {
    /// A note dictated on the Watch, named by its first line like any other note.
    init?(dictated: String, at date: Date = .now) {
        let text = dictated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let title = text.components(separatedBy: "\n").first, !title.isEmpty else { return nil }
        self.init(id: UUID(), title: title, text: text, date: date)
    }
    private static let key = "notts-new"
    func message() throws -> [String: Any] { [Self.key: try JSONEncoder().encode(self)] }
    init?(message: [String: Any]) {
        guard let data = message[Self.key] as? Data, let note = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = note
    }
}

/// Every note, for the list on the Watch.
struct WatchLibrary: Codable, Equatable {
    static let filename = "WatchNotes.json"
    var updated: Date = .distantPast
    var notes: [WatchPin] = []
    /// Dictated notes the iPhone has saved. The Watch keeps the others and sends them again.
    var received: [UUID] = []

    func waiting(_ notes: [WatchPin]) -> [WatchPin] {
        let done = Set(received).union(self.notes.map(\.id))
        return notes.filter { !done.contains($0.id) }
    }
    /// Pins first, then the newest.
    func list(pins: [WatchPin], waiting: [WatchPin]) -> [WatchPin] {
        let pinned = Set(pins.map(\.id))
        let rest = notes + self.waiting(waiting)
        return pins + rest.filter { !pinned.contains($0.id) }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}

/// Dictated notes on the iPhone, one file each until the note is in the vault.
struct WatchInbox {
    let folder: URL
    static let phone = WatchInbox(folder: URL.applicationSupportDirectory.appendingPathComponent("WatchInbox", isDirectory: true))

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString).appendingPathExtension("json") }
    func add(_ note: WatchPin) throws { try WatchFile.save(note, to: file(note.id)) }
    func remove(_ id: UUID) throws { try FileManager.default.removeItem(at: file(id)) }
    func notes() -> [WatchPin] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { try? WatchFile.load(WatchPin.self, from: $0) }.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }
}

enum WatchFile {
    static func load<T: Decodable>(_ type: T.Type, from file: URL) throws -> T? {
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
    static func save<T: Encodable>(_ value: T, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
}

/// Durable pins, independent of the lifetime of an iPhone Live Activity.
struct WatchPins: Codable, Equatable {
    static let widgetKind = "NottsPinnedNotes"
    static let filename = "WatchPins.json"
    private(set) var updated: Date = .distantPast
    private(set) var notes: [WatchPin] = []

    static func load(from file: URL) throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Self() }
    }

    func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    mutating func pin(_ note: WatchPin, at date: Date = .now) -> Bool {
        guard notes.first != note else { return false }
        notes.removeAll { $0.id == note.id }
        notes.insert(note, at: 0)
        advance(to: date)
        return true
    }

    mutating func edit(_ note: WatchPin, at date: Date = .now) -> Bool {
        guard let index = notes.firstIndex(where: { $0.id == note.id }), notes[index] != note else { return false }
        notes[index] = note
        advance(to: date)
        return true
    }

    mutating func remove(_ ids: Set<UUID>, at date: Date = .now) -> Bool {
        guard notes.contains(where: { ids.contains($0.id) }) else { return false }
        notes.removeAll { ids.contains($0.id) }
        advance(to: date)
        return true
    }

    mutating func accept(_ received: Self) -> Bool {
        guard received.updated > updated else { return false }
        self = received
        return true
    }

    private mutating func advance(to date: Date) {
        updated = max(updated.addingTimeInterval(0.001), date)
    }
}

enum WatchRoute: Equatable {
    case list, new, note(UUID)
    static let scheme = "nottswatch"

    init?(url: URL) {
        guard url.scheme == Self.scheme else { return nil }
        switch url.host {
        case "notes": self = .list
        case "new": self = .new
        case "note":
            guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value,
                  let id = UUID(uuidString: value) else { return nil }
            self = .note(id)
        default: return nil
        }
    }

    var url: URL {
        switch self {
        case .list: return URL(string: "\(Self.scheme)://notes")!
        case .new: return URL(string: "\(Self.scheme)://new")!
        case .note(let id): return URL(string: "\(Self.scheme)://note?id=\(id.uuidString)")!
        }
    }
}
