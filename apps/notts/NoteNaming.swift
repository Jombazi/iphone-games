import Foundation

enum NoteNaming {
    /// A line's words, without anything Markdown. `file` when they are only the names of files, `picture` when only of pictures.
    private struct Line { let text: String, file: Bool, picture: Bool }
    private static let pictures: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "svg", "bmp", "tif", "tiff"]
    private static func read(_ line: String) -> Line {
        let cells = RichText.line(Array(line.utf16.prefix(400))), text = RichText.words(cells)
        let files = cells.filter { RichText.kind($0) == .embed }
        guard !files.isEmpty else { return Line(text: text, file: false, picture: false) }
        let file = RichText.words(cells.filter { RichText.kind($0) != .embed }).isEmpty
        let picture = file && files.allSatisfy { cell in
            pictures.contains((RichText.embed(cell.raw ?? "").name as NSString).pathExtension.lowercased())
        }
        return Line(text: text, file: file, picture: picture)
    }

    /// The first lines that have words in them. With `title`, no further than the line that is the title.
    private static func lines(_ text: String, title: Bool = false) -> [Line] {
        var found: [Line] = [], length = 0
        text.enumerateLines { line, stop in
            guard !line.hasPrefix("```"), !line.hasPrefix("~~~") else { return }
            let value = read(line)
            guard !value.text.isEmpty else { return }
            found.append(value)
            length += value.text.count
            stop = found.count == 12 || length > 400 || (title && !value.file)
        }
        return found
    }
    /// A picture above the words is not the title, unless there is nothing else.
    private static func title(_ found: [Line]) -> Int? { found.firstIndex { !$0.file } ?? found.indices.first }

    static func firstLine(_ text: String) -> String? {
        let found = lines(text, title: true)
        return title(found).map { found[$0].text }
    }

    /// What the list shows for a note.
    struct Summary: Equatable { let title: String, preview: String }
    static func summary(_ note: VaultNote) -> Summary {
        let frame = NoteFrame(note)
        var found = lines(frame.body(note.text)), name = frame.name
        if name == nil, let i = title(found) { name = found.remove(at: i).text }
        return Summary(title: name ?? NoteFrame.fileName(note) ?? "New note",
                       preview: found.filter { !$0.picture }.map(\.text).joined(separator: " "))
    }
    static func display(_ note: VaultNote) -> String { summary(note).title }

    /// Text without Markdown for a Lock Screen card, which draws only checkboxes itself. Pictures are shown apart.
    static func plain(_ line: String) -> String { RichText.plain(RichText.line(Array(line.utf16))) }
    static func card(_ note: VaultNote) -> String {
        let frame = NoteFrame(note)
        var out: [String] = []
        for line in frame.shown(note.text).components(separatedBy: "\n") {
            if let box = line.range(of: "^[ \\t]*(?:[-*+] +)?\\[[ xX]\\] ?", options: .regularExpression) {
                let done = line[box].contains { $0 == "x" || $0 == "X" }
                out.append((done ? "- [x] " : "- [ ] ") + plain(String(line[box.upperBound...])))
                continue
            }
            let cells = RichText.line(Array(line.utf16)), solid = cells.filter { $0.unit != 32 && $0.unit != 13 }
            if !solid.isEmpty, solid.allSatisfy({ RichText.kind($0) == .embed }) { continue }
            out.append(RichText.plain(cells))
        }
        return out.joined(separator: "\n")
    }

    /// Time today, weekday this week, then the date.
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if (1..<7).contains(days) { return date.formatted(.dateTime.weekday(.abbreviated)) }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return date.formatted(.dateTime.day().month(.abbreviated)) }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    static func fileStem(_ text: String) -> String? {
        guard let line = firstLine(text) else { return nil }
        let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        let filtered = String(String.UnicodeScalarView(line.unicodeScalars.filter { !forbidden.contains($0) }))
        let words = filtered.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        var result = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !result.isEmpty else { return nil }
        let device = result.components(separatedBy: ".").first!.uppercased()
        let reserved = ["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] }
        if reserved.contains(device) { result = "_" + result }
        // Leave room for the extension and a collision suffix on common filesystems.
        while result.utf8.count > 200 { result.removeLast() }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return result.isEmpty ? nil : result
    }

    /// "" is the top of the vault.
    static func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    static func folderName(_ folder: String) -> String { folder.isEmpty ? "Notes" : folder }
    static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    /// The new path of a file or folder after `from` became `to`. Nil when it was deleted.
    static func following(_ path: String, from: String, to: String?) -> String? {
        guard path == from || path.hasPrefix(from + "/") else { return path }
        return to.map { $0 + path.dropFirst(from.count) }
    }
    /// Names that work on Windows too.
    static func isFolderName(_ name: String) -> Bool {
        let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        return !name.isEmpty && name.utf8.count <= 200 && !name.hasPrefix(".") && !name.hasSuffix(".") && name.rangeOfCharacter(from: forbidden) == nil
    }

    /// The note a link like [[Folder/Name#Part|text]] leads to.
    static func linked(_ reference: String, in notes: [VaultNote]) -> VaultNote? {
        var target = reference.components(separatedBy: "|")[0].components(separatedBy: "#")[0]
        target = (target.removingPercentEncoding ?? target).trimmingCharacters(in: .whitespaces)
        if target.lowercased().hasSuffix(".md") { target.removeLast(3) }
        guard !target.isEmpty else { return nil }
        let key = pathKey(target + ".md")
        return notes.first { pathKey($0.path) == key } ?? notes.first { pathKey($0.path).hasSuffix("/" + key) }
    }

    static func pathKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func availablePath(stem: String, occupied: [String]) -> String {
        let keys = Set(occupied.map(pathKey))
        var number = 1
        while true {
            let suffix = number == 1 ? "" : " (\(number))"
            let candidate = stem + suffix + ".md"
            if !keys.contains(pathKey(candidate)) { return candidate }
            number += 1
        }
    }
}

/// The difference between a note's file and what the editor shows. The first line on screen is always the title.
/// Notes made elsewhere often have their title only as the file name. It then stands in as the first line,
/// and stays out of the file for as long as it is the same as the file name.
struct NoteFrame: Equatable {
    /// The properties block at the top of the file. Kept, never shown.
    private(set) var hidden = ""
    var name: String?

    init() { }
    init(_ note: VaultNote) {
        hidden = Self.properties(note.text)
        guard note.titled != true, let name = Self.fileName(note) else { return }
        if let stem = NoteNaming.fileStem(body(note.text)) {
            let title = NoteNaming.pathKey(stem), file = NoteNaming.pathKey(name)
            // "Name (2)" is what a second note called "Name" is saved as.
            let copy = file.hasPrefix(title + " (") && file.hasSuffix(")") && file.dropFirst(title.count + 2).dropLast().allSatisfy(\.isNumber)
            // Long first lines are cut off in the file name; otherwise "Car" is not the title "Carpet".
            let next = title.dropFirst(file.count).first, whole = next.map { !$0.isLetter && !$0.isNumber } ?? true
            if copy || (title.hasPrefix(file) && (whole || file.utf8.count > 180)) { return }
        }
        self.name = name
    }

    /// Nil for names that are only an ID.
    static func fileName(_ note: VaultNote) -> String? {
        let stem = ((note.path as NSString).lastPathComponent as NSString).deletingPathExtension
        let isID = UUID(uuidString: stem) != nil || (stem.utf8.count == 32 && stem.allSatisfy(\.isHexDigit))
        return isID ? nil : stem
    }

    func body(_ text: String) -> String {
        let hidden = isClosed && text.hasPrefix(self.hidden) ? self.hidden : Self.properties(text)
        return String(text.dropFirst(hidden.count))
    }
    /// False when the file ends right after its properties, without a line break.
    private var isClosed: Bool { hidden.last.map(Self.isBreak) ?? true }
    private func joined(_ rest: String) -> String { hidden + (isClosed || rest.isEmpty ? "" : "\n") + rest }
    func shown(_ text: String) -> String {
        let body = body(text)
        guard let name else { return body }
        return body.isEmpty ? name : name + "\n" + body
    }
    /// The file's text for what is on screen. `named` is false once the first line is no longer the file name.
    func file(_ shown: String) -> (text: String, named: Bool) {
        guard let name else { return (joined(shown), false) }
        let end = shown.firstIndex(where: Self.isBreak) ?? shown.endIndex
        guard shown[..<end] == name else { return (joined(shown), false) }
        return (joined(end == shown.endIndex ? "" : String(shown[shown.index(after: end)...])), true)
    }

    private static func isBreak(_ character: Character) -> Bool { character == "\n" || character == "\r\n" }
    /// A block like Obsidian's: "---", lines of "key: value", "---", and one empty line below it.
    private static func properties(_ text: String) -> String {
        guard text.hasPrefix("---") else { return "" }
        var at = text.startIndex, number = 0
        func next() -> String {
            let end = text[at...].firstIndex(where: isBreak) ?? text.endIndex
            defer { at = end == text.endIndex ? end : text.index(after: end) }
            return String(text[at..<end])
        }
        while at < text.endIndex {
            let line = next(), solid = line.trimmingCharacters(in: .whitespaces)
            number += 1
            if number == 1 { if solid != "---" { return "" }; continue }
            if solid == "---" || solid == "..." {
                guard number > 2 else { return "" }
                let end = at
                if at < text.endIndex, !next().trimmingCharacters(in: .whitespaces).isEmpty { at = end }
                return String(text[..<at])
            }
            let inside = solid.isEmpty || line.hasPrefix(" ") || line.hasPrefix("\t") || line.hasPrefix("- ") || line.hasPrefix("#")
            let key = line.range(of: "^[^\\s:][^:]{0,60}:(\\s|$)", options: .regularExpression) != nil
            guard key || (inside && number > 2) else { return "" }
        }
        return ""
    }
}
