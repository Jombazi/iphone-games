import Foundation

enum MarkdownAction {
    case heading(Int), bold, italic, strike, code, quote, link, internalLink, bullet, numbered, checklist
}

struct MarkdownEdit {
    let text: String
    let selection: NSRange
}

struct MarkdownSpan: Equatable {
    enum Style: Equatable { case markup, heading, bold, italic, strike, link, code, shaded, task, indent }
    let style: Style
    let range: NSRange
}

/// All offsets are UTF-16, exactly like UITextView. No source normalization is performed.
enum Markdown {
    static func clamp(_ range: NSRange, length: Int) -> NSRange {
        let start = min(max(0, range.location == NSNotFound ? length : range.location), length)
        return NSRange(location: start, length: min(max(0, range.length), length - start))
    }

    static func apply(_ action: MarkdownAction, to text: String, selection original: NSRange) -> MarkdownEdit {
        let source = text as NSString
        let selection = clamp(original, length: source.length)
        switch action {
        case .bold: return wrap(text, selection, "**", "**")
        case .italic: return wrap(text, selection, "*", "*")
        case .strike: return wrap(text, selection, "~~", "~~")
        case .code: return wrap(text, selection, "`", "`")
        case .internalLink: return wrap(text, selection, "[[", "]]")
        case .link:
            let selected = source.substring(with: selection)
            let replacement = "[\(selected)](url)"
            let result = source.replacingCharacters(in: selection, with: replacement)
            let cursor = selection.length == 0 ? selection.location + 1 : selection.location + 1 + selection.length + 2
            return MarkdownEdit(text: result, selection: NSRange(location: cursor, length: selection.length == 0 ? 0 : 3))
        default: return lines(action, text, selection)
        }
    }

    private static func wrap(_ text: String, _ original: NSRange, _ left: String, _ right: String) -> MarkdownEdit {
        let source = text as NSString
        let a = (left as NSString).length, b = (right as NSString).length
        // Markdown markers do not work across lines or next to spaces.
        if original.length > 0, source.substring(with: original).contains(where: \.isNewline) {
            var output = text, end = NSMaxRange(original)
            var pieces: [NSRange] = []
            source.enumerateSubstrings(in: original, options: [.byLines]) { _, range, _, _ in
                let piece = trimmed(range, in: source)
                if piece.length > 0 { pieces.append(piece) }
            }
            for piece in pieces.reversed() {
                output = (output as NSString).replacingCharacters(in: piece, with: left + source.substring(with: piece) + right)
                end += a + b
            }
            return MarkdownEdit(text: output, selection: NSRange(location: original.location, length: end - original.location))
        }
        let selection = original.length > 0 ? trimmed(original, in: source) : original
        if selection.location >= a, NSMaxRange(selection) + b <= source.length,
           source.substring(with: NSRange(location: selection.location - a, length: a)) == left,
           source.substring(with: NSRange(location: NSMaxRange(selection), length: b)) == right,
           left != "*" || starsBefore(selection.location, in: source) != 2 {
            let span = NSRange(location: selection.location - a, length: a + selection.length + b)
            return MarkdownEdit(text: source.replacingCharacters(in: span, with: source.substring(with: selection)),
                                selection: NSRange(location: span.location, length: selection.length))
        }
        let replacement = left + source.substring(with: selection) + right
        return MarkdownEdit(text: source.replacingCharacters(in: selection, with: replacement),
                            selection: NSRange(location: selection.location + a, length: selection.length))
    }
    private static func trimmed(_ range: NSRange, in source: NSString) -> NSRange {
        func blank(_ i: Int) -> Bool { [9, 10, 13, 32, 160].contains(source.character(at: i)) }
        var start = range.location, end = NSMaxRange(range)
        while start < end, blank(start) { start += 1 }
        while end > start, blank(end - 1) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }
    /// Two stars mean bold, so removing one of them for "italic" would destroy the bold.
    private static func starsBefore(_ offset: Int, in source: NSString) -> Int {
        var count = 0
        while offset - count > 0, source.character(at: offset - count - 1) == 42 { count += 1 }
        return count
    }

    private static func lines(_ action: MarkdownAction, _ text: String, _ selection: NSRange) -> MarkdownEdit {
        let source = text as NSString
        let end = selection.length == 0 ? selection.location : NSMaxRange(selection) - 1
        var starts: [Int] = []
        var position = source.lineRange(for: NSRange(location: selection.location, length: 0)).location
        repeat {
            starts.append(position)
            let line = source.lineRange(for: NSRange(location: position, length: 0))
            let next = NSMaxRange(line)
            // A caret is on one line, even at the end of a text without a final line break.
            if selection.length == 0 || next <= position || next > end { break }
            position = next
        } while position <= source.length
        func prefix(_ index: Int) -> String {
            switch action {
            case .heading(let level): return String(repeating: "#", count: max(1, min(level, 6))) + " "
            case .quote: return "> "
            case .bullet: return "- "
            case .numbered: return "\(index + 1). "
            case .checklist: return "- [ ] "
            default: return ""
            }
        }
        let existing: [NSRange?] = starts.map { start in
            let range = source.lineRange(for: NSRange(location: start, length: 0))
            let line = source.substring(with: range)
            let pattern: String
            switch action {
            case .heading: pattern = "^#{1,6} "
            case .quote: pattern = "^> "
            case .bullet: pattern = "^[-*+] (?!\\[[ xX]\\])"
            case .numbered: pattern = "^[0-9]+[.)] "
            case .checklist: pattern = "^[-*+] \\[[ xX]\\] ?"
            default: pattern = "(?!)"
            }
            let re = try! NSRegularExpression(pattern: pattern)
            guard let match = re.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return nil }
            return NSRange(location: start, length: match.range.length)
        }
        let allMatch: Bool = starts.enumerated().allSatisfy { i, _ in
            guard let r = existing[i] else { return false }
            if case .heading = action { return source.substring(with: r) == prefix(i) }
            return true
        }
        var output = text
        var mappedStart = selection.location, mappedEnd = NSMaxRange(selection)
        // Map selection through each replacement in reverse order.
        for i in starts.indices.reversed() {
            let range = existing[i] ?? NSRange(location: starts[i], length: 0)
            let replacement = allMatch ? "" : prefix(i)
            output = (output as NSString).replacingCharacters(in: range, with: replacement)
            let n = (replacement as NSString).length
            func map(_ offset: Int) -> Int {
                if offset < range.location { return offset }
                if offset <= NSMaxRange(range) { return range.location + n }
                return offset + n - range.length
            }
            mappedStart = map(mappedStart); mappedEnd = map(mappedEnd)
        }
        return MarkdownEdit(text: output, selection: NSRange(location: mappedStart, length: max(0, mappedEnd - mappedStart)))
    }

    private struct Rule {
        let regex: NSRegularExpression
        let exclusive: Bool
        let styles: [(Int, MarkdownSpan.Style)]
        init(_ pattern: String, exclusive: Bool = false, _ styles: [(Int, MarkdownSpan.Style)]) {
            regex = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
            self.exclusive = exclusive; self.styles = styles
        }
    }
    /// The order and the "exclusive" flags follow Drafts' GitHub Markdown grammar: nothing is styled inside an exclusive match.
    private static let rules: [Rule] = [
        // Whole lines
        Rule(#"^(```[^\r\n]*\R)([\s\S]*?)^(```)[ \t]*$"#, exclusive: true, [(1, .markup), (1, .code), (2, .code), (3, .markup), (3, .code)]),
        Rule(#"^(#{1,6}) ([^\r\n]+?)((?: \1)?)$"#, exclusive: true, [(1, .markup), (2, .heading), (3, .markup)]),
        Rule(#"^(?: {4,}|\t+)(?![-*+>] |\d+[.)] )(\S[^\r\n]*)"#, exclusive: true, [(1, .code)]),
        Rule(#"^([*-]{3,})$"#, exclusive: true, [(1, .markup)]),
        Rule(#"^(\h*(?:[-*+]|\d+[.)]) |\h*>[> ]+)"#, [(1, .indent)]),
        Rule(#"^\h*(?:[-*+]|\d+[.)])? ?\[[xX]\] ([^\r\n]*)"#, [(1, .strike)]),
        Rule(#"^\h*([-*+]|\d+[.)]) "#, [(1, .markup)]),
        Rule(#"^(\h*>[> ]+)([^\r\n]*)"#, [(1, .markup), (2, .italic)]),
        // Inside a line
        Rule(#"(?<![\\`])(`)(?!`)(\S[^\r\n]*?)(?<!`)(`)(?![\\`])"#, exclusive: true, [(1, .markup), (1, .code), (2, .code), (2, .shaded), (3, .markup), (3, .code)]),
        Rule(#"(!?\[\[)([^\[\]\r\n]+)(\]\])"#, exclusive: true, [(1, .markup), (2, .link), (2, .italic), (3, .markup)]),
        Rule(#"(!?\[)([^\[\]\r\n]+)(\]\(\S[^)\r\n]*\))"#, exclusive: true, [(1, .markup), (2, .link), (3, .markup)]),
        Rule(#"(?<![\\_\w])(_)(?![\\_])(\S[^\r\n]*?)(?<![\\_\s])(_)(?![\\_\w])"#, [(1, .markup), (2, .italic), (3, .markup)]),
        Rule(#"(?<![\\*])(\*)(?![\\*])(\S[^\r\n]*?)(?<![\\*\s])(\*)(?![\\*])"#, [(1, .markup), (2, .italic), (3, .markup)]),
        Rule(#"(?<![\\*])(\*{3})(?![\s*])([^\r\n]+?)(?<![\\\s*])(\*{3})(?!\*)"#, [(1, .markup), (2, .bold), (2, .italic), (3, .markup)]),
        Rule(#"(?<![\\\w])(__)(?![\s_])([^\r\n]+?)(?<!\s)(__)(?![\\\w*])"#, [(1, .markup), (2, .bold), (3, .markup)]),
        Rule(#"(?<!\\)(\*\*)(?!\s)([^\r\n]+?)(?<!\s)(\*\*)(?!\*)"#, [(1, .markup), (2, .bold), (3, .markup)]),
        Rule(#"(?<!\\)(~~)(\S[^\r\n]*?)(~~)"#, [(1, .markup), (2, .strike), (3, .markup)]),
        Rule(#"(\[)((?![ xX]\])[^\[\]\r\n]+)(\] ?\[[^\[\]\r\n]*\])"#, exclusive: true, [(1, .markup), (2, .link), (3, .markup)]),
        Rule(#"^(\[)([^\[\]\r\n]+)(\]: [^\r\n]*)"#, exclusive: true, [(1, .markup), (2, .link), (3, .markup)]),
        Rule(#"(\[)(\^[^\[\]\r\n]+)(\])"#, exclusive: true, [(1, .markup), (2, .link), (3, .markup)]),
        Rule(#"(?<![\\<])(</?[A-Za-z!][^<>\r\n]{0,299}>)"#, [(1, .markup)]),
        Rule(#"^[ \t]*(?:[-*+] +)?(\[[ xX]\])"#, [(1, .task)])
    ]

    /// Styles to apply in order. The characters themselves always stay visible.
    static func spans(_ text: String) -> [MarkdownSpan] {
        let length = (text as NSString).length
        var found: [MarkdownSpan] = [], taken: [NSRange] = []
        for rule in rules {
            var start: Int? = 0
            while let from = start, from < length {
                start = nil
                rule.regex.enumerateMatches(in: text, options: [.withTransparentBounds, .withoutAnchoringBounds],
                                            range: NSRange(location: from, length: length - from)) { match, _, stop in
                    guard let match else { return }
                    let range = match.range
                    // Formatting may surround an exclusive match, as in **[a](b)**, but not start or end inside it.
                    let clash = taken.first { other in
                        let shared = NSIntersectionRange(other, range).length
                        return shared > 0 && (shared < other.length || other.length == range.length)
                    }
                    if let clash {
                        // Search again from just past the clash.
                        start = range.location >= clash.location ? NSMaxRange(clash) : range.location + 1
                        stop.pointee = true
                        return
                    }
                    for (group, style) in rule.styles where match.range(at: group).length > 0 {
                        found.append(MarkdownSpan(style: style, range: match.range(at: group)))
                    }
                    if rule.exclusive { taken.append(range) }
                }
            }
        }
        return found
    }

    /// Return inside a list or quote: continue it, or end it when the item is empty.
    static func continueList(_ text: String, at offset: Int) -> MarkdownEdit? {
        let source = text as NSString
        guard offset >= 0 && offset <= source.length else { return nil }
        let line = source.lineRange(for: NSRange(location: offset, length: 0))
        let regex = try! NSRegularExpression(pattern: "^([ \\t]*)(?:(?:([-*+>])|([0-9]+)([.)]))[ \\t]+(\\[[ xX]\\][ \\t]?)?|(\\[[ xX]\\][ \\t]?))")
        guard let match = regex.firstMatch(in: text, options: .anchored, range: line), offset >= NSMaxRange(match.range) else { return nil }
        func group(_ i: Int) -> String? { match.range(at: i).location == NSNotFound ? nil : source.substring(with: match.range(at: i)) }
        let rest = NSRange(location: NSMaxRange(match.range), length: NSMaxRange(line) - NSMaxRange(match.range))
        if source.substring(with: rest).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return MarkdownEdit(text: source.replacingCharacters(in: match.range, with: ""), selection: NSRange(location: line.location, length: 0))
        }
        var next = "\n" + (group(1) ?? "")
        if let bullet = group(2) { next += bullet + " " }
        else if let number = group(3), let value = Int(number) { next += "\(value + 1)" + (group(4) ?? ".") + " " }
        if group(5) != nil || group(6) != nil { next += "[ ] " }
        return MarkdownEdit(text: source.replacingCharacters(in: NSRange(location: offset, length: 0), with: next),
                            selection: NSRange(location: offset + (next as NSString).length, length: 0))
    }

    /// Toggle only the marker character, retaining indentation, marker spelling and whitespace.
    static func checklistEdit(_ text: String, at offset: Int) -> MarkdownEdit? {
        let source = text as NSString
        guard offset >= 0 && offset <= source.length else { return nil }
        let line = source.lineRange(for: NSRange(location: offset, length: 0))
        let pattern = "^[ \\t]*(?:[-*+] +)?\\[([ xX])\\]"
        let regex = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        guard let match = regex.firstMatch(in: text, range: line), match.range.location == line.location else { return nil }
        let marker = match.range(at: 1)
        let value = source.substring(with: marker) == " " ? "x" : " "
        return MarkdownEdit(text: source.replacingCharacters(in: marker, with: value), selection: NSRange(location: offset, length: 0))
    }
}
