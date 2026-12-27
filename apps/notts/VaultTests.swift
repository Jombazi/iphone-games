import XCTest
import Foundation

final class VaultTests: XCTestCase {
    func testCaptureTitleSurvivesReopenAndAvoidsRemoteCollision() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let original = VaultNote(id: id, path: "\(id.uuidString).md", text: "# Hello\nbody")
        try await VaultStore(directory: dir).saveCapture(original)
        let store = VaultStore(directory: dir)
        try await store.prepareCaptureNames(remotePaths: ["HELLO.md"], excluding: [id])
        let excluded = try await store.notes()
        XCTAssertEqual(excluded, [original])
        try await store.prepareCaptureNames(remotePaths: ["HELLO.md"], excluding: [])
        let named = try await store.notes()
        XCTAssertEqual(named.first?.path, "Hello (2).md")
        XCTAssertEqual(named.first?.id, id)
        try await store.saveEditedText(id: id, text: "# Changed\nbody")
        try await store.prepareCaptureNames(remotePaths: [], excluding: [])
        let edited = try await store.notes()
        XCTAssertEqual(edited.first?.path, "Hello (2).md")
        XCTAssertEqual(edited.first?.text, "# Changed\nbody")
    }

    func testManualRenameAndLegacyUUIDRemainUntouched() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VaultStore(directory: dir)
        let oldID = UUID(), newID = UUID()
        let old = VaultNote(id: oldID, path: "\(oldID.uuidString).md", text: "Legacy")
        let capture = VaultNote(id: newID, path: "\(newID.uuidString).md", text: "New")
        try await store.save(old)
        try await store.saveCapture(capture)
        try await store.save(VaultNote(id: newID, path: "Manual.md", text: "New"))
        try await store.prepareCaptureNames(remotePaths: [], excluding: [])
        try await store.saveEditedText(id: newID, text: "Manual content changed")
        let notes = try await VaultStore(directory: dir).notes()
        XCTAssertTrue(notes.contains(old))
        XCTAssertTrue(notes.contains(VaultNote(id: newID, path: "Manual.md", text: "Manual content changed")))
    }

    func testCaptureOpenedDuringSyncPreparationStaysUnnamed() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VaultStore(directory: dir)
        let id = UUID()
        let note = VaultNote(id: id, path: "\(id.uuidString).md", text: "Typing")
        try await store.saveCapture(note)
        await store.setActiveCapture(id)
        try await store.prepareCaptureNames(remotePaths: [], excluding: [])
        let whileActive = try await store.notes()
        XCTAssertEqual(whileActive, [note])
        await store.setActiveCapture(nil)
        try await store.prepareCaptureNames(remotePaths: [], excluding: [])
        let complete = try await store.notes()
        XCTAssertEqual(complete.first?.path, "Typing.md")
    }

    func testCaseInsensitiveDuplicateIsRejected() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VaultStore(directory: dir)
        try await store.save(VaultNote(path: "Note.md", text: "one"))
        do {
            try await store.save(VaultNote(path: "note.MD", text: "two"))
            XCTFail("case-insensitive duplicate accepted")
        } catch VaultError.duplicatePath { } catch { XCTFail("unexpected error: \(error)") }
    }

    func testExplicitRenameToSameUUIDCancelsAutomaticNaming() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VaultStore(directory: dir)
        let id = UUID()
        let note = VaultNote(id: id, path: "\(id.uuidString).md", text: "Not a filename")
        try await store.saveCapture(note)
        try await store.rename(id: id, path: note.path)
        try await store.prepareCaptureNames(remotePaths: [], excluding: [])
        let notes = try await store.notes()
        XCTAssertEqual(notes, [note])
    }

    func testNamespacedDAVListingAndForeignHrefRejection() throws {
        let root = URL(string: "https://example.invalid/vault/")!
        let selfEntry = "<x:response><x:href>/vault/</x:href><x:propstat><x:prop><x:resourcetype><x:collection/></x:resourcetype></x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response>"
        func document(_ entry: String) -> Data {
            Data(("<x:multistatus xmlns:x=\"DAV:\">" + selfEntry + entry + "</x:multistatus>").utf8)
        }
        let file = "<x:response><x:href>/vault/a.md</x:href><x:propstat><x:prop><x:getetag>&quot;v1&quot;</x:getetag><x:resourcetype/></x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response>"
        let items = try DAVParser(root: root, directory: "").parse(document(file))
        XCTAssertEqual(items.first?.path, "a.md")
        XCTAssertEqual(items.first?.etag, "\"v1\"")
        XCTAssertNil(items.first?.modified)
        let dated = file.replacingOccurrences(of: "<x:resourcetype/>", with: "<x:getlastmodified>Sun, 27 Dec 2026 09:00:00 GMT</x:getlastmodified><x:resourcetype/>")
        XCTAssertEqual(try DAVParser(root: root, directory: "").parse(document(dated)).first?.modified, Date(timeIntervalSince1970: 1_798_362_000))
        let foreign = file.replacingOccurrences(of: "/vault/a.md", with: "https://evil.invalid/vault/a.md")
        XCTAssertThrowsError(try DAVParser(root: root, directory: "").parse(document(foreign)))
        let traversal = file.replacingOccurrences(of: "/vault/a.md", with: "/vault/%2e%2e/a.md")
        XCTAssertThrowsError(try DAVParser(root: root, directory: "").parse(document(traversal)))
        XCTAssertThrowsError(try DAVParser(root: root, directory: "").parse(document(selfEntry)))
    }

    func testJournalSurvivesReopenAndRenameKeepsIdentity() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = VaultStore(directory: dir)
        let note = VaultNote(path: "folder/one.md", text: "مرحبا")
        try await first.save(note)
        try await first.save(VaultNote(id: note.id, path: "folder/two.md", text: note.text))
        let reopened = VaultStore(directory: dir)
        let notes = try await reopened.notes()
        XCTAssertEqual(notes, [VaultNote(id: note.id, path: "folder/two.md", text: note.text)])
    }

    func testAttachmentsSurviveReopenAndTraversalIsRejected() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = VaultStore(directory: dir)
        let data = Data([0, 255, 17])
        try await first.saveAttachment(data, at: "_attachments/image.png")
        let reopened = VaultStore(directory: dir)
        let result = try await reopened.attachment("_attachments/image.png")
        XCTAssertEqual(result, data)
        do {
            try await reopened.saveAttachment(data, at: "../outside")
            XCTFail("unsafe path accepted")
        } catch { }
    }

    func testExistingUnboundCacheCannotBeUploadedToAConfiguredVault() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let json = """
        {"notes":[{"note":{"id":"\(id)","path":"old.md","text":"cached"},"etag":"\\\"old\\\"","dirty":true,"revision":"\(UUID().uuidString)"}],"attachments":[],"deletions":[]}
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("journal.json"))
        let store = VaultStore(directory: dir)
        do {
            try await store.sync(config: VaultConfig(baseURL: URL(string: "https://example.invalid/vault/")!, username: "test"), password: "test")
            XCTFail("unbound existing cache accepted")
        } catch VaultError.unboundCache { } catch { XCTFail("unexpected error: \(error)") }
        let notes = try await store.notes()
        XCTAssertEqual(notes.first?.text, "cached")
    }

    /// Old journals have no dates. A server date fills them in without marking anything for upload.
    func testServerDatesReachOnlyNotesWithoutLocalEdits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func record(_ path: String, dirty: Bool) -> String {
            "{\"note\":{\"id\":\"\(UUID().uuidString)\",\"path\":\"\(path)\",\"text\":\"x\"},\"etag\":\"v1\",\"dirty\":\(dirty),\"revision\":\"\(UUID().uuidString)\"}"
        }
        let journal = dir.appendingPathComponent("journal.json")
        try Data("{\"notes\":[\(record("clean.md", dirty: false)),\(record("edited.md", dirty: true))],\"attachments\":[],\"deletions\":[]}".utf8).write(to: journal)
        let date = Date(timeIntervalSince1970: 1_798_362_000)
        try await VaultStore(directory: dir).updateDates(["clean.md": date, "edited.md": date])
        let notes = try await VaultStore(directory: dir).notes()
        XCTAssertEqual(notes.map(\.modified), [date, nil])
        let saved = try String(contentsOf: journal, encoding: .utf8)
        XCTAssertEqual(saved.components(separatedBy: "\"dirty\":true").count, 2)
    }

    func testDuplicatePathsCannotDestroyAnotherNote() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VaultStore(directory: dir)
        let first = VaultNote(path: "a.md", text: "first")
        try await store.save(first)
        do {
            try await store.save(VaultNote(path: "a.md", text: "second"))
            XCTFail("duplicate path accepted")
        } catch { }
        let result = try await store.notes()
        XCTAssertEqual(result, [first])
    }
}
