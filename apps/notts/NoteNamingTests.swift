import Foundation
import XCTest

final class NoteNamingTests: XCTestCase {
    func testDisplayUsesFirstNonblankCleanedLineOnlyForUUIDNames() {
        let id = UUID()
        let generated = VaultNote(id: id, path: "\(id.uuidString).md", text: "\n  ## مرحبا بالعالم  \nbody")
        XCTAssertEqual(NoteNaming.display(generated), "مرحبا بالعالم")
        XCTAssertEqual(NoteNaming.display(VaultNote(path: "folder/Existing.md", text: "# Other")), "Existing")
        XCTAssertEqual(NoteNaming.display(VaultNote(path: "folder/\(UUID().uuidString).md", text: "- [ ] Task")), "Task")
    }

    func testPreviewSkipsTitleAndMarkup() {
        func preview(_ path: String, _ text: String) -> String { NoteNaming.summary(VaultNote(path: path, text: text)).preview }
        XCTAssertEqual(preview("Car service.md", "# Car: service\n\n- [ ] Ask about **brakes**\n![[_attachments/x/Bill.pdf|Bill.pdf]]"), "Ask about brakes Bill.pdf")
        XCTAssertEqual(preview("Existing.md", "Other\nbody"), "Other body")
        XCTAssertEqual(preview("Door.md", "![[Door.png]]\nFront door"), "Front door")
        XCTAssertEqual(preview("Door.md", "See ![[Door.png]]"), "See Door.png")
        XCTAssertEqual(preview("\(UUID().uuidString).md", "Only a title"), "")
        XCTAssertEqual(preview("Router.md", "---\njoplin_id: \"1\"\ntags:\n  - FAV\n---\n\n~~Old~~ `x`\n---\n| **a** | b |\n|---|---|\n1. [ ] one"), "Old x a b one")
    }

    /// The file name stands in as the first line only when the text doesn't start with it.
    func testFileNameIsTheTitleOnlyWhenTheTextLacksIt() {
        func name(_ path: String, _ text: String, titled: Bool? = nil) -> String? { NoteFrame(VaultNote(path: path, text: text, titled: titled)).name }
        XCTAssertEqual(name("Obsidian/Router.md", ""), "Router")
        XCTAssertEqual(name("Router.md", "Hallway\nKitchen"), "Router")
        XCTAssertEqual(name("Car.md", "Carpet cleaning"), "Car")
        XCTAssertNil(name("Car.md", "Car: service"))
        XCTAssertNil(name("Router.md", "# Router\nHallway"))
        XCTAssertNil(name("Router (2).md", "Router\nHallway"))
        XCTAssertNil(name("Router.md", "Routers\nHallway", titled: true))
        XCTAssertNil(name("\(UUID().uuidString).md", "Hello"))
        XCTAssertNil(name("0123456789abcdef0123456789abcdef.md", ""))
        let long = String(repeating: "word ", count: 80)
        XCTAssertNil(name(NoteNaming.fileStem(long)! + ".md", long))
    }

    /// A picture at the top is not the title, even when it is called like the note.
    func testPictureAboveTheWordsIsNotTheTitle() {
        func title(_ path: String, _ text: String) -> String { NoteNaming.summary(VaultNote(path: path, text: text)).title }
        let id = "\(UUID().uuidString).md"
        XCTAssertEqual(title("Door.md", "![[Door.png]]\nFront door"), "Door")
        XCTAssertEqual(title("Front door.md", "![[Door.png]]\nFront door"), "Front door")
        XCTAssertEqual(title(id, "![[Door.png]]\n![](a%20b.jpg)\nFront door\nBlue"), "Front door")
        XCTAssertEqual(title(id, "![[Door.png]]"), "Door.png")
        XCTAssertEqual(NoteNaming.fileStem("![[Door.png]]\nFront door"), "Front door")
        XCTAssertEqual(NoteFrame(VaultNote(path: "Door.md", text: "![[Door.png]]\nFront door")).name, "Door")
        XCTAssertNil(NoteFrame(VaultNote(path: "Front door.md", text: "![[Door.png]]\nFront door")).name)
    }

    /// Opening a note and handing it back unchanged gives the same file.
    func testFrameKeepsTheFileAsItWas() {
        let properties = "---\ntags:\n  - FAV\n---\n"
        let texts = ["", "Hallway", "# Router\nHallway", properties, properties + "\n", properties + "\nHallway\n", properties + "Hallway", "---\na: b\n---",
                     "---\r\na: b\r\n---\r\n\r\nHallway\r\n", "---\n\nHallway\n---", "---\nnot properties\n---", "\n\nHallway", "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}\n"]
        for text in texts {
            for path in ["Router.md", "\(UUID().uuidString).md", "2 * 3.md"] {
                let frame = NoteFrame(VaultNote(path: path, text: text)), shown = frame.shown(text)
                XCTAssertEqual(Array(frame.file(shown).text.utf8), Array(text.utf8), text.debugDescription)
                XCTAssertFalse(shown.contains("a: b"), text.debugDescription)
                XCTAssertFalse(shown.contains("FAV"), text.debugDescription)
                // What is typed below comes back after the note is opened again.
                let typed = shown.isEmpty ? "more" : shown + "\nmore", more = frame.file(typed)
                XCTAssertTrue(more.text.hasSuffix("more"))
                XCTAssertEqual(frame.shown(more.text), typed, text.debugDescription)
            }
        }
    }

    func testEditingTheTitleMovesItIntoTheText() {
        let frame = NoteFrame(VaultNote(path: "Router.md", text: "---\na: b\n---\n\nHallway"))
        XCTAssertEqual(frame.shown("---\na: b\n---\n\nHallway"), "Router\nHallway")
        let same = frame.file("Router\nKitchen"), changed = frame.file("Routers\nHallway")
        XCTAssertTrue(same.named)
        XCTAssertEqual(same.text, "---\na: b\n---\n\nKitchen")
        XCTAssertFalse(changed.named)
        XCTAssertEqual(changed.text, "---\na: b\n---\n\nRouters\nHallway")
    }

    func testCardShowsWordsAndKeepsBoxes() {
        let note = VaultNote(path: "Shop.md", text: "- [ ] **Milk**\n* [x] ~~Eggs~~\n![[a.png]]\n- plain")
        XCTAssertEqual(NoteNaming.card(note), "Shop\n- [ ] Milk\n- [x] Eggs\n\u{2022} plain")
    }

    func testWindowsSafeArabicAndReservedNames() {
        XCTAssertEqual(NoteNaming.fileStem("## مرحبا: عالم / اختبار؟"), "مرحبا عالم اختبار؟")
        XCTAssertEqual(NoteNaming.fileStem("CON"), "_CON")
        XCTAssertEqual(NoteNaming.fileStem("  ...  "), nil)
        XCTAssertEqual(NoteNaming.fileStem("# " ), nil)
    }

    func testLinksFindTheirNote() {
        let notes = [VaultNote(path: "Work/Plan.md", text: ""), VaultNote(path: "Plan.md", text: ""), VaultNote(path: "Home/Router.md", text: "")]
        XCTAssertEqual(NoteNaming.linked("Plan", in: notes)?.path, "Plan.md")
        XCTAssertEqual(NoteNaming.linked("work/plan#Part|text", in: notes)?.path, "Work/Plan.md")
        XCTAssertEqual(NoteNaming.linked("Router.md", in: notes)?.path, "Home/Router.md")
        XCTAssertNil(NoteNaming.linked("_attachments/Router.pdf", in: notes))
        XCTAssertNil(NoteNaming.linked("#Part", in: notes))
    }

    func testCaseInsensitiveCollisionAndSuffix() {
        XCTAssertEqual(NoteNaming.availablePath(stem: "مرحبا", occupied: ["مَرْحَبَا.md", "مرحبا.MD", "مرحبا (2).md"]), "مرحبا (3).md")
        XCTAssertEqual(NoteNaming.availablePath(stem: "Hello", occupied: ["hello.md"]), "Hello (2).md")
    }
}
