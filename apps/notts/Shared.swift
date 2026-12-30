import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Storage shared by the app and its extensions. The group name comes from whichever
/// provisioning profile the app was signed with, so any certificate with an App Group works.
enum SharedGroup {
    static func names(in profile: Data) -> [String] {
        guard let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                from: profile.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    static let container: URL? = {
        #if os(iOS)
        // Prefer the app's own profile, so the app and its extensions pick the same group.
        let bundle = Bundle.main.bundleURL
        var folders = [bundle]
        if bundle.pathExtension == "appex" {
            folders.insert(bundle.deletingLastPathComponent().deletingLastPathComponent(), at: 0)
        }
        for folder in folders {
            guard let profile = try? Data(contentsOf: folder.appendingPathComponent("embedded.mobileprovision")) else { continue }
            for name in names(in: profile) {
                if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: name) { return url }
            }
        }
        #endif
        return nil
    }()
}

/// A note is free text. Lines starting with `- [ ]` or `- [x]` are checklist items.
enum Pin {
    #if NOTTS_WATCH_TEST
    static let scheme = "nottswatchtest"
    #else
    static let scheme = "notts"
    #endif
    static let maxText = 1000   // keeps the Live Activity data under Apple's 4 KB limit
    static let open = "- [ ] ", done = "- [x] "

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// An image sent with a pin: a file already saved in the shared folder, or image bytes.
    enum Attachment: Equatable { case file(String), data(Data) }

    enum Action: Equatable { case compose, save(String, image: Attachment?), pin(String, image: Attachment?), unpin(source: String?), go(URL), show(String) }

    /// Where tapping a Live Activity goes: the source note if it has one, else the pin in LivePin.
    static func tapURL(source: String?, id: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme
        if let source, !source.isEmpty {
            parts.host = "go"
            parts.queryItems = [URLQueryItem(name: "url", value: source)]
        } else {
            parts.host = "show"
            parts.queryItems = [URLQueryItem(name: "id", value: id)]
        }
        return parts.url
    }

    /// Parses `livepin://new`, `pin?text=…[&image=…|&img=…]&x-success=…`, `unpin[?source=…]`, `go?url=…` and `show?id=…`.
    static func link(_ url: URL) -> (action: Action, back: URL?)? {
        guard url.scheme == scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let query = parts.queryItems ?? []
        let back = query.first { $0.name == "x-success" }?.value.flatMap(URL.init(string:))
        switch url.host {
        case "new":
            return (.compose, nil)
        case "save", "pin":   // `save` (share sheet) only makes a note; `image=<saved file>` or `img=<base64>`
            let text = query.first(where: { $0.name == "text" })?.value ?? ""
            var image: Attachment?
            if let name = query.first(where: { $0.name == "image" })?.value, PinImage.validName(name) {
                image = .file(name)
            } else if let base64 = query.first(where: { $0.name == "img" })?.value,
                      let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters), !data.isEmpty {
                image = .data(data)
            }
            guard image != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (url.host == "save" ? .save(text, image: image) : .pin(text, image: image), back)
        case "unpin":   // with `source`, only the pin from that note; otherwise all pins
            let source = query.first(where: { $0.name == "source" })?.value
            return (.unpin(source: source?.isEmpty == false ? source : nil), back)
        case "go":   // tapping a Live Activity pinned from another app (e.g. an Obsidian note)
            guard let target = query.first(where: { $0.name == "url" })?.value.flatMap(URL.init(string:)),
                  target.scheme != scheme else { return nil }
            return (.go(target), nil)
        case "show": // tapping a Live Activity pinned in LivePin
            guard let id = query.first(where: { $0.name == "id" })?.value else { return nil }
            return (.show(id), nil)
        default:
            return nil
        }
    }

    /// A checklist item: `- [ ] text`, `- [x] text`, `* [X] text` or `[ ] text`.
    static func item(_ line: String) -> (done: Bool, text: String)? {
        var rest = Substring(line).drop(while: { $0 == " " || $0 == "\t" })
        if let first = rest.first, "-*+".contains(first) {
            let after = rest.dropFirst()
            guard after.first == " " else { return nil }
            rest = after.drop(while: { $0 == " " })
        }
        guard rest.count >= 3, rest.first == "[", rest.dropFirst(2).first == "]" else { return nil }
        let mark = rest.dropFirst().first!
        guard mark == " " || mark == "x" || mark == "X" else { return nil }
        var text = rest.dropFirst(3)
        if text.first == " " { text = text.dropFirst() }
        return (mark != " ", String(text))
    }

    /// Trimmed, clipped note text with checklist items in one form.
    static func clean(_ note: String) -> String {
        let lines = note.components(separatedBy: .newlines).map { line -> String in
            if let item = item(line) { return (item.done ? done : open) + item.text }
            return line.trimmingCharacters(in: .whitespaces) == "" ? "" : line
        }
        return clip(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), maxText)
    }

    /// Joins the title of notes saved before titles were dropped with their text.
    static func join(_ title: String?, _ body: String) -> String {
        guard let title, !title.isEmpty else { return body }
        return body.isEmpty ? title : title + "\n" + body
    }

    /// Ticks or unticks the checklist item on line `line` (flips it, or sets `to`); nil if that line isn't an item.
    static func toggle(_ text: String, line: Int, to state: Bool? = nil) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line), let item = item(lines[line]) else { return nil }
        lines[line] = ((state ?? !item.done) ? done : open) + item.text
        return lines.joined(separator: "\n")
    }

    /// Puts a box ticked on the Lock Screen into the note itself; nil if the item is no longer there.
    /// The card leaves out blank lines at the top, and the same words can be on several lines,
    /// so the tick goes to the matching line nearest to where it was on the card.
    static func apply(_ tick: PinTick, to text: String, words: (String) -> String = { $0 }) -> String? {
        var lines = text.components(separatedBy: "\n")
        let wanted = tick.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = tick.line + lines.prefix { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        let matches = lines.indices.filter { index in
            guard let raw = item(lines[index])?.text else { return false }
            let value = words(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            return value == wanted || (wanted.hasSuffix("…") && value.hasPrefix(wanted.dropLast()))
        }
        guard let index = matches.min(by: { abs($0 - expected) < abs($1 - expected) }),
              let bracket = lines[index].firstIndex(of: "[") else { return nil }
        let mark = lines[index].index(after: bracket)
        if item(lines[index])?.done != tick.done { lines[index].replaceSubrange(mark...mark, with: tick.done ? "x" : " ") }
        return lines.joined(separator: "\n")
    }

    enum Line: Equatable { case text(String), item(String, done: Bool), gap }

    /// A display line and its index in the note text.
    struct Row: Equatable { let index: Int; let line: Line }

    static func lines(_ text: String) -> [Row] {
        text.components(separatedBy: "\n").enumerated().map { index, raw in
            if let item = item(raw) { return Row(index: index, line: .item(item.text, done: item.done)) }
            return Row(index: index, line: raw.trimmingCharacters(in: .whitespaces).isEmpty ? .gap : .text(raw))
        }
    }

    /// Whether a line reads from the right, as Arabic and Hebrew do. Its first letter decides; nil without letters.
    static func readsFromRight(_ line: String) -> Bool? {
        let text = item(line)?.text ?? line   // the x of a ticked box is no letter of the line
        guard let letter = text.unicodeScalars.first(where: { $0.properties.isAlphabetic }) else { return nil }
        return [0x590...0x8FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF].contains { $0.contains(letter.value) }
    }
    /// The rows that read from the right. A row without letters follows the one above.
    static func rowsFromRight(_ rows: [Row]) -> Set<Int> {
        var found = Set<Int>(), right = false
        for row in rows {
            switch row.line {
            case .text(let value), .item(let value, _): right = readsFromRight(value) ?? right
            case .gap: break
            }
            if right { found.insert(row.index) }
        }
        return found
    }

    /// One-line name for a note (accessibility labels and the compact Dynamic Island).
    static func label(_ text: String) -> String {
        for row in lines(text) {
            switch row.line {
            case .text(let value), .item(let value, _):
                let trimmed = value.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { return clip(trimmed, 40) }
            case .gap: continue
            }
        }
        return "Photo"
    }
}

/// A box ticked on the Lock Screen, kept until it is in the note.
struct PinTick: Codable, Identifiable {
    let id: UUID
    let noteID: String
    let line: Int
    let text: String
    let done: Bool
}

struct PinContent: Codable, Hashable {
    var body: String
    var size: Int?
    var centered: Bool?
    var theme: Int?
    var title: String?  // Older activities keep their original title in the attributes.
}

struct Pinned: Codable, Identifiable, Equatable {
    let id: String
    var title: String   // always empty for new notes; older notes are merged on load
    var body: String
    let image: String?
    let source: String?

    var merged: Pinned {
        var note = self
        note.body = Pin.join(title, body)
        note.title = ""
        return note
    }
}

struct PinLibrary: Codable {
    var notes: [Pinned] = []
    private var importedIDs: Set<String> = []

    static func load(from url: URL) throws -> Self {
        do {
            var library = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
            library.notes = library.notes.map(\.merged)
            return library
        }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Self() }
    }

    /// Ticks or unticks one checklist line; returns the new text.
    mutating func toggle(id: String, line: Int, to state: Bool? = nil) -> String? {
        guard let index = notes.firstIndex(where: { $0.id == id }),
              let text = Pin.toggle(notes[index].body, line: line, to: state) else { return nil }
        notes[index].body = text
        return text
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    mutating func importLegacy(_ candidates: [Pinned]) -> Bool {
        var added: [Pinned] = []
        for note in candidates where importedIDs.insert(note.id).inserted {
            added.append(note.merged)
        }
        notes += added
        return !added.isEmpty
    }
}

/// Pin images: small JPEG thumbnails in the folder shared by the app and its extensions.
enum PinImage {
    /// Pixel size of the longest side; the card shows images at about 72 points.
    static let maxPixels = 240
    static let keepFresh: TimeInterval = 600   // never prune files newer than this (a share in progress)

    /// Downscaled JPEG of any image data (HEIC, PNG, JPEG…), or nil if it isn't an image.
    static func thumbnail(_ data: Data, maxPixels: Int = maxPixels) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let output = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// Only names LivePin creates, so a link can't point outside the folder.
    static func validName(_ name: String) -> Bool {
        name.range(of: "^[A-Za-z0-9-]{1,64}\\.jpg$", options: .regularExpression) != nil
    }

    static var directory: URL {
        let manager = FileManager.default
        let base = SharedGroup.container
            ?? manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("PinImages", isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func url(_ name: String) -> URL? {
        validName(name) ? directory.appendingPathComponent(name) : nil
    }

    /// Saves a thumbnail of `data`; returns its file name.
    static func save(_ data: Data) -> String? {
        guard let jpeg = thumbnail(data) else { return nil }
        let name = UUID().uuidString + ".jpg"
        guard let url = url(name), (try? jpeg.write(to: url, options: .atomic)) != nil else { return nil }
        return name
    }

    static func delete(_ name: String?) {
        if let name, let url = url(name) { try? FileManager.default.removeItem(at: url) }
    }

    /// Deletes images no pin uses any more.
    static func prune(keeping names: Set<String>, now: Date = Date()) {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where !names.contains(file.lastPathComponent) {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(modified) > keepFresh { try? manager.removeItem(at: file) }
        }
    }
}

/// Lock Screen text size presets: the largest size used; longer notes shrink to fit.
enum CardSize: Int, CaseIterable {
    case small, medium, large, extraLarge

    static let standard = CardSize.medium

    var name: String { ["Small", "Medium", "Large", "Extra large"][rawValue] }
    var points: Double { [15, 18, 21, 24][rawValue] }

    /// Text area height on the Lock Screen (Apple caps the card at 160 pt).
    static let maxTextHeight = 128.0
    /// Shrink steps tried in order until the whole note fits.
    static let scales: [Double] = [1, 0.9, 0.8, 0.7, 0.6, 0.5, 0.42]

    init(stored: Int?) { self = stored.flatMap(CardSize.init(rawValue:)) ?? .standard }
}

/// Card colour themes: one colour or a two-stop gradient (RGB). `darkText` themes use near-black text.
/// Raw values are stored, so new themes only go at the end.
enum CardTheme: Int, CaseIterable {
    case midnight, amber, ocean, forest, berry, violet
    case paper, sage, lavender, sky, rose, graphite
    case aurora, dusk, sunset, lagoon, peach, mint
    // Keep the original raw values for saved themes and running activities.
    case darkObsidian, darkViolet, darkNebula, darkIndigo, darkAbyss, darkPlum, darkOrchid, darkNavy
    case darkAurora, darkPine, darkRosewood, darkWine, darkForest, darkSlate, darkEmber, darkTeal

    static var darkPalette: [Self] { Array(allCases.dropFirst(Self.darkObsidian.rawValue)) }

    static func choices(for stored: Int) -> [Self] {
        let current = Self(stored: stored)
        return darkPalette.contains(current) ? darkPalette : darkPalette + [current]
    }

    var name: String {
        ["Midnight", "Amber", "Ocean", "Forest", "Berry", "Violet",
         "Paper", "Sage", "Lavender", "Sky", "Rose", "Graphite",
         "Aurora", "Dusk", "Sunset", "Lagoon", "Peach", "Mint",
         "Obsidian", "Violet", "Nebula", "Indigo", "Abyss", "Plum", "Orchid", "Navy", "Aurora", "Pine", "Rosewood", "Wine", "Forest", "Slate", "Ember", "Teal"][rawValue]
    }
    var stops: [(Double, Double, Double)] {
        if rawValue >= Self.darkObsidian.rawValue {
            let swatches: [[Int]] = [
                [0x0e0e12], [0x5b3bc4], [0x1a1033, 0x5a33b8], [0x2b2f7a],
                [0x05070f, 0x1b3d73], [0x4a1f4f], [0x2a0f3a, 0x8a3ab8], [0x10233d],
                [0x0b2a2f, 0x3a2a80], [0x12372e], [0x1f0a14, 0x7a2448], [0x4c1424],
                [0x07140f, 0x235a44], [0x2a2f3a], [0x140806, 0x6a2a14], [0x0f3b40],
            ]
            return swatches[rawValue - Self.darkObsidian.rawValue].map { hex in
                (Double((hex >> 16) & 255) / 255, Double((hex >> 8) & 255) / 255, Double(hex & 255) / 255)
            }
        }
        return [[(0.08, 0.09, 0.14)], [(1.0, 0.66, 0.16)], [(0.10, 0.30, 0.78)],
         [(0.09, 0.45, 0.29)], [(0.68, 0.14, 0.31)], [(0.36, 0.23, 0.77)],
         [(0.98, 0.95, 0.86)], [(0.72, 0.80, 0.62)], [(0.80, 0.76, 0.93)],
         [(0.70, 0.84, 0.96)], [(0.98, 0.80, 0.82)], [(0.22, 0.23, 0.25)],
         [(0.05, 0.35, 0.45), (0.30, 0.15, 0.55)], [(0.15, 0.12, 0.35), (0.55, 0.15, 0.40)],
         [(0.78, 0.25, 0.15), (0.50, 0.10, 0.35)], [(0.02, 0.40, 0.45), (0.05, 0.20, 0.45)],
         [(1.0, 0.80, 0.62), (0.98, 0.68, 0.70)], [(0.70, 0.93, 0.82), (0.55, 0.80, 0.90)]][rawValue]
    }
    var background: (Double, Double, Double) { stops[0] }
    var darkText: Bool { [.amber, .paper, .sage, .lavender, .sky, .rose, .peach, .mint].contains(self) }

    init(stored: Int?) { self = stored.flatMap(CardTheme.init(rawValue:)) ?? .midnight }

    /// Lowest WCAG contrast between the text colour and any gradient stop.
    var contrast: Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let fg = darkText ? 0.0 : 1.0
        return stops.map { r, g, b in
            let bg = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
            return (max(bg, fg) + 0.05) / (min(bg, fg) + 0.05)
        }.min()!
    }
}

#if os(iOS)
import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import Darwin

/// Shared by the app and the widget extension; the type name must match in both.
struct PinAttributes: ActivityAttributes {
    typealias ContentState = PinContent
    var title: String   // empty for new pins; older pins kept their first line here
    var pinnedAt: Date?
    /// Link back to where the note came from (an Obsidian note), opened when the card is tapped.
    var source: String?
    /// File name in `PinImage.directory`.
    var image: String?
    var noteID: String?
}

/// A process-shared lock protects the durable journal and pin library.
enum PinJournal {
    static let folder = (SharedGroup.container ?? URL.applicationSupportDirectory).appendingPathComponent("NottsPins", isDirectory: true)
    static let file = folder.appendingPathComponent("ticks.json")
    static let library = folder.appendingPathComponent("pins.json")

    static func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
    static func read() throws -> [PinTick] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([PinTick].self, from: Data(contentsOf: file))
    }
    static func write(_ ticks: [PinTick]) throws {
        try JSONEncoder().encode(ticks).write(to: file, options: .atomic)
    }
}

/// Saved pins and checklist journal; the vault remains the source of truth.
enum PinStore {
    static let url = PinJournal.library
    static let changed = Notification.Name("LivePinNotesChanged")
    /// Set by the app: carries waiting ticks into the notes. The intent runs in the app, so this happens while the phone is locked.
    @MainActor static var carry: (() async -> Void)?

    /// Ticks a checklist item in the saved note and on its Live Activities.
    @MainActor
    static func toggle(id: String, line: Int, to state: Bool? = nil, expected: String? = nil) async throws {
        let cards = Activity<PinAttributes>.activities.filter { ($0.attributes.noteID ?? $0.id) == id }
        let text: String? = try PinJournal.locked {
            var library = try PinLibrary.load(from: url)
            if !library.notes.contains(where: { $0.id == id }), let card = cards.first { library.notes.append(Pinned(card)) }
            guard let index = library.notes.firstIndex(where: { $0.id == id }) else { return nil }
            var shown: (text: String, done: Bool)?
            let rows = Pin.lines(library.notes[index].body)
            if rows.indices.contains(line), case let .item(value, done) = rows[line].line { shown = (value, done) }
            guard let value = expected.flatMap({ $0.isEmpty ? nil : $0 }) ?? shown?.text else { return nil }
            let tick = PinTick(id: UUID(), noteID: id, line: line, text: value, done: state ?? !(shown?.done ?? false))
            guard let updated = Pin.apply(tick, to: library.notes[index].body) else { return nil }
            var pending = try PinJournal.read()
            pending.append(tick)
            try PinJournal.write(pending)
            library.notes[index].body = updated
            try library.save(to: url)
            return updated
        }
        guard let text else { return }
        for activity in cards {
            var state = activity.content.state
            state.title = ""
            state.body = text
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
        await carry?()
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

extension Pinned {
    /// The pin as the Lock Screen shows it.
    init(_ activity: Activity<PinAttributes>) {
        let state = activity.content.state
        self.init(id: activity.attributes.noteID ?? activity.id, title: "",
                  body: Pin.join(state.title ?? activity.attributes.title, state.body),
                  image: activity.attributes.image, source: activity.attributes.source)
    }
}

/// Tapping a checkbox on the Lock Screen or in the Dynamic Island, without unlocking.
/// The toggle supplies the intended state with the note and line, as with Apple's widget toggle example.
struct ToggleItemIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Tick item"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Note") var note: String
    @Parameter(title: "Line") var line: Int
    @Parameter(title: "Done") var done: Bool
    @Parameter(title: "Item") var itemText: String

    init() {}
    init(note: String, line: Int, done: Bool, itemText: String = "") {
        self.note = note
        self.line = line
        self.done = done
        self.itemText = itemText
    }

    func perform() async throws -> some IntentResult {
        try await PinStore.toggle(id: note, line: line, to: done, expected: itemText)
        return .result()
    }
}

/// A checklist row: box and text, dimmed when ticked. As a toggle style the whole row is the tap target
/// and the system shows the new state immediately.
struct CheckRow: ToggleStyle {
    let points: Double
    let ink: Color
    let accent: Color

    func box(_ done: Bool) -> some View {
        Image(systemName: done ? "checkmark.square.fill" : "square")
            .font(.system(size: points * 1.05, weight: .semibold))
            .foregroundColor(done ? accent : ink.opacity(0.8))
    }

    func row<Label: View>(_ done: Bool, _ label: Label) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: points * 0.4) {
            box(done)
            label.strikethrough(done).opacity(done ? 0.55 : 1)
        }
        .contentShape(Rectangle())
    }

    func makeBody(configuration: Configuration) -> some View {
        row(configuration.isOn, configuration.label)
    }
}

extension PinImage {
    static func load(_ name: String?) -> UIImage? {
        name.flatMap(url).flatMap { UIImage(contentsOfFile: $0.path) }
    }
}

extension CardTheme {
    func rgb(_ stop: (Double, Double, Double)) -> Color { Color(red: stop.0, green: stop.1, blue: stop.2) }
    var color: Color { rgb(stops[0]) }
    var fill: LinearGradient {
        LinearGradient(colors: stops.map(rgb), startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var ink: Color { darkText ? Color(red: 0.07, green: 0.06, blue: 0.05) : .white }
    var pin: Color { self == .midnight ? Color(red: 1.0, green: 0.62, blue: 0.1) : ink.opacity(0.85) }
}

/// What a checkbox does when tapped.
enum Tick {
    case none                     // previews
    case intent(String)           // Lock Screen and Dynamic Island: ToggleItemIntent for this note
    case action((Int) -> Void)    // inside the app
}

/// Note lines with checkboxes, at one text size.
struct NoteLines: View {
    let text: String
    let points: Double
    var centered = false
    var ink: Color = .white
    var accent: Color = .white
    var tick: Tick = .none
    var limit: Int? = nil

    var body: some View {
        let all = Pin.lines(text)
        let shown = limit.map { Array(all.prefix($0)) } ?? all
        let fromRight = Pin.rowsFromRight(shown)
        VStack(alignment: centered ? .center : .leading, spacing: points * 0.22) {
            ForEach(shown, id: \.index) { entry in
                Group {
                    switch entry.line {
                    case .gap:
                        Color.clear.frame(height: points * 0.4)
                    case .text(let value):
                        Text(value).font(.system(size: points, weight: .semibold))
                    case .item(let value, let done):
                        item(Text(value).font(.system(size: points, weight: .semibold)), value: value, done: done, line: entry.index)
                    }
                }
                .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
                // Moves the box to the right as well.
                .environment(\.layoutDirection, fromRight.contains(entry.index) ? .rightToLeft : .leftToRight)
            }
        }
        .multilineTextAlignment(centered ? .center : .leading)
        .foregroundColor(ink)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder func item(_ label: Text, value: String, done: Bool, line: Int) -> some View {
        let style = CheckRow(points: points, ink: ink, accent: accent)
        switch tick {
        case .none:
            style.row(done, label)
        case .intent(let id):
            Toggle(isOn: done, intent: ToggleItemIntent(note: id, line: line, done: !done, itemText: value)) { label }
                .toggleStyle(style)
                .accessibilityLabel(done ? "Untick" : "Tick")
        case .action(let run):   // in the app only the box ticks; the row opens the editor
            HStack(alignment: .firstTextBaseline, spacing: points * 0.4) {
                Button { run(line) } label: {
                    style.box(done).padding(12).contentShape(Rectangle()).padding(-12)   // 44 pt target
                }
                .buttonStyle(.plain)
                .accessibilityLabel(done ? "Untick" : "Tick")
                label.strikethrough(done).opacity(done ? 0.55 : 1)
            }
        }
    }
}

/// The whole note at the largest size that fits `maxHeight`; never cut off.
struct FittedNote: View {
    let text: String
    let points: Double
    let maxHeight: Double
    var centered = false
    var ink: Color = .white
    var accent: Color = .white
    var tick: Tick = .none

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(CardSize.scales, id: \.self) { scale in
                NoteLines(text: text, points: points * scale, centered: centered, ink: ink, accent: accent, tick: tick)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: centered ? .center : .leading)
    }
}

/// The ribbon from the app icon.
struct Ribbon: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: rect.origin)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.32))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
    static func fill(onLight: Bool = false) -> LinearGradient {
        LinearGradient(colors: onLight ? [Color(red: 0.46, green: 0.23, blue: 0.74), Color(red: 0.33, green: 0.14, blue: 0.57)]
                                       : [Color(red: 0.84, green: 0.69, blue: 0.99), Color(red: 0.66, green: 0.46, blue: 0.89)],
                       startPoint: .top, endPoint: .bottom)
    }
}

/// The Lock Screen card, also used for the preview in Settings.
/// The ribbon hangs in a fixed spot on the left, outside the text, so centred text stays centred.
struct PinCard: View {
    let text: String
    let size: CardSize
    let centered: Bool
    let theme: CardTheme
    var image: UIImage? = nil
    var tick: Tick = .none

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            FittedNote(text: text, points: size.points, maxHeight: CardSize.maxTextHeight, centered: centered,
                       ink: theme.ink, accent: theme.pin, tick: tick)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 14)
        .padding(.leading, 34)
        .padding(.trailing, image != nil ? 14 : (centered ? 34 : 16))
        .overlay(alignment: .topLeading) {
            Ribbon().fill(Ribbon.fill(onLight: theme.darkText))
                .frame(width: 12, height: 30)
                .padding(.leading, 15)
                .accessibilityHidden(true)
        }
        .background(theme.fill)
        .dynamicTypeSize(.large)   // the setting controls size, not the system text size
    }
}

/// Expanded Dynamic Island: the whole note, shrunk to fit.
struct IslandNote: View {
    let text: String
    let tick: Tick

    var body: some View {
        FittedNote(text: text, points: 17, maxHeight: 112, ink: .white,
                   accent: Color(red: 1.0, green: 0.62, blue: 0.1), tick: tick)
            .padding(.horizontal, 6)
            .dynamicTypeSize(.large)
    }
}

/// Apple Watch Smart Stack (and CarPlay) layout.
struct PinWatchCard: View {
    let text: String
    let theme: CardTheme
    var image: UIImage? = nil
    var tick: Tick = .none

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            FittedNote(text: text, points: 15, maxHeight: .infinity, ink: theme.ink, accent: theme.pin, tick: tick)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
        .background(theme.fill)
        .dynamicTypeSize(.large)
    }
}
#endif
