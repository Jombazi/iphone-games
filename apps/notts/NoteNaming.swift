import Foundation

enum NoteNaming {
    private static func firstLine(_ text: String) -> String? {
        guard let line = text.components(separatedBy: .newlines).first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return nil }
        let value = clean(line)
        return value.isEmpty ? nil : value
    }

    private static func clean(_ line: String) -> String {
        var value = line.trimmingCharacters(in: .whitespacesAndNewlines)
        // Remove structural Markdown prefixes, not the user's stored text.
        let pattern = #"^(?:(?:#{1,6}|>|[-+*]|[0-9]+[.)])(?:\s+|$)|\[[ xX]\]\s*)+"#
        if let range = value.range(of: pattern, options: .regularExpression) {
            value.removeSubrange(range)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func display(_ note: VaultNote) -> String {
        let filename = (note.path as NSString).lastPathComponent
        let stem = (filename as NSString).deletingPathExtension
        guard UUID(uuidString: stem) != nil else { return stem }
        return firstLine(note.text) ?? stem
    }

    /// The text after the title, joined for the one-line preview in the list.
    static func preview(_ note: VaultNote) -> String {
        var lines: [String] = []
        note.text.enumerateLines { line, stop in
            let value = clean(line)
            if !value.isEmpty { lines.append(value) }
            stop = lines.count == 6
        }
        let title = display(note)
        if let first = lines.first, first == title || fileStem(first) == title { lines.removeFirst() }
        return lines.joined(separator: " ")
            .replacingOccurrences(of: #"!?\[\[(?:[^\]|]*\|)?([^\]]*)\]\]"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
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
