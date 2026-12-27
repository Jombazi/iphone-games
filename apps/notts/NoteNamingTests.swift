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
        XCTAssertEqual(NoteNaming.preview(VaultNote(path: "Car service.md", text: "# Car: service\n\n- [ ] Ask about **brakes**\n![[_attachments/x/Bill.pdf|Bill.pdf]]")), "Ask about brakes Bill.pdf")
        XCTAssertEqual(NoteNaming.preview(VaultNote(path: "Existing.md", text: "Other\nbody")), "Other body")
        XCTAssertEqual(NoteNaming.preview(VaultNote(path: "\(UUID().uuidString).md", text: "Only a title")), "")
    }

    func testWindowsSafeArabicAndReservedNames() {
        XCTAssertEqual(NoteNaming.fileStem("## مرحبا: عالم / اختبار؟"), "مرحبا عالم اختبار؟")
        XCTAssertEqual(NoteNaming.fileStem("CON"), "_CON")
        XCTAssertEqual(NoteNaming.fileStem("  ...  "), nil)
        XCTAssertEqual(NoteNaming.fileStem("# " ), nil)
    }

    func testCaseInsensitiveCollisionAndSuffix() {
        XCTAssertEqual(NoteNaming.availablePath(stem: "مرحبا", occupied: ["مَرْحَبَا.md", "مرحبا.MD", "مرحبا (2).md"]), "مرحبا (3).md")
        XCTAssertEqual(NoteNaming.availablePath(stem: "Hello", occupied: ["hello.md"]), "Hello (2).md")
    }
}
