import Foundation

struct WatchPin: Codable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let text: String
    /// When the note last changed. Pins keep their own order and leave it out.
    var date: Date? = nil
    /// Set when the text was shortened to fit in a message. The list has the whole text.
    var cut: Bool? = nil
    /// Spoken on the Watch and not yet turned into text by the iPhone.
    var audio: Bool? = nil
}

extension WatchPin {
    /// The lines under the title.
    var bodyLines: [String] {
        let lines = text.components(separatedBy: "\n")
        return lines.first == title ? Array(lines.dropFirst()) : lines
    }
    /// What fits on the large complication.
    var cardLines: [String] { Array(bodyLines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(2)) }
    /// The same on both devices for the same content (FNV-1a).
    var mark: UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        func add(_ byte: UInt8) { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        for byte in title.utf8 { add(byte) }
        add(0)
        for byte in text.utf8 { add(byte) }
        var bits = (date?.timeIntervalSinceReferenceDate ?? 0).bitPattern
        for _ in 0..<8 { add(UInt8(truncatingIfNeeded: bits)); bits >>= 8 }
        return hash
    }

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
        let whole = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return pins.map { $0.cut == true ? whole[$0.id] ?? $0 : $0 } + rest.filter { !pinned.contains($0.id) }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}

/// What the Watch already has. The iPhone answers with the rest.
struct WatchAsk: Codable {
    /// 16 bytes for the ID and 8 for the mark of each note: a message holds about 64 KB.
    var have: Data
    var pins: Date
    var waiting: [WatchPin]

    init(library: WatchLibrary, pins: Date, waiting: [WatchPin]) {
        var bytes = Data(capacity: library.notes.count * 24)
        for note in library.notes {
            withUnsafeBytes(of: note.id.uuid) { bytes.append(contentsOf: $0) }
            withUnsafeBytes(of: note.mark.littleEndian) { bytes.append(contentsOf: $0) }
        }
        have = bytes
        self.pins = pins
        var room = 15_000
        self.waiting = waiting.filter { room -= $0.text.utf8.count + 200; return room > 0 }
    }
    var marks: [UUID: UInt64] {
        let bytes = [UInt8](have)
        var marks: [UUID: UInt64] = [:]
        for i in stride(from: 0, to: bytes.count - 23, by: 24) {
            let id = bytes[i..<i + 16].withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            marks[id] = bytes[i + 16..<i + 24].withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
        }
        return marks
    }
}

struct WatchAnswer: Codable {
    var updated: Date
    var changed: [WatchPin] = []
    var removed: [UUID] = []
    /// Of the notes the Watch was still holding, those that are safe on the iPhone.
    var received: [UUID] = []
    var pins: WatchPins?
    /// There is more to ask for.
    var more = false
    /// A note is too long for a message and comes as a file.
    var large = false
}

extension WatchLibrary {
    /// The newest changes first, as many as fit in one message.
    func answer(_ ask: WatchAsk, pins: WatchPins, limit: Int = 40_000) throws -> WatchAnswer {
        let have = ask.marks, ids = Set(notes.map(\.id)), saved = Set(received).union(ids)
        var answer = WatchAnswer(updated: updated)
        answer.removed = have.keys.filter { !ids.contains($0) }
        answer.received = ask.waiting.map(\.id).filter(saved.contains)
        if ask.pins != pins.updated { answer.pins = pins.short() }
        var room = limit
        for note in notes.sorted(by: { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }) where have[note.id] != note.mark {
            let size = try JSONEncoder().encode(note).count
            if size > limit { answer.large = true; continue }
            guard size <= room else { answer.more = true; break }
            room -= size
            answer.changed.append(note)
        }
        return answer
    }
    mutating func take(_ answer: WatchAnswer) {
        let old = Set(answer.removed).union(answer.changed.map(\.id))
        notes.removeAll { old.contains($0.id) }
        notes += answer.changed
        received = answer.received
        // Until everything is here, a file with the same notes is still welcome.
        if !answer.more, !answer.large { updated = max(updated, answer.updated) }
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

/// Recordings from the Watch, kept on the iPhone until they are text.
struct WatchRecordings {
    let folder: URL
    static let phone = WatchRecordings(folder: URL.applicationSupportDirectory.appendingPathComponent("WatchRecordings", isDirectory: true))
    /// A message holds about 64 KB.
    static let piece = 48_000
    static func pieces(_ data: Data) -> [Data] {
        stride(from: 0, to: data.count, by: piece).map { data.subdata(in: $0..<min($0 + piece, data.count)) }
    }

    private var files: FileManager { .default }
    private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString).appendingPathExtension("m4a") }
    private func part(_ id: UUID, _ index: Int) -> URL { folder.appendingPathComponent("\(id.uuidString).\(index)").appendingPathExtension("part") }
    func has(_ id: UUID) -> Bool { files.fileExists(atPath: file(id).path) }

    /// True once every piece is here. A piece may come twice.
    func add(_ data: Data, index: Int, of count: Int, id: UUID, date: Date) throws -> Bool {
        if has(id) { return true }
        guard count > 0, index >= 0, index < count else { return false }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: part(id, index), options: .atomic)
        let parts = (0..<count).map { part(id, $0) }
        guard parts.allSatisfy({ files.fileExists(atPath: $0.path) }) else { return false }
        var whole = Data()
        for url in parts { whole.append(try Data(contentsOf: url)) }
        try save(whole, id: id, date: date)
        for url in parts { try? files.removeItem(at: url) }
        return true
    }
    func save(_ data: Data, id: UUID, date: Date) throws {
        guard !has(id) else { return }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file(id), options: .atomic)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: file(id).path)
    }
    func remove(_ id: UUID) {
        let all = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in all where url.lastPathComponent.hasPrefix(id.uuidString) { try? files.removeItem(at: url) }
    }
    /// The oldest first.
    func all() -> [(id: UUID, date: Date, url: URL)] {
        let all = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return all.compactMap { url in
            guard url.pathExtension == "m4a", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
            let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (id, date ?? .now, url)
        }.sorted { $0.date < $1.date }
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

    /// What the large complication shows. Only a change of this is worth one of the 50 fast updates a day.
    var face: [String] { notes.first.map { [$0.id.uuidString, String($0.title.prefix(200))] + $0.cardLines.map { String($0.prefix(200)) } } ?? [] }
    /// Small enough for a message.
    func short(_ limit: Int = 12_000) -> Self {
        var copy = self, length = 2_000
        while length >= 60, ((try? JSONEncoder().encode(copy))?.count ?? .max) > limit {
            copy.notes = notes.map { note in
                guard note.text.count > length else { return note }
                return WatchPin(id: note.id, title: note.title, text: String(note.text.prefix(length)), date: note.date, cut: true)
            }
            length /= 2
        }
        return copy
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
