import Foundation

enum MarkdownAction {
    case heading(Int), bold, italic, strike, code, quote, link, internalLink, bullet, numbered, checklist
}

struct MarkdownEdit {
    let text: String
    let selection: NSRange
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

    private static func wrap(_ text: String, _ selection: NSRange, _ left: String, _ right: String) -> MarkdownEdit {
        let source = text as NSString
        let a = (left as NSString).length, b = (right as NSString).length
        if selection.location >= a, NSMaxRange(selection) + b <= source.length,
           source.substring(with: NSRange(location: selection.location - a, length: a)) == left,
           source.substring(with: NSRange(location: NSMaxRange(selection), length: b)) == right {
            let span = NSRange(location: selection.location - a, length: a + selection.length + b)
            return MarkdownEdit(text: source.replacingCharacters(in: span, with: source.substring(with: selection)),
                                selection: NSRange(location: span.location, length: selection.length))
        }
        let replacement = left + source.substring(with: selection) + right
        return MarkdownEdit(text: source.replacingCharacters(in: selection, with: replacement),
                            selection: NSRange(location: selection.location + a, length: selection.length))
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
            if next <= position || next > end { break }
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
