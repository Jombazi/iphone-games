import Foundation

enum NoteNaming {
    private static func firstLine(_ text: String) -> String? {
        guard let line = text.components(separatedBy: .newlines).first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return nil }
        var value = line.trimmingCharacters(in: .whitespacesAndNewlines)
        // Remove structural Markdown prefixes, not the user's stored text.
        let pattern = #"^(?:(?:#{1,6}|>|[-+*]|[0-9]+[.)])(?:\s+|$)|\[[ xX]\]\s*)+"#
        if let range = value.range(of: pattern, options: .regularExpression) {
            value.removeSubrange(range)
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func display(_ note: VaultNote) -> String {
        let filename = (note.path as NSString).lastPathComponent
        let stem = (filename as NSString).deletingPathExtension
        guard UUID(uuidString: stem) != nil else { return stem }
        return firstLine(note.text) ?? stem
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
