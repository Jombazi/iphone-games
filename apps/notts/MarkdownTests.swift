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
        precondition(apply(.checklist, "one\ntwo", 0, 7).text == "- [ ] one\n- [ ] two")
        precondition(apply(.bullet, "one\ntwo", 0, 7).text == "- one\n- two")
        precondition(apply(.numbered, "one\ntwo", 0, 7).text == "1. one\n2. two")
        precondition(apply(.quote, "one", 0).text == "> one")
        precondition(apply(.checklist, "Milk", 4).text == "- [ ] Milk" && apply(.checklist, "- [ ] Milk", 10).text == "Milk")
        precondition(apply(.bullet, "one\n", 4).text == "one\n- ")
        precondition(apply(.link, "name", 0, 4).text == "[name](url)")
        precondition(apply(.internalLink, "name", 0, 4).text == "[[name]]")
        precondition(apply(.strike, "x", 0, 1).text == "~~x~~")
        precondition(apply(.code, "x", 0, 1).text == "`x`")
        let crlf = apply(.quote, "A\r\nB", 3)
        precondition(crlf.text == "A\r\n> B")
        let empty = apply(.bold, "", 0)
        precondition(empty.text == "****" && empty.selection == NSRange(location: 2, length: 0))
        // Buttons must not damage formatting that is already there.
        precondition(apply(.italic, "**hello**", 2, 5).text == "***hello***")
        precondition(apply(.bold, "***hello***", 3, 5).text == "*hello*")
        precondition(apply(.bold, "one two ", 4, 4).text == "one **two** ")
        precondition(apply(.bold, "one\ntwo", 0, 7).text == "**one**\n**two**")
        // One kind of list turns into another.
        precondition(apply(.checklist, "- one", 5).text == "- [ ] one" && apply(.bullet, "- [x] one", 9).text == "- one")
        precondition(apply(.numbered, "- one\n- two", 0, 11).text == "1. one\n2. two")
        precondition(apply(.checklist, "  one", 5).text == "  - [ ] one" && apply(.checklist, "  - [x] one", 11).text == "  one")
        precondition(apply(.checklist, "- [x] one\ntwo", 0, 13).text == "- [x] one\n- [ ] two")
        precondition(Markdown.continueList("- a", at: 3)?.text == "- a\n- ")
        precondition(Markdown.continueList("  9. a", at: 6)?.text == "  9. a\n  10. ")
        precondition(Markdown.continueList("* [x] a", at: 7)?.text == "* [x] a\n* [ ] ")
        precondition(Markdown.continueList("> a", at: 3)?.text == "> a\n> ")
        precondition(Markdown.continueList("a\n- ", at: 4)?.text == "a\n")
        precondition(Markdown.continueList("plain", at: 5) == nil)
        print("Markdown transformations passed")
    }
}
