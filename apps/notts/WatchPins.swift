import Foundation

struct WatchPin: Codable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let text: String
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
    case list, note(UUID)
    static let scheme = "nottswatch"

    init?(url: URL) {
        guard url.scheme == Self.scheme else { return nil }
        switch url.host {
        case "pins": self = .list
        case "note":
            guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value,
                  let id = UUID(uuidString: value) else { return nil }
            self = .note(id)
        default: return nil
        }
    }

    var url: URL {
        switch self {
        case .list: return URL(string: "\(Self.scheme)://pins")!
        case .note(let id): return URL(string: "\(Self.scheme)://note?id=\(id.uuidString)")!
        }
    }
}
