import Foundation

@main struct RichTextTests {
    /// The text on screen, with ¤ for anything that is drawn.
    static func shown(_ cells: [RichText.Cell]) -> String {
        RichText.text(cells.map(\.unit)).replacingOccurrences(of: "\u{FFFC}", with: "¤")
    }
    static func read(_ line: String) -> [RichText.Cell] { RichText.line(Array(line.utf16)) }
    static func write(_ line: [RichText.Cell]) -> String { RichText.text(RichText.source(line).units) }

    static func main() {
        // Nothing on screen but the text, and the same Markdown back.
        let lines: [(String, String)] = [
            ("**a** b", "a b"), ("a **b *c* d** e", "a b c d e"), ("***x***", "x"), ("**a***b*", "ab"), ("*a***b**", "ab"),
            ("snake_case_name", "snake_case_name"), ("2 * 3 * 4", "2 * 3 * 4"), ("__x__ _y_", "x y"), ("~~x~~ ==y==", "x y"),
            ("- [x] done **b**", "¤done b"), ("> - [ ] q", "¤¤q"), ("1. [ ] t", "1. ¤t"), ("# T **b**", "¤T b"), ("- ", "¤"), ("---", "¤"),
            ("[**a**](u)", "a"), ("**[a](u)**", "a"), ("[x](a_(b))", "x"), ("[[N|A]] [[N]]", "A N"), ("![[a.png|300]] x", "¤ x"),
            ("[![i](a)](b)", "¤"), ("[[a.pdf]]", "¤"), ("\\*no\\*", "*no*"), ("`a*b*`", "a*b*"), ("**a", "**a"), ("<https://a.b/c_d_e>", "https://a.b/c_d_e"),
            ("https://a.b/c_d_e", "https://a.b/c_d_e"), ("| **a** | b |", "| a | b |"), ("|---|:-:|", "¤"), ("  - a", "  ¤a"), ("#tag", "#tag"),
            ("**\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}** x", "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627} x"), ("**\u{1F600}** x", "\u{1F600} x"), ("", "")
        ]
        for (markdown, text) in lines {
            let cells = read(markdown)
            precondition(shown(cells) == text, "\(markdown) shows \(shown(cells))")
            precondition(write(cells) == markdown, "\(markdown) became \(write(cells))")
        }
        // Many nested links must not take forever.
        let nested = "[" + String(repeating: "[a](b) ", count: 400)
        precondition(write(read(nested)) == nested)

        let notes = [
            "a\n```swift\nx\n\ny\n```\nb", "```\nx\n```", "```\nx\n```\n", "```\r\nx\r\n```\r\nb", "```\n```", "```\nopen", "~~~\na\n~~~\n~~~\nb\n~~~",
            "a\r\n- b\r\n", "", "\n", "# T\n", "```\n\n```", "a\u{2028}b\n\u{FFFC}\n", "| a | b |\n|---|---|\n| **x** | y |"
        ]
        for note in notes {
            let cells = RichText.document(note)
            precondition(Array(RichText.markdown(cells).utf16) == Array(note.utf16), note.debugDescription)
            // And once more through the text view's own kind of string.
            let string = RichText.attributed(cells)
            let again = RichText.cells(string, in: NSRange(location: 0, length: string.length))
            precondition(Array(RichText.markdown(again).utf16) == Array(note.utf16), note.debugDescription)
        }
        precondition(shown(RichText.document(notes[0])) == "a\nx\n\ny\nb")

        // Typing Markdown gives the same as opening it.
        let typed = lines.map(\.0) + ["- [x] **done** ok", "**bold** and *it* x", "**a *b* c** d", "`a*b*` x", "![[a.png]] x", "[[Note|n]] x", "***both*** x"]
        for line in typed {
            var cells: [RichText.Cell] = [], caret = 0, marks: [String] = []
            for unit in line.utf16 {
                cells.insert(RichText.Cell(unit: unit, marks: marks), at: caret)
                let result = RichText.settle(cells, caret: caret + 1, reading: true)
                (cells, caret) = (result.cells, result.caret)
                if result.changed {
                    let right = caret < cells.count ? cells[caret].marks : []
                    marks = caret > 0 ? cells[caret - 1].marks.filter { right.contains($0) } : []
                }
            }
            precondition(write(cells) == line && caret == cells.count, "typing \(line) gave \(write(cells))")
            precondition(RichText.same(cells, read(line)), line)
        }

        func toggled(_ style: RichText.Style, _ line: String, _ range: Range<Int>, on: Bool = true) -> String? {
            RichText.apply(style, on: on, to: read(line), in: range).map(write)
        }
        precondition(toggled(.bold, "one two", 4..<7) == "one **two**")
        precondition(toggled(.bold, "one two ", 3..<8) == "one **two** ")
        precondition(toggled(.italic, "**hello**", 0..<5) == "***hello***")
        precondition(toggled(.bold, "***hello***", 0..<5, on: false) == "*hello*")
        precondition(toggled(.strike, "- [ ] milk", 1..<5) == "- [ ] ~~milk~~")
        precondition(toggled(.code, "a*b*", 0..<2) == "`a`*`b`*")
        precondition(toggled(.link("https://a.b"), "see this", 4..<8) == "see [this](https://a.b)")
        precondition(toggled(.note("this"), "see this", 4..<8) == "see [[this]]")
        precondition(toggled(.link(""), "see [this](x)", 4..<8, on: false) == "see this")
        precondition(toggled(.bold, "![[a.png]]", 0..<1) == nil)
        precondition(RichText.covers(read("**a b** c")[0..<3], .bold) == true && RichText.covers(read("**a b** c")[0..<5], .bold) == false)

        // Whatever is formatted, the words stay and no symbol shows up after opening the note again.
        var seed: UInt64 = 7
        func random(_ limit: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(limit)) }
        let styles: [RichText.Style] = [.bold, .italic, .strike, .code]
        let samples = ["one two three four", "- [ ] buy **milk** and *eggs* today", "> a ~~b~~ `c` d_e", "[link](https://a.b) and [[Note|text]]", "2 * 3 *x* **y z** \\*"]
        for _ in 0..<20000 {
            var cells = read(samples[random(samples.count)])
            let words = shown(cells)
            for _ in 0..<3 {
                let start = RichText.lead(cells).caret, from = start + random(cells.count - start), to = min(cells.count, from + 1 + random(12))
                let style = styles[random(styles.count)]
                guard let covered = RichText.covers(cells[from..<to], style), let next = RichText.apply(style, on: !covered, to: cells, in: from..<to) else { continue }
                cells = next
                precondition(shown(read(write(cells))) == words, "\(words) became \(write(cells))")
            }
        }

        // Joining two lines drops the second one's marker.
        let joined = RichText.settle(read("- a") + read("- b"), caret: 2, reading: false)
        precondition(write(joined.cells) == "- ab" && joined.caret == 2)
        let numbered = RichText.settle(read("1. [ ] t"), caret: 5, reading: false)
        precondition(!numbered.changed)

        precondition(RichText.kind(of: "- [x] ") == .check(true) && RichText.kind(of: "[ ] ") == .check(false))
        precondition(RichText.kind(of: "- ") == .bullet && RichText.kind(of: "---") == .rule && RichText.kind(of: "## ") == .heading(2))
        precondition(RichText.kind(of: "![[a.png]]") == .embed && RichText.kind(of: "> ") == .quote && RichText.kind(of: "|---|---|") == .rule)
        precondition(RichText.ticked("  * [ ] ") == "  * [x] " && RichText.ticked("- [X] ") == "- [ ] ")
        precondition(RichText.embed("![[_attachments/1/My File.pdf|My File.pdf]]") == .init(reference: "_attachments/1/My File.pdf|My File.pdf", name: "My File.pdf", width: nil))
        precondition(RichText.embed("![[a/b.png|300]]") == .init(reference: "a/b.png|300", name: "b.png", width: 300))
        precondition(RichText.embed("![[a.png|3x scale.png]]").name == "3x scale.png")
        precondition(RichText.embed("![](a/b%20c.png)") == .init(reference: "a/b%20c.png", name: "b c.png", width: nil))
        precondition(RichText.address("[https://a.b \"T\"") == "https://a.b" && RichText.address("[[Note") == "Note")
        precondition(RichText.plain(RichText.document("# T\n- [x] **a**\n- b\n![[c.pdf]]")) == "T\n\u{2611} a\n\u{2022} b\nc.pdf")
        // Every letter typed reads and writes the note, so long notes must stay quick.
        let long = String(repeating: "- [ ] buy **milk** and *eggs* at https://a.b/c\nplain words here\n", count: 1500)
        let began = Date()
        for _ in 0..<5 { precondition(RichText.markdown(RichText.document(long)) == long) }
        print("reading and writing \(long.utf16.count) characters takes \(Int(Date().timeIntervalSince(began) * 200)) ms")
        print("Rich text passed")
    }
}
