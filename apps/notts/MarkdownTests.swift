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
        print("Markdown transformations passed")
    }
}
