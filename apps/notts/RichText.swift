import Foundation

extension NSAttributedString.Key {
    /// Formatting around a character, outermost first: "**", "~~", "`", "[address" for a link, "[[Note" for a note link.
    static let nottsMarks = NSAttributedString.Key("NottsMarks")
    /// The Markdown a character stands for, when that isn't the character itself.
    static let nottsRaw = NSAttributedString.Key("NottsRaw")
    static let nottsBlock = NSAttributedString.Key("NottsBlock")
}

/// What the editor shows for a note's Markdown, and the way back. The file always stays Markdown.
/// A line that would not come back exactly as it was is shown as plain text instead, so opening a note never changes it.
/// All offsets are UTF-16, exactly like UITextView.
enum RichText {
    /// Stands for a box, bullet, picture or anything else that is drawn instead of written.
    static let atom: unichar = 0xFFFC
    static let newline: unichar = 10

    final class CodeBlock: NSObject {
        let opening: [unichar], closing: [unichar], ending: [unichar]
        init(opening: [unichar], closing: [unichar], ending: [unichar]) {
            self.opening = opening; self.closing = closing; self.ending = ending
        }
    }

    /// One UTF-16 unit on screen.
    struct Cell {
        var unit: unichar
        var raw: String? = nil
        var marks: [String] = []
        var block: CodeBlock? = nil
        var source: [unichar] { raw.map { Array($0.utf16) } ?? [unit] }
    }

    enum Kind: Equatable {
        case heading(Int), quote, check(Bool), bullet, embed, rule
        /// Belongs at the start of a line.
        var isMarker: Bool { self != .embed && self != .rule }
    }

    enum Style: Equatable {
        case bold, italic, strike, code, link(String), note(String)
        var mark: String {
            switch self {
            case .bold: return "**"
            case .italic: return "*"
            case .strike: return "~~"
            case .code: return "`"
            case .link(let address): return "[" + address
            case .note(let name): return "[[" + name
            }
        }
        func matches(_ mark: String) -> Bool {
            switch self {
            case .bold: return mark == "**" || mark == "__"
            case .italic: return mark == "*" || mark == "_"
            case .strike: return mark == "~~"
            case .code: return RichText.isCode(mark)
            case .link, .note: return RichText.isLink(mark)
            }
        }
    }

    static func isLink(_ mark: String) -> Bool { mark.hasPrefix("[") || mark.hasPrefix("<") }
    static func isCode(_ mark: String) -> Bool { mark.hasPrefix("`") }

    // MARK: - Characters

    private static func code(_ scalar: Unicode.Scalar) -> unichar { unichar(truncatingIfNeeded: scalar.value) }
    private static let star = code("*"), under = code("_"), tilde = code("~"), equals = code("="), tick = code("`")
    private static let slash = code("\\"), bang = code("!"), hash = code("#"), greater = code(">"), less = code("<")
    private static let square = code("["), squareEnd = code("]"), paren = code("("), parenEnd = code(")")
    private static let dash = code("-"), plus = code("+"), pipe = code("|"), colon = code(":"), dot = code(".")
    private static let special = Set<unichar>([slash, tick, bang, square, less, star, under, tilde, equals])
    private static let escapable = Set<unichar>([slash, star, under, tilde, equals, tick, square, squareEnd, less, greater, hash])
    private static let schemes = ["https://", "http://"].map { Array($0.utf16) }
    private static let mail = Array("mailto:".utf16)
    private static let fileTypes: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "svg", "bmp", "tif", "tiff", "mp3", "m4a", "wav", "aac",
        "mp4", "mov", "m4v", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "txt", "rtf", "zip", "epub", "html", "json", "canvas"
    ]

    static func text<S: Sequence>(_ units: S) -> String where S.Element == unichar { String(decoding: Array(units), as: UTF16.self) }
    private static func blank(_ unit: unichar) -> Bool { unit == 32 || unit == 9 }
    private static func space(_ unit: unichar) -> Bool { unit == 32 || unit == 9 || unit == 13 || unit == 160 }
    private static func digit(_ unit: unichar) -> Bool { unit >= 48 && unit <= 57 }
    private static func word(_ unit: unichar) -> Bool {
        if unit < 128 { return digit(unit) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }
    private static func punctuation(_ unit: unichar) -> Bool {
        (unit >= 33 && unit <= 47) || (unit >= 58 && unit <= 64) || (unit >= 91 && unit <= 96) || (unit >= 123 && unit <= 126)
    }

    // MARK: - Reading a line

    /// The closing partner of every [ and ( in one pass, or -1. A search per bracket could take forever on nested links.
    private static func pairs(_ s: [unichar]) -> [Int] {
        var match = [Int](repeating: -1, count: s.count), squares: [Int] = [], rounds: [Int] = [], i = 0
        while i < s.count {
            let c = s[i]
            if c == slash { i += 2; continue }
            if c == square { squares.append(i) }
            else if c == squareEnd, let from = squares.popLast() { match[from] = i }
            else if c == paren { rounds.append(i) }
            else if c == parenEnd, let from = rounds.popLast() { match[from] = i }
            i += 1
        }
        return match
    }
    /// The inside of [[...]] starting at i.
    private static func wiki(_ s: [unichar], _ i: Int) -> Range<Int>? {
        guard i + 1 < s.count, s[i] == square, s[i + 1] == square else { return nil }
        var j = i + 2
        while j < s.count, s[j] != square, s[j] != squareEnd { j += 1 }
        guard j > i + 2, j + 1 < s.count, s[j] == squareEnd, s[j + 1] == squareEnd else { return nil }
        return (i + 2)..<j
    }
    /// [label](address) starting at i.
    private static func link(_ s: [unichar], _ i: Int, _ match: [Int]) -> (label: Range<Int>, address: Range<Int>, end: Int)? {
        guard i < s.count, s[i] == square else { return nil }
        let e = match[i]
        guard e > i, e + 1 < s.count, s[e + 1] == paren else { return nil }
        let f = match[e + 1]
        guard f > e + 2 else { return nil }
        return ((i + 1)..<e, (e + 2)..<f, f + 1)
    }
    /// Where a web address starting at i ends.
    private static func addressEnd(_ s: [unichar], _ i: Int, _ starts: [[unichar]]) -> Int? {
        for scheme in starts where s[i...].starts(with: scheme) {
            var j = i + scheme.count
            while j < s.count, !space(s[j]), s[j] != less, s[j] != greater { j += 1 }
            return j > i + scheme.count ? j : nil
        }
        return nil
    }
    private static func isFile(_ target: String) -> Bool {
        let base = target.components(separatedBy: "|")[0].components(separatedBy: "#")[0]
        return base.contains("_attachments/") || fileTypes.contains((base as NSString).pathExtension.lowercased())
    }

    private struct Delimiter {
        let unit: unichar, at: Int, size: Int
        var left = 0
        var count: Int
        let opens: Bool, closes: Bool
    }

    private static func inline(_ s: [unichar], depth: Int = 0) -> [Cell] {
        let n = s.count, match = pairs(s)
        var out: [Cell] = [], delimiters: [Delimiter] = [], i = 0
        out.reserveCapacity(n)
        while i < n {
            let c = s[i]
            if c == slash, i + 1 < n, punctuation(s[i + 1]) {
                out.append(Cell(unit: s[i + 1], raw: text(s[i..<(i + 2)])))
                i += 2; continue
            }
            if c == tick {
                var k = i
                while k < n, s[k] == tick { k += 1 }
                let size = k - i
                var j = k, end: Int?
                while j < n {
                    if s[j] != tick { j += 1; continue }
                    var e = j
                    while e < n, s[e] == tick { e += 1 }
                    if e - j == size { end = j; break }
                    j = e
                }
                if let end, end > k {
                    let mark = String(repeating: "`", count: size)
                    for x in k..<end { out.append(Cell(unit: s[x], marks: [mark])) }
                    i = end + size
                } else {
                    for _ in 0..<size { out.append(Cell(unit: tick)) }
                    i = k
                }
                continue
            }
            if c == bang, i + 1 < n, s[i + 1] == square {
                if let end = wiki(s, i + 1).map({ $0.upperBound + 2 }) ?? link(s, i + 1, match)?.end {
                    out.append(Cell(unit: atom, raw: text(s[i..<end])))
                    i = end; continue
                }
            }
            if c == square {
                if let inside = wiki(s, i) {
                    let end = inside.upperBound + 2
                    if isFile(text(s[inside])) {
                        out.append(Cell(unit: atom, raw: text(s[i..<end])))
                        i = end; continue
                    }
                    let bar = s[inside].firstIndex(of: pipe)
                    let target = inside.lowerBound..<(bar ?? inside.upperBound)
                    let shown = bar.map { ($0 + 1)..<inside.upperBound } ?? target
                    if !target.isEmpty, !shown.isEmpty, bar == nil || Array(s[target]) != Array(s[shown]) {
                        let mark = "[[" + text(s[target])
                        for x in shown { out.append(Cell(unit: s[x], marks: [mark])) }
                        i = end; continue
                    }
                }
                if depth < 4, let found = link(s, i, match), !found.label.isEmpty {
                    let mark = "[" + text(s[found.address])
                    for var cell in inline(Array(s[found.label]), depth: depth + 1) {
                        cell.marks.insert(mark, at: 0)
                        out.append(cell)
                    }
                    i = found.end; continue
                }
            }
            if c == less, let end = addressEnd(s, i + 1, schemes + [mail]), end < n, s[end] == greater {
                for x in (i + 1)..<end { out.append(Cell(unit: s[x], marks: ["<"])) }
                i = end + 1; continue
            }
            // Symbols inside a web address are part of it.
            if c == 104, i == 0 || !word(s[i - 1]), let end = addressEnd(s, i, schemes) {
                for x in i..<end { out.append(Cell(unit: s[x])) }
                i = end; continue
            }
            if c == star || c == under || c == tilde || c == equals {
                var k = i
                while k < n, s[k] == c { k += 1 }
                let size = k - i, before: unichar = i > 0 ? s[i - 1] : 32, after: unichar = k < n ? s[k] : 32
                var opens = !space(after), closes = !space(before)
                if c == under { opens = opens && !word(before); closes = closes && !word(after) }
                if c == tilde || c == equals, size != 2 { opens = false; closes = false }
                if opens || closes { delimiters.append(Delimiter(unit: c, at: out.count, size: size, count: size, opens: opens, closes: closes)) }
                for _ in 0..<size { out.append(Cell(unit: c)) }
                i = k; continue
            }
            out.append(Cell(unit: c))
            i += 1
        }
        // CommonMark's way of pairing symbols: every closing one takes the nearest opening one that fits.
        var used = [Bool](repeating: false, count: out.count)
        for c in delimiters.indices {
            while delimiters[c].closes, delimiters[c].count > 0 {
                let closer = delimiters[c]
                let found = delimiters[..<c].lastIndex { opener in
                    guard opener.unit == closer.unit, opener.opens, opener.count > 0 else { return false }
                    let both = opener.closes || closer.opens
                    return !(both && (opener.size + closer.size) % 3 == 0 && (opener.size % 3 != 0 || closer.size % 3 != 0))
                }
                guard let o = found else { break }
                let opener = delimiters[o]
                let use = opener.count >= 2 && closer.count >= 2 ? 2 : 1
                if use != 2, closer.unit == tilde || closer.unit == equals { break }
                let start = opener.at + opener.left + opener.count - use, end = closer.at + closer.left
                let mark = text([unichar](repeating: closer.unit, count: use))
                for x in 0..<use { used[start + x] = true; used[end + x] = true }
                for x in (start + use)..<end { out[x].marks.insert(mark, at: 0) }
                delimiters[o].count -= use
                delimiters[c].count -= use
                delimiters[c].left += use
                for x in (o + 1)..<c { delimiters[x].count = 0 }
            }
        }
        return out.indices.filter { !used[$0] }.map { out[$0] }
    }

    private enum Lead { case quote, check, bullet, number, heading }
    /// A list, quote or heading marker starting at i.
    private static func marker(_ s: [unichar], _ i: Int) -> (kind: Lead, end: Int)? {
        let n = s.count
        guard i < n else { return nil }
        func skip(_ from: Int) -> Int { var j = from; while j < n, blank(s[j]) { j += 1 }; return j }
        let c = s[i]
        if c == greater { return (.quote, i + 1 < n && s[i + 1] == 32 ? i + 2 : i + 1) }
        var bullet: Int?
        if c == dash || c == star || c == plus { let j = skip(i + 1); if j > i + 1 { bullet = j } }
        let box = bullet ?? i
        if box + 2 < n, s[box] == square, s[box + 2] == squareEnd, s[box + 1] == 32 || s[box + 1] == code("x") || s[box + 1] == code("X") {
            let j = skip(box + 3)
            if j > box + 3 || j == n { return (.check, j) }
        }
        if let bullet { return (.bullet, bullet) }
        var j = i
        while j < n, j - i < 9, digit(s[j]) { j += 1 }
        if j > i, j < n, s[j] == dot || s[j] == parenEnd, skip(j + 1) > j + 1 { return (.number, skip(j + 1)) }
        j = i
        while j < n, s[j] == hash { j += 1 }
        if j > i, j - i <= 6, skip(j) > j { return (.heading, skip(j)) }
        return nil
    }
    private static func prefix(_ s: [unichar]) -> (cells: [Cell], end: Int) {
        var out: [Cell] = [], i = 0
        while true {
            var k = i
            while k < s.count, blank(s[k]) { k += 1 }
            guard let found = marker(s, k) else { return (out, i) }
            out += s[i..<k].map { Cell(unit: $0) }
            if found.kind == .number { out += s[k..<found.end].map { Cell(unit: $0) } }
            else { out.append(Cell(unit: atom, raw: text(s[k..<found.end]))) }
            i = found.end
            if found.kind == .heading || found.kind == .check { return (out, i) }
        }
    }
    private static func isRule(_ s: [unichar]) -> Bool {
        let solid = s.filter { !blank($0) }
        guard solid.count >= 3, let first = solid.first, first == dash || first == star || first == under else { return false }
        return solid.allSatisfy { $0 == first } && s.prefix { blank($0) }.count <= 3
    }
    /// The |---|---| line under a table's first row.
    private static func isSeparator(_ s: [unichar]) -> Bool {
        guard s.contains(pipe), s.contains(dash), s.allSatisfy({ blank($0) || $0 == pipe || $0 == dash || $0 == colon }) else { return false }
        let columns = s.filter { !blank($0) }.split(separator: pipe)
        return columns.allSatisfy { column in
            var middle = column
            if middle.first == colon { middle.removeFirst() }
            if middle.last == colon { middle.removeLast() }
            return !middle.isEmpty && middle.allSatisfy { $0 == dash }
        }
    }

    static func line(_ s: [unichar]) -> [Cell] {
        if isRule(s) || isSeparator(s) { return [Cell(unit: atom, raw: text(s))] }
        let (head, i) = prefix(s)
        let plain = head + s[i...].map { Cell(unit: $0) }
        guard s[i...].contains(where: { special.contains($0) }) else { return plain }
        let full = head + inline(Array(s[i...]))
        if source(full).units == s { return full }
        return source(plain).units == s ? plain : s.map { Cell(unit: $0) }
    }

    // MARK: - Writing a line

    /// A space formatting may leave out: Markdown symbols never work next to one.
    private static func soft(_ cell: Cell) -> Bool {
        space(cell.unit) && cell.raw == nil && !cell.marks.contains { isLink($0) || isCode($0) }
    }

    /// One line's Markdown, and where each cell's own text starts in it.
    static func source(_ cells: [Cell]) -> (units: [unichar], starts: [Int]) {
        let n = cells.count
        var lengths: [Int] = [], firsts: [Int] = [], live: [String: Int] = [:]
        var runs = [[Int]](repeating: [], count: n)
        for x in 0..<n {
            if cells[x].marks.isEmpty { live = [:]; continue }
            var next: [String: Int] = [:]
            for mark in cells[x].marks {
                if let same = next[mark] { runs[x].append(same); continue }
                let run: Int
                if let old = live[mark] { run = old } else { run = lengths.count; lengths.append(0); firsts.append(x) }
                lengths[run] += 1
                next[mark] = run
                runs[x].append(run)
            }
            live = next
        }
        /// Longer formatting goes outside, code innermost.
        func needed(_ x: Int) -> [(mark: String, run: Int)] {
            let marks = cells[x].marks, run = runs[x]
            guard marks.count > 1 else { return marks.isEmpty ? [] : [(marks[0], run[0])] }
            let order = marks.indices.sorted { a, b in
                let codeA = isCode(marks[a]), codeB = isCode(marks[b])
                if codeA != codeB { return codeB }
                let longA = lengths[run[a]], longB = lengths[run[b]]
                return longA == longB ? a < b : longA > longB
            }
            return order.map { (marks[$0], run[$0]) }
        }
        var out: [unichar] = [], starts: [Int] = [], stack: [String] = []
        out.reserveCapacity(n); starts.reserveCapacity(n)
        func begin(_ mark: String, _ run: Int) {
            if mark.hasPrefix("[[") {
                let shown = cells[firsts[run]..<(firsts[run] + lengths[run])].map(\.unit)
                out += shown == Array(mark.utf16.dropFirst(2)) ? [square, square] : Array(mark.utf16) + [pipe]
            } else if mark.hasPrefix("[") { out.append(square) }
            else { out += Array(mark.utf16) }
        }
        func finish(_ mark: String) {
            if mark.hasPrefix("[[") { out += [squareEnd, squareEnd] }
            else if mark.hasPrefix("[") { out += [squareEnd, paren] + Array(mark.utf16.dropFirst()) + [parenEnd] }
            else if mark == "<" { out.append(greater) }
            else { out += Array(mark.utf16) }
        }
        var x = 0
        while x <= n {
            var y = x
            while y < n, soft(cells[y]) { y += 1 }
            let need = y < n ? needed(y) : []
            var keep = 0
            while keep < need.count, keep < stack.count, need[keep].mark == stack[keep],
                  cells[x..<y].allSatisfy({ $0.marks.contains(need[keep].mark) }) { keep += 1 }
            while stack.count > keep { finish(stack.removeLast()) }
            for z in x..<y { starts.append(out.count); out.append(cells[z].unit) }
            for item in need[keep...] { begin(item.mark, item.run); stack.append(item.mark) }
            if y < n { starts.append(out.count); out += cells[y].source }
            x = y + 1
        }
        return (out, starts)
    }

    // MARK: - Whole notes

    private static func lineBreak(_ ending: [unichar], _ block: CodeBlock? = nil) -> Cell {
        Cell(unit: newline, raw: ending.count == 2 ? "\r\n" : nil, block: block)
    }
    /// The ``` or ~~~ a line starts with.
    private static func fence(_ s: [unichar]) -> [unichar]? {
        let rest = s.drop { blank($0) }
        guard let first = rest.first, first == tick || first == tilde else { return nil }
        let run = rest.prefix { $0 == first }
        guard run.count >= 3, !rest.dropFirst(run.count).contains(tick) else { return nil }
        return Array(run)
    }
    private static func closes(_ s: [unichar], _ fence: [unichar]) -> Bool {
        let solid = s.drop { blank($0) }.reversed().drop { blank($0) }
        return solid.count >= fence.count && solid.allSatisfy { $0 == fence[0] }
    }

    static func document(_ markdown: String) -> [Cell] {
        let s = Array(markdown.utf16)
        var lines: [(units: [unichar], ending: [unichar])] = [], from = 0
        for i in s.indices where s[i] == newline {
            let wide = i > from && s[i - 1] == 13
            lines.append((Array(s[from..<(wide ? i - 1 : i)]), wide ? [13, newline] : [newline]))
            from = i + 1
        }
        lines.append((Array(s[from...]), []))
        var out: [Cell] = [], i = 0
        out.reserveCapacity(s.count)
        while i < lines.count {
            guard let mark = fence(lines[i].units), !lines[i].ending.isEmpty else {
                out += line(lines[i].units)
                if !lines[i].ending.isEmpty { out.append(lineBreak(lines[i].ending)) }
                i += 1; continue
            }
            let end = lines[(i + 1)...].firstIndex { closes($0.units, mark) }
            if let end, end > i + 1 {
                let block = CodeBlock(opening: lines[i].units + lines[i].ending, closing: lines[end].units, ending: lines[end - 1].ending)
                var body: [Cell] = []
                for j in (i + 1)..<end {
                    body += lines[j].units.map { Cell(unit: $0, block: block) }
                    let ending = lines[j == end - 1 ? end : j].ending
                    if !ending.isEmpty { body.append(lineBreak(ending, block)) }
                }
                let original = lines[i...end].flatMap { $0.units + $0.ending }
                if !body.isEmpty, units(body) == original { out += body; i = end + 1; continue }
            }
            for j in i...(end ?? i) {
                out += lines[j].units.map { Cell(unit: $0) }
                if !lines[j].ending.isEmpty { out.append(lineBreak(lines[j].ending)) }
            }
            i = (end ?? i) + 1
        }
        return out
    }

    private static func units(_ cells: [Cell]) -> [unichar] {
        var out: [unichar] = [], current: CodeBlock?, ending: [unichar] = [], i = 0
        while true {
            let j = cells[i...].firstIndex { $0.unit == newline } ?? cells.count, last = j == cells.count
            let block = i < cells.count ? cells[i].block : nil
            if let current, current !== block { out += current.closing + ending }
            if let block, block !== current { out += block.opening }
            if block == nil { out += source(Array(cells[i..<j])).units } else { for cell in cells[i..<j] { out += cell.source } }
            ending = last ? [] : cells[j].source
            if let block {
                let more = j + 1 < cells.count && cells[j + 1].block === block
                out += more ? ending : block.ending
            } else { out += ending }
            current = block
            if last { return out + (current?.closing ?? []) }
            i = j + 1
        }
    }
    static func markdown(_ cells: [Cell]) -> String { text(units(cells)) }

    /// Several lines without a code block in them, and where each cell's own text starts.
    static func map(_ cells: [Cell]) -> (units: [unichar], starts: [Int]) {
        var units: [unichar] = [], starts: [Int] = [], i = 0
        while true {
            let j = cells[i...].firstIndex { $0.unit == newline } ?? cells.count
            let part = source(Array(cells[i..<j])), base = units.count
            starts += part.starts.map { $0 + base }
            units += part.units
            guard j < cells.count else { return (units, starts) }
            starts.append(units.count)
            units += cells[j].source
            i = j + 1
        }
    }
    /// From a caret on screen to its place in the Markdown, and back.
    static func offset(_ caret: Int, in cells: [Cell], starts: [Int]) -> Int {
        caret <= 0 || cells.isEmpty ? 0 : starts[min(caret, cells.count) - 1] + cells[min(caret, cells.count) - 1].source.count
    }
    static func caret(_ offset: Int, starts: [Int]) -> Int { starts.filter { $0 < offset }.count }

    // MARK: - Editing

    static func same(_ a: [Cell], _ b: [Cell]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            guard x.unit == y.unit, x.raw == y.raw, x.block === y.block else { return false }
            return x.marks == y.marks || (space(x.unit) && x.raw == nil) || Set(x.marks) == Set(y.marks)
        }
    }

    /// The markers at the start of a line, where the text after them starts, and where a wrapped line should start.
    static func lead(_ line: [Cell]) -> (kinds: [Kind], caret: Int, indent: Int) {
        var kinds: [Kind] = [], caret = 0, indent = 0, i = 0
        while i < line.count {
            if blank(line[i].unit) { i += 1; continue }
            if let kind = Self.kind(line[i]), kind.isMarker {
                kinds.append(kind)
                i += 1; caret = i; indent = i
                switch kind {
                case .heading, .check: return (kinds, caret, indent)
                default: continue
                }
            }
            var j = i
            while j < line.count, j - i < 9, digit(line[j].unit) { j += 1 }
            guard j > i, j + 1 < line.count, line[j].unit == dot || line[j].unit == parenEnd, blank(line[j + 1].unit) else { break }
            j += 1
            while j < line.count, blank(line[j].unit) { j += 1 }
            i = j; indent = j
        }
        return (kinds, caret, indent)
    }

    /// Reads a line again after a change, so Markdown typed by hand turns into formatting.
    /// `reading` is false when only letters were typed: formatting already on the line then wins over symbols that happen to be near it.
    static func settle(_ line: [Cell], caret: Int, reading: Bool) -> (cells: [Cell], caret: Int, changed: Bool) {
        if let block = line.first?.block {
            let flat = line.flatMap { cell in cell.source.map { Cell(unit: $0, block: block) } }
            return (flat, line.prefix(caret).reduce(0) { $0 + $1.source.count }, !same(flat, line))
        }
        // A marker that ended up in the middle of a line, because two lines were joined, no longer means anything.
        let start = lead(line).caret
        var cells: [Cell] = [], at = caret
        for (i, cell) in line.enumerated() {
            if i >= start, kind(cell)?.isMarker == true { if i < caret { at -= 1 }; continue }
            var cell = cell
            cell.block = nil
            cells.append(cell)
        }
        let changed = !same(cells, line)
        let now = source(cells), new = RichText.line(now.units)
        if same(new, cells) { return (cells, at, changed) }
        if !reading, cells.contains(where: { !$0.marks.isEmpty }), let kept = storable(cells) { return (kept, at, true) }
        return (new, RichText.caret(offset(at, in: cells, starts: now.starts), starts: source(new).starts), true)
    }

    /// The same text and formatting in a form Markdown can keep, or nil when it has none.
    private static func storable(_ cells: [Cell]) -> [Cell]? {
        func swapped(_ marks: [String: String]) -> [Cell] {
            cells.map { cell in var cell = cell; cell.marks = cell.marks.map { marks[$0] ?? $0 }; return cell }
        }
        for version in [cells, swapped(["*": "_"]), swapped(["*": "_", "**": "__"])] {
            if same(line(source(version).units), version) { return version }
            let escaped = version.map { cell -> Cell in
                guard cell.raw == nil, escapable.contains(cell.unit), !cell.marks.contains(where: isCode) else { return cell }
                var cell = cell
                cell.raw = "\\" + text([cell.unit])
                return cell
            }
            if same(line(source(escaped).units), escaped) { return escaped }
        }
        return nil
    }

    private static func takes(_ cell: Cell, _ style: Style) -> Bool { cell.unit != atom || (cell.raw == nil && style != .code) }
    /// Whether all of the text has this formatting. Nil when there is nothing to format.
    static func covers(_ cells: ArraySlice<Cell>, _ style: Style) -> Bool? {
        let solid = cells.filter { takes($0, style) && !(space($0.unit) && $0.raw == nil) }
        return solid.isEmpty ? nil : solid.allSatisfy { $0.marks.contains(where: style.matches) }
    }
    /// Never changes the number of cells. Nil when the result can't be stored, so symbols never show up instead.
    static func apply(_ style: Style, on: Bool, to line: [Cell], in range: Range<Int>) -> [Cell]? {
        guard covers(line[range], style) != nil else { return nil }
        var mark = style.mark, cells = line
        if style == .code, line[range].contains(where: { $0.unit == tick }) { mark = "``" }
        for i in range where takes(cells[i], style) {
            let has = cells[i].marks.contains(where: style.matches)
            switch style {
            case .link, .note:
                cells[i].marks.removeAll(where: style.matches)
                if on { cells[i].marks.insert(mark, at: 0) }
            default:
                if !on { cells[i].marks.removeAll(where: style.matches) }
                else if !has { cells[i].marks.append(mark) }
            }
            if style == .code, on, cells[i].raw != nil { cells[i].raw = nil }
        }
        return storable(cells)
    }

    // MARK: - What a drawn character stands for

    static func kind(_ cell: Cell) -> Kind? { cell.unit == atom ? cell.raw.flatMap { kind(of: $0) } : nil }
    static func kind(of raw: String) -> Kind? {
        let s = Array(raw.utf16)
        guard let first = s.first else { return nil }
        if first == hash { return .heading(s.prefix { $0 == hash }.count) }
        if first == greater { return .quote }
        if first == bang { return .embed }
        if first == square, s.count > 1, s[1] == square { return .embed }
        if let box = s.firstIndex(of: square), box + 1 < s.count { return .check(s[box + 1] != 32) }
        if first == dash || first == star || first == plus, s.count > 1, s.dropFirst().allSatisfy({ blank($0) }) { return .bullet }
        return .rule
    }
    static func ticked(_ raw: String) -> String {
        var s = Array(raw.utf16)
        guard let box = s.firstIndex(of: square), box + 1 < s.count else { return raw }
        s[box + 1] = s[box + 1] == 32 ? code("x") : 32
        return text(s)
    }

    struct Embed: Equatable { let reference: String, name: String, width: Double? }
    static func embed(_ raw: String) -> Embed {
        let body = raw.hasPrefix("!") ? String(raw.dropFirst()) : raw
        var reference = "", label = ""
        if body.hasPrefix("[["), body.count > 4 {
            reference = String(body.dropFirst(2).dropLast(2))
            if let bar = reference.firstIndex(of: "|") { label = String(reference[reference.index(after: bar)...]) }
        } else if let middle = body.range(of: "](") {
            label = String(body[body.index(after: body.startIndex)..<middle.lowerBound])
            reference = String(body[middle.upperBound...].dropLast())
        }
        // ![[photo.png|300]] is a width, not a name.
        let last = label.components(separatedBy: "|").last ?? ""
        let width = last.allSatisfy { $0.isNumber || $0 == "x" } ? Double(last.components(separatedBy: "x")[0]) : nil
        if width != nil { label = String(label.dropLast(last.count + (label.count > last.count ? 1 : 0))) }
        let path = reference.components(separatedBy: "|")[0]
        let file = ((path.removingPercentEncoding ?? path) as NSString).lastPathComponent
        return Embed(reference: reference, name: label.isEmpty ? file : label, width: width)
    }
    /// Where a link leads, without the optional "title" after the address.
    static func address(_ mark: String) -> String {
        if mark.hasPrefix("[[") { return String(mark.dropFirst(2)) }
        let address = mark.dropFirst().components(separatedBy: " \"")[0].trimmingCharacters(in: .whitespaces)
        return address.hasPrefix("<") && address.hasSuffix(">") ? String(address.dropFirst().dropLast()) : address
    }

    /// For other apps: what is on screen, without any Markdown.
    static func plain(_ cells: [Cell]) -> String {
        var out = ""
        var units: [unichar] = []
        for cell in cells {
            guard let kind = Self.kind(cell), let raw = cell.raw else { units.append(cell.unit); continue }
            out += text(units); units = []
            switch kind {
            case .check(let done): out += done ? "\u{2611} " : "\u{2610} "
            case .bullet: out += "\u{2022} "
            case .embed: out += embed(raw).name
            case .heading, .quote, .rule: break
            }
        }
        return out + text(units)
    }

    /// Only the words of a line: no boxes, bullets, numbers or table bars. A file is its name.
    static func words(_ line: [Cell]) -> String {
        var units: [unichar] = []
        let rest = line.dropFirst(lead(line).indent)
        let table = rest.first { !space($0.unit) }?.unit == pipe
        for cell in rest {
            guard let kind = Self.kind(cell) else { units.append(table && cell.unit == pipe ? 32 : cell.unit); continue }
            if kind == .embed, let raw = cell.raw { units += Array(embed(raw).name.utf16) }
        }
        return text(units).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Attributed text

    static func attributes(marks: [String], raw: String? = nil, block: CodeBlock?) -> [NSAttributedString.Key: Any] {
        var out: [NSAttributedString.Key: Any] = [:]
        if !marks.isEmpty { out[.nottsMarks] = marks }
        if let raw { out[.nottsRaw] = raw }
        if let block { out[.nottsBlock] = block }
        return out
    }
    static func attributed(_ cells: [Cell]) -> NSMutableAttributedString {
        let out = NSMutableAttributedString(string: text(cells.map(\.unit)))
        var i = 0
        while i < cells.count {
            let first = cells[i]
            var j = i + 1
            while j < cells.count, cells[j].raw == first.raw, cells[j].block === first.block, cells[j].marks == first.marks { j += 1 }
            let found = attributes(marks: first.marks, raw: first.raw, block: first.block)
            if !found.isEmpty { out.addAttributes(found, range: NSRange(location: i, length: j - i)) }
            i = j
        }
        return out
    }
    static func cells(_ string: NSAttributedString, in range: NSRange) -> [Cell] {
        var out: [Cell] = []
        out.reserveCapacity(range.length)
        let characters = string.string as NSString
        string.enumerateAttributes(in: range) { attributes, part, _ in
            var units = [unichar](repeating: 0, count: part.length)
            characters.getCharacters(&units, range: part)
            let raw = attributes[.nottsRaw] as? String, marks = attributes[.nottsMarks] as? [String] ?? []
            let block = attributes[.nottsBlock] as? CodeBlock
            for unit in units {
                // A letter typed next to a box may inherit the box's meaning. It must not keep it.
                let fits = raw.map { unit == atom || (unit == newline ? $0 == "\r\n" : Array($0.utf16) == [slash, unit]) } ?? false
                out.append(Cell(unit: unit, raw: fits ? raw : nil, marks: unit == newline ? [] : marks, block: block))
            }
        }
        return out
    }
}
