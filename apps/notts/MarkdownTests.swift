import Foundation

@main struct MarkdownTests {
    static func main() {
        func apply(_ action: MarkdownAction, _ text: String, _ location: Int, _ length: Int = 0) -> MarkdownEdit {
            Markdown.apply(action, to: text, selection: NSRange(location: location, length: length))
        }
        let bold = apply(.bold, "hello", 0, 5)
        precondition(bold.text == "**hello**" && bold.selection == NSRange(location: 2, length: 5))
        let unbold = Markdown.apply(.bold, to: bold.text, selection: bold.selection)
        precondition(unbold.text == "hello" && unbold.selection == NSRange(location: 0, length: 5))
        let emoji = apply(.italic, "😀x", 2, 1)
        precondition(emoji.text == "😀*x*" && emoji.selection == NSRange(location: 3, length: 1))
        precondition(apply(.heading(2), "alpha\nbeta", 7).text == "alpha\n## beta")
        precondition(apply(.heading(2), "## beta", 4).text == "beta")
        precondition(apply(.checklist, "one\ntwo", 0, 7).text == "- [ ] one\n- [ ] two")
        precondition(apply(.bullet, "one\ntwo", 0, 7).text == "- one\n- two")
        precondition(apply(.numbered, "one\ntwo", 0, 7).text == "1. one\n2. two")
        precondition(apply(.quote, "one", 0).text == "> one")
        precondition(apply(.link, "name", 0, 4).text == "[name](url)")
        precondition(apply(.internalLink, "name", 0, 4).text == "[[name]]")
        precondition(apply(.strike, "x", 0, 1).text == "~~x~~")
        precondition(apply(.code, "x", 0, 1).text == "`x`")
        precondition(Markdown.checklistEdit("  * [X] hello", at: 6)?.text == "  * [ ] hello")
        precondition(Markdown.checklistEdit("  * [ ] hello", at: 6)?.text == "  * [x] hello")
        precondition(Markdown.checklistEdit("head\n- [ ] tail", at: 5)?.text == "head\n- [x] tail")
        precondition(Markdown.checklistEdit("ordinary", at: 0) == nil)
        let crlf = apply(.quote, "A\r\nB", 3)
        precondition(crlf.text == "A\r\n> B")
        let empty = apply(.bold, "", 0)
        precondition(empty.text == "****" && empty.selection == NSRange(location: 2, length: 0))
        // Buttons must not damage formatting that is already there.
        precondition(apply(.italic, "**hello**", 2, 5).text == "***hello***")
        precondition(apply(.bold, "***hello***", 3, 5).text == "*hello*")
        precondition(apply(.bold, "one two ", 4, 4).text == "one **two** ")
        precondition(apply(.bold, "one\ntwo", 0, 7).text == "**one**\n**two**")
        func styled(_ kind: MarkdownSpan.Kind, _ text: String) -> [String] {
            Markdown.spans(text).filter { $0.kind == kind }.map { (text as NSString).substring(with: $0.range) }
        }
        precondition(styled(.bold, "a **b c** d") == ["b c"] && styled(.italic, "a **b c** d").isEmpty)
        precondition(styled(.italic, "a *b* _c_") == ["b", "c"])
        precondition(styled(.boldItalic, "***both***") == ["both"] && styled(.bold, "***both***").isEmpty)
        precondition(styled(.italic, "snake_case_name").isEmpty && styled(.italic, "2 * 3 * 4").isEmpty)
        precondition(styled(.bold, "**one *two* three**") == ["one *two* three"] && styled(.italic, "**one *two* three**") == ["two"])
        precondition(styled(.bold, "**\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}**") == ["\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}"])
        precondition(styled(.heading(2), "## T **b**") == ["## T **b**"] && styled(.bold, "## T **b**") == ["b"])
        precondition(styled(.code, "`a*b*`") == ["a*b*"] && styled(.italic, "`a*b*`").isEmpty)
        precondition(styled(.codeBlock, "```\n# x\n```").count == 1 && styled(.heading(1), "```\n# x\n```").isEmpty)
        precondition(styled(.link, "[[Note]] [a](b)") == ["Note", "a"])
        precondition(Markdown.continueList("- a", at: 3)?.text == "- a\n- ")
        precondition(Markdown.continueList("  9. a", at: 6)?.text == "  9. a\n  10. ")
        precondition(Markdown.continueList("* [x] a", at: 7)?.text == "* [x] a\n* [ ] ")
        precondition(Markdown.continueList("> a", at: 3)?.text == "> a\n> ")
        precondition(Markdown.continueList("a\n- ", at: 4)?.text == "a\n")
        precondition(Markdown.continueList("plain", at: 5) == nil)
        print("Markdown transformations passed")
    }
}
