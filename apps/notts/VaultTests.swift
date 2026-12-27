import XCTest
import Foundation

final class VaultTests: XCTestCase {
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
