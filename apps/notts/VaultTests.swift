import XCTest
import Foundation

/// A small WebDAV server in memory.
final class FakeServer: URLProtocol {
    static var files: [String: (data: Data, version: Int)] = [:]
    static var uploads = 0
    /// Written by someone else right before the next upload arrives.
    static var late: (path: String, text: String)?
    /// Refuses to move and delete.
    static var broken = false
    /// Like the real server behind Cloudflare: no tag after an upload, and W/ before the tag of a downloaded file.
    static var cloudflare = false
    private static let lock = NSLock()
    static func reset(_ texts: [String: String]) { lock.lock(); files = texts.mapValues { (Data($0.utf8), 1) }; uploads = 0; late = nil; broken = false; cloudflare = false; lock.unlock() }
    static func change(_ path: String, _ text: String) { lock.lock(); files[path] = (Data(text.utf8), (files[path]?.version ?? 0) + 1); lock.unlock() }
    static var texts: [String: String] { lock.lock(); defer { lock.unlock() }; return files.mapValues { String(decoding: $0.data, as: UTF8.self) } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "example.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }
    override func startLoading() {
        Self.lock.lock()
        let (status, headers, body) = answer()
        Self.lock.unlock()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    private func sent() -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[..<count])
        }
    }
    private func answer() -> (Int, [String: String], Data) {
        var path = String(request.url!.path.dropFirst("/vault".count))
        while path.hasPrefix("/") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        if request.httpMethod == "PUT", let late = Self.late {
            Self.files[late.path] = (Data(late.text.utf8), (Self.files[late.path]?.version ?? 0) + 1); Self.late = nil
        }
        let file = Self.files[path], tag = file.map { "\"v\($0.version)\"" }
        let match = request.value(forHTTPHeaderField: "If-Match")
        if let match, match != tag { return (412, [:], Data()) }
        switch request.httpMethod {
        case "GET", "HEAD":
            guard let file, let tag else { return (404, [:], Data()) }
            return (200, ["ETag": Self.cloudflare ? "W/" + tag : tag], request.httpMethod == "GET" ? file.data : Data())
        case "PUT":
            if file != nil, request.value(forHTTPHeaderField: "If-None-Match") == "*" { return (412, [:], Data()) }
            let version = (file?.version ?? 0) + 1
            Self.files[path] = (sent(), version); Self.uploads += 1
            return (201, Self.cloudflare ? [:] : ["ETag": "\"v\(version)\""], Data())
        case "DELETE":
            if Self.broken { return (500, [:], Data()) }
            Self.files = Self.files.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
            return (204, [:], Data())
        case "MOVE":
            if Self.broken { return (500, [:], Data()) }
            guard request.value(forHTTPHeaderField: "Overwrite") == "F", let to = request.value(forHTTPHeaderField: "Destination").flatMap(URL.init(string:)) else { return (400, [:], Data()) }
            let place = to.path.dropFirst("/vault".count).split(separator: "/").joined(separator: "/")
            if Self.files.keys.contains(where: { $0.hasPrefix(place + "/") }) { return (412, [:], Data()) }
            Self.files = Dictionary(uniqueKeysWithValues: Self.files.map { ($0.key.hasPrefix(path + "/") ? place + $0.key.dropFirst(path.count) : $0.key, $0.value) })
            return (204, [:], Data())
        case "MKCOL": return (405, [:], Data())
        case "PROPFIND":
            guard path.isEmpty || Self.files.keys.contains(where: { $0.hasPrefix(path + "/") }) else { return (404, [:], Data()) }
            return (207, [:], Data(listing(path).utf8))
        default: return (400, [:], Data())
        }
    }
    private func listing(_ directory: String) -> String {
        func entry(_ path: String, folder: Bool, tag: String?) -> String {
            let href = ("/vault/" + path + (folder && !path.isEmpty ? "/" : "")).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
            let properties = folder ? "<d:resourcetype><d:collection/></d:resourcetype>" : "<d:resourcetype/><d:getetag>\(tag ?? "")</d:getetag><d:getlastmodified>Sun, 27 Dec 2026 09:00:00 GMT</d:getlastmodified>"
            return "<d:response><d:href>\(href)</d:href><d:propstat><d:prop>\(properties)</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
        }
        var out = entry(directory, folder: true, tag: nil), folders = Set<String>()
        for (path, file) in Self.files where directory.isEmpty || path.hasPrefix(directory + "/") {
            let rest = directory.isEmpty ? path : String(path.dropFirst(directory.count + 1)), parts = rest.split(separator: "/")
            if parts.count == 1 { out += entry(path, folder: false, tag: "\"v\(file.version)\"") }
            else { folders.insert((directory.isEmpty ? "" : directory + "/") + parts[0]) }
        }
        for folder in folders { out += entry(folder, folder: true, tag: nil) }
        return "<d:multistatus xmlns:d=\"DAV:\">" + out + "</d:multistatus>"
    }
}

final class VaultTests: XCTestCase {
    private let server = VaultConfig(baseURL: URL(string: "https://example.invalid/vault/")!, username: "test")
    private func connected(_ files: [String: String]) -> (VaultStore, URL) {
        FakeServer.reset(files)
        DAVClient.protocols = [FakeServer.self]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { DAVClient.protocols = []; try? FileManager.default.removeItem(at: dir) }
        return (VaultStore(directory: dir), dir)
    }

    func testFirstSyncDownloadsEverythingWithFewWrites() async throws {
        var files: [String: String] = ["Work/_attachments/a.png": "not really"]
        for number in 1...150 { files["Work/Note \(number).md"] = "Text \(number)" }
        let (store, dir) = connected(files)
        try await store.sync(config: server, password: "test")
        let writes = await store.journalWrites
        XCTAssertLessThan(writes, 10)
        let saved = try await VaultStore(directory: dir).notes()
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: saved.map { ($0.path, $0.text) }), files.filter { $0.key.hasSuffix(".md") })
        XCTAssertEqual(FakeServer.uploads, 0)
        // Nothing changed, so the next one neither downloads nor writes.
        try await store.sync(config: server, password: "test")
        let after = await store.journalWrites
        XCTAssertEqual(after, writes)
        XCTAssertEqual(FakeServer.uploads, 0)
    }

    func testEditsReachTheServerAndNothingElseDoes() async throws {
        let (store, _) = connected(["a.md": "one", "b.md": "two"])
        try await store.sync(config: server, password: "test")
        let a = try await store.notes()[0]
        try await store.saveEditedText(id: a.id, text: "changed", titled: true)
        let id = UUID()
        try await store.saveCapture(VaultNote(id: id, path: "\(id.uuidString).md", text: "Milk\nEggs", titled: true))
        try await store.sync(config: server, password: "test")
        XCTAssertEqual(FakeServer.texts, ["a.md": "changed", "b.md": "two", "Milk.md": "Milk\nEggs"])
        XCTAssertEqual(FakeServer.uploads, 2)
    }

    /// The server's version arrives between two letters: neither text may be lost.
    func testServerChangeWhileTypingKeepsBothTexts() async throws {
        let (store, _) = connected(["a.md": "one"])
        try await store.sync(config: server, password: "test")
        let note = try await store.notes()[0]
        await store.setActiveCapture(note.id)
        FakeServer.change("a.md", "from the computer")
        try await store.sync(config: server, password: "test")
        let kept = try await store.notes().map(\.text)
        XCTAssertEqual(kept, ["one"])
        try await store.saveEditedText(id: note.id, text: "one from the iPhone")
        await store.setActiveCapture(nil)
        try await store.sync(config: server, password: "test")
        let texts = try await store.notes().map(\.text).sorted()
        XCTAssertEqual(texts, ["from the computer", "one from the iPhone"])
        XCTAssertEqual(FakeServer.texts.values.sorted(), texts)
        XCTAssertEqual(FakeServer.texts["a.md"], "from the computer")
    }

    /// The app's own upload is no change by someone else, however its tag comes back.
    func testOwnUploadsMakeNoConflictBehindCloudflare() async throws {
        let (store, _) = connected(["a.md": "one", Bookmarks.file: Self.windows])
        FakeServer.cloudflare = true
        func notes() -> [String: String] { FakeServer.texts.filter { $0.key.hasSuffix(".md") } }
        try await store.sync(config: server, password: "test")
        let id = try await store.notes()[0].id
        for text in ["one two", "one two three", "one two three four"] {
            try await store.saveEditedText(id: id, text: text)
            try await store.sync(config: server, password: "test")
            XCTAssertEqual(notes(), ["a.md": text])
        }
        // A real change by someone else still keeps both texts.
        FakeServer.change("a.md", "from the computer")
        try await store.saveEditedText(id: id, text: "from the iPhone")
        try await store.sync(config: server, password: "test")
        XCTAssertEqual(notes().values.sorted(), ["from the computer", "from the iPhone"])
        XCTAssertEqual(notes()["a.md"], "from the computer")
        // A note deleted right after its upload is deleted on the server too.
        try await store.saveEditedText(id: id, text: "last words")
        try await store.sync(config: server, password: "test")
        try await store.remove(id)
        try await store.sync(config: server, password: "test")
        XCTAssertEqual(notes(), ["a.md": "from the computer"])
        // Bookmarks are written with the tag they were read with.
        let result = try await store.syncBookmarks(["a.md"], since: nil, config: server, password: "test", device: "phone")
        XCTAssertEqual(result?.all.last, "a.md")
        XCTAssertEqual(try Bookmarks.read(Data(XCTUnwrap(FakeServer.texts[Bookmarks.file]).utf8)).last, "a.md")
    }
    /// A tag that an older version saved with W/, and an edit before the first sync of this one.
    func testTagsSavedByOlderVersionsMakeNoConflict() async throws {
        let (first, dir) = connected(["a.md": "one"])
        try await first.sync(config: server, password: "test")
        let id = try await first.notes()[0].id
        let file = dir.appendingPathComponent("journal.json"), saved = try String(contentsOf: file, encoding: .utf8)
        let old = saved.replacingOccurrences(of: "\\\"v1\\\"", with: "W/\\\"v1\\\"")
        XCTAssertNotEqual(old, saved)
        try Data(old.utf8).write(to: file)
        let store = VaultStore(directory: dir)
        try await store.saveEditedText(id: id, text: "one two")
        try await store.sync(config: server, password: "test")
        XCTAssertEqual(FakeServer.texts, ["a.md": "one two"])
    }

    private func vault(_ folder: String, user: String = "test") -> VaultConfig {
        VaultConfig(baseURL: URL(string: "https://example.invalid/vault" + folder)!, username: user)
    }
    /// Into a folder of the vault and back out: every edit reaches the server and shared notes stay the same notes.
    func testNewAddressKeepsSharedNotesAndLosesNothing() async throws {
        let (store, dir) = connected(["Work/a.md": "a", "Work/_attachments/p.png": "picture", "Other/b.md": "b", "Workshop/c.md": "c"])
        try await store.sync(config: server, password: "test")
        var notes = try await store.notes()
        let a = try XCTUnwrap(notes.first { $0.path == "Work/a.md" }), b = try XCTUnwrap(notes.first { $0.path == "Other/b.md" })
        try await store.saveEditedText(id: a.id, text: "a edited")
        try await store.saveEditedText(id: b.id, text: "b edited")
        let same = try await store.follow(server, password: "test")
        XCTAssertNil(same)

        let move = try await store.follow(vault("/Work"), password: "test")
        XCTAssertNotNil(move)
        try await store.sync(config: vault("/Work"), password: "test")
        let expected = ["Work/a.md": "a edited", "Work/_attachments/p.png": "picture", "Other/b.md": "b edited", "Workshop/c.md": "c"]
        XCTAssertEqual(FakeServer.texts, expected)
        XCTAssertEqual(FakeServer.uploads, 2)
        notes = try await VaultStore(directory: dir).notes()
        XCTAssertEqual(notes, [VaultNote(id: a.id, path: "a.md", text: "a edited")])
        let picture = try await store.attachment("_attachments/p.png")
        XCTAssertEqual(picture, Data("picture".utf8))

        _ = try await store.follow(server, password: "test")
        try await store.sync(config: server, password: "test")
        notes = try await store.notes()
        XCTAssertEqual(notes.first { $0.id == a.id }?.path, "Work/a.md")
        XCTAssertEqual(Set(notes.map(\.path)), ["Work/a.md", "Other/b.md", "Workshop/c.md"])
        XCTAssertEqual(FakeServer.texts, expected)
        XCTAssertEqual(FakeServer.uploads, 2)
    }
    /// Settings as the Windows app itself wrote them.
    private static let windows = #"""
    {"format":"plainva-profile","version":2,"capabilities":{"version":1,"accountProjection":"canonical-logical-v1","oauthBoundary":"installation-local-v1"},"rev":0,"updatedAt":"2026-12-28T02:17:02.019Z","deviceId":"pc-1","values":{"bookmarkFolders":["Work"],"bookmarks":["Milk.md","_attachments/Door.png","Work/رحلة.md"],"folderTemplates":[{"folder":"Work","template":"Templates/Ünï \"x\".md"}],"futureSetting":{"big":1766880000000,"none":null,"on":false,"ratio":0.1}},"entries":{"bookmarkFolders":{"value":["Work"],"rev":0,"updatedAt":"2026-12-28T02:17:02.019Z","deviceId":"pc-1"},"bookmarks":{"value":["Milk.md","_attachments/Door.png","Work/رحلة.md"],"rev":0,"updatedAt":"2026-12-28T02:17:02.019Z","deviceId":"pc-1"},"folderTemplates":{"value":[{"folder":"Work","template":"Templates/Ünï \"x\".md"}],"rev":0,"updatedAt":"2026-12-28T02:17:02.019Z","deviceId":"pc-1"},"futureSetting":{"value":{"big":1766880000000,"none":null,"on":false,"ratio":0.1},"rev":0,"updatedAt":"2026-12-28T02:17:02.019Z","deviceId":"pc-1"}}}
    """#
    private func json(_ text: String) throws -> NSDictionary { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary) }

    func testBookmarksMerge() {
        func merged(_ local: [String], _ remote: [String], _ synced: [String]?) -> [String] { Bookmarks.merge(local, remote, since: synced) }
        XCTAssertEqual(merged(["a", "b"], ["c", "b"], nil), ["c", "b", "a"])        // the first time nothing is lost
        XCTAssertEqual(merged(["a"], [], nil), ["a"])
        XCTAssertEqual(merged(["a", "b"], ["b"], ["a", "b"]), ["b"])                // removed there
        XCTAssertEqual(merged(["b"], ["a", "b"], ["a", "b"]), ["b"])                // removed here
        XCTAssertEqual(merged([], ["a", "b"], ["a", "b"]), [])
        XCTAssertEqual(merged(["b", "a"], ["a", "b"], ["a", "b"]), ["b", "a"])      // sorted here
        XCTAssertEqual(merged(["a", "b"], ["b", "a"], ["a", "b"]), ["b", "a"])      // sorted there
        XCTAssertEqual(merged(["b", "x"], ["a", "b", "y"], ["a", "b"]), ["b", "y", "x"])
        XCTAssertEqual(merged(["new", "b"], ["b", "a"], ["a", "b"]), ["b", "new"])  // renamed here, sorted there
    }
    /// Everything else in the file of the Windows app stays as it was.
    func testBookmarksChangeNothingElseInTheSettings() throws {
        let old = try json(Self.windows), data = Data(Self.windows.utf8)
        XCTAssertEqual(try Bookmarks.read(data), ["Milk.md", "_attachments/Door.png", "Work/رحلة.md"])
        func check(_ new: Data, _ paths: [String], rev: Int) throws {
            XCTAssertEqual(try Bookmarks.read(new), paths)
            let all = try json(String(decoding: new, as: UTF8.self))
            for part in ["values", "entries"] {
                let before = NSMutableDictionary(dictionary: try XCTUnwrap(old[part] as? NSDictionary)), after = NSMutableDictionary(dictionary: try XCTUnwrap(all[part] as? NSDictionary))
                before.removeObject(forKey: "bookmarks"); after.removeObject(forKey: "bookmarks")
                XCTAssertEqual(before, after)
            }
            for key in ["format", "version", "capabilities"] { XCTAssertEqual(old[key] as? NSObject, all[key] as? NSObject) }
            let entry = try XCTUnwrap((all["entries"] as? [String: Any])?["bookmarks"] as? [String: Any])
            XCTAssertEqual(entry["rev"] as? Int, rev); XCTAssertEqual(all["rev"] as? Int, rev)
            XCTAssertEqual(entry["deviceId"] as? String, "phone")
            XCTAssertEqual(entry["updatedAt"] as? String, "2027-01-15T08:00:00.000Z")
            XCTAssertEqual(entry["deleted"] as? Bool, paths.isEmpty ? true : nil)
            XCTAssertEqual((all["values"] as? [String: Any])?["bookmarks"] as? [String], paths.isEmpty ? nil : paths)
        }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try Bookmarks.write(["Work/رحلة.md", "A & B/\"c\".md"], into: data, device: "phone", at: date)
        try check(first, ["Work/رحلة.md", "A & B/\"c\".md"], rev: 1)
        try check(Bookmarks.write([], into: first, device: "phone", at: date), [], rev: 2)
        for bad in ["", "{}", "[1]", Self.windows.replacingOccurrences(of: "plainva-profile", with: "other"), Self.windows.replacingOccurrences(of: "\"version\":2", with: "\"version\":3")] {
            XCTAssertThrowsError(try Bookmarks.read(Data(bad.utf8)))
            XCTAssertThrowsError(try Bookmarks.write(["a.md"], into: Data(bad.utf8), device: "phone"))
        }
    }
    func testBookmarksGoBothWays() async throws {
        let (store, _) = connected(["Milk.md": "Milk", "Old.md": "Old"])
        try await store.sync(config: server, password: "test")
        func sync(_ local: [String], _ synced: [String]?) async throws -> (all: [String], synced: [String])? {
            try await store.syncBookmarks(local, since: synced, config: server, password: "test", device: "phone")
        }
        func onServer() throws -> [String] { try Bookmarks.read(Data(XCTUnwrap(FakeServer.texts[Bookmarks.file]).utf8)) }
        // Without the file of the Windows app nothing is written.
        var result = try await sync(["Old.md"], nil)
        XCTAssertNil(result)
        XCTAssertNil(FakeServer.texts[Bookmarks.file])
        FakeServer.change(Bookmarks.file, Self.windows)
        let windows = ["Milk.md", "_attachments/Door.png", "Work/رحلة.md"]
        result = try await sync(["Old.md", "Milk.md"], nil)
        XCTAssertEqual(result?.all, windows + ["Old.md"]); XCTAssertEqual(result?.synced, windows + ["Old.md"])
        XCTAssertEqual(try onServer(), windows + ["Old.md"])
        // The same on both sides: nothing to upload.
        let uploads = FakeServer.uploads
        result = try await sync(windows + ["Old.md"], windows + ["Old.md"])
        XCTAssertEqual(result?.all, windows + ["Old.md"]); XCTAssertEqual(FakeServer.uploads, uploads)
        // The Windows app changes the list between reading and writing: both changes stay.
        let there = try Bookmarks.write(["Milk.md", "Old.md", "Theirs.md"], into: Data(XCTUnwrap(FakeServer.texts[Bookmarks.file]).utf8), device: "pc")
        FakeServer.late = (Bookmarks.file, String(decoding: there, as: UTF8.self))
        result = try await sync(windows, windows + ["Old.md"])
        XCTAssertEqual(result?.all, ["Milk.md", "Theirs.md"]); XCTAssertEqual(try onServer(), ["Milk.md", "Theirs.md"])
        // A new note has no name on the server yet. Its bookmark waits for it.
        let id = UUID()
        try await store.saveCapture(VaultNote(id: id, path: "\(id.uuidString).md", text: "Eggs"))
        result = try await sync(["Milk.md", "Theirs.md", "\(id.uuidString).md"], ["Milk.md", "Theirs.md"])
        XCTAssertEqual(result?.all, ["Milk.md", "Theirs.md", "\(id.uuidString).md"]); XCTAssertEqual(result?.synced, ["Milk.md", "Theirs.md"])
        XCTAssertEqual(try onServer(), ["Milk.md", "Theirs.md"])
        try await store.sync(config: server, password: "test")
        result = try await sync(["Milk.md", "Theirs.md", "Eggs.md"], ["Milk.md", "Theirs.md"])
        XCTAssertEqual(try onServer(), ["Milk.md", "Theirs.md", "Eggs.md"])
        // A file nobody can read is left alone.
        FakeServer.change(Bookmarks.file, "{ broken")
        do { _ = try await sync([], ["Milk.md"]); XCTFail("read a broken file") } catch { }
        XCTAssertEqual(FakeServer.texts[Bookmarks.file], "{ broken")
    }
    func testFolderNames() {
        for good in ["Work", "عمل", "A & B (2)", "v1.2"] { XCTAssertTrue(NoteNaming.isFolderName(good), good) }
        for bad in ["", ".hidden", "a/b", "a:b", "what?", "end."] { XCTAssertFalse(NoteNaming.isFolderName(bad), bad) }
        XCTAssertEqual(NoteNaming.following("A/x.md", from: "A", to: "B/A"), "B/A/x.md")
        XCTAssertEqual(NoteNaming.following("AB/x.md", from: "A", to: "B"), "AB/x.md")
        XCTAssertNil(NoteNaming.following("A/x.md", from: "A", to: nil))
    }
    func testFolderIsRenamedMovedAndDeletedWithAllThatIsInIt() async throws {
        let start = ["Top.md": "Top", "Work/Budget.md": "Budget", "Work/Sub/رحلة.md": "رحلة", "Work/_attachments/a.png": "picture", "Works/Other.md": "Other", "Home/Plan.md": "Plan"]
        let (store, dir) = connected(start)
        try await store.sync(config: server, password: "test")
        let before = try await store.notes()
        func change(_ from: String, _ to: String?, _ confirmed: [String] = []) async throws {
            try await store.changeFolder(from, to: to, confirmed: Set(confirmed), config: server, password: "test")
        }
        func refused(_ from: String, _ to: String?, _ confirmed: [String] = [], line: UInt = #line) async throws {
            let files = FakeServer.texts, notes = try await store.notes()
            do { try await change(from, to, confirmed); XCTFail("not refused", line: line) } catch { }
            let after = try await store.notes()
            XCTAssertEqual(FakeServer.texts, files, line: line); XCTAssertEqual(after, notes, line: line)
        }
        func same(line: UInt = #line) async throws {
            let saved = try await VaultStore(directory: dir).notes()
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: saved.map { ($0.path, $0.text) }), FakeServer.texts.filter { $0.key.hasSuffix(".md") }, line: line)
        }
        // An edit that is not on the server yet goes along.
        let budget = try XCTUnwrap(before.first { $0.path == "Work/Budget.md" })
        try await store.saveEditedText(id: budget.id, text: "Budget 2")
        try await change("Work", "عمل")
        XCTAssertEqual(Set(FakeServer.texts.keys), ["Top.md", "عمل/Budget.md", "عمل/Sub/رحلة.md", "عمل/_attachments/a.png", "Works/Other.md", "Home/Plan.md"])
        var notes = try await store.notes()
        XCTAssertEqual(notes.first { $0.id == budget.id }?.path, "عمل/Budget.md")
        XCTAssertEqual(Set(notes.map(\.id)), Set(before.map(\.id)))
        for note in notes where note.id != budget.id { XCTAssertEqual(note.modified, before.first { $0.id == note.id }?.modified) }
        let picture = try await store.attachment("عمل/_attachments/a.png")
        XCTAssertEqual(picture, Data("picture".utf8))
        // Only the edit is uploaded.
        try await store.sync(config: server, password: "test")
        XCTAssertEqual(FakeServer.uploads, 1); XCTAssertEqual(FakeServer.texts["عمل/Budget.md"], "Budget 2")
        try await same()
        let folders = try await store.folders()
        XCTAssertFalse(folders.contains("Work"))
        // Another folder of that name, itself, a hidden one, and a server that says no.
        try await refused("عمل", "Home"); try await refused("عمل", "home"); try await refused("عمل", "عمل/Sub/عمل"); try await refused("عمل", ".x")
        FakeServer.broken = true
        try await refused("عمل", "New"); try await refused("Home", nil, ["Home/Plan.md"])
        FakeServer.broken = false
        // Only the capitals differ.
        try await change("Home", "home")
        try await change("عمل", "home/عمل")
        XCTAssertEqual(FakeServer.texts["home/عمل/Sub/رحلة.md"], "رحلة")
        try await store.sync(config: server, password: "test")
        XCTAssertEqual(FakeServer.uploads, 1)
        try await same()
        // A file that came in after the question stops the deletion.
        let files = try await store.files(in: "home")
        XCTAssertEqual(files.count, 4)
        FakeServer.change("home/New.md", "New")
        try await refused("home", nil, files)
        try await store.sync(config: server, password: "test")
        let all = try await store.files(in: "home")
        try await change("home", nil, all)
        XCTAssertEqual(FakeServer.texts, ["Top.md": "Top", "Works/Other.md": "Other"])
        try await store.sync(config: server, password: "test")
        try await same()
        notes = try await store.notes()
        XCTAssertEqual(notes.map(\.path), ["Top.md", "Works/Other.md"])
        let gone = try await store.attachment("home/عمل/_attachments/a.png")
        XCTAssertNil(gone); XCTAssertEqual(FakeServer.uploads, 1)
    }
    func testFolderWithoutAServer() async throws {
        let (store, _) = connected([:])
        try await store.save(VaultNote(path: "A/One.md", text: "One"))
        try await store.changeFolder("A", to: "B", config: nil, password: "")
        var paths = try await store.notes().map(\.path)
        XCTAssertEqual(paths, ["B/One.md"])
        try await store.changeFolder("B", to: nil, confirmed: ["B/One.md"], config: nil, password: "")
        paths = try await store.notes().map(\.path)
        XCTAssertEqual(paths, [])
    }
    func testKnowsWhetherSomethingIsUnsent() async throws {
        let (store, _) = connected(["a.md": "a", "b.md": "b"])
        func unsent() async throws -> Bool { try await store.hasUnsent() }
        try await store.sync(config: server, password: "test")
        var waits = try await unsent()
        XCTAssertFalse(waits)
        let notes = try await store.notes()
        let a = try XCTUnwrap(notes.first { $0.path == "a.md" }), b = try XCTUnwrap(notes.first { $0.path == "b.md" })
        try await store.saveEditedText(id: a.id, text: "a edited")
        waits = try await unsent()
        XCTAssertTrue(waits)
        try await store.sync(config: server, password: "test")
        try await store.remove(b.id)
        waits = try await unsent()
        XCTAssertTrue(waits)
        try await store.sync(config: server, password: "test")
        waits = try await unsent()
        XCTAssertFalse(waits)
        XCTAssertEqual(FakeServer.texts, ["a.md": "a edited"])
    }
    func testWrongAddressOrUnsentEditsChangeNothing() async throws {
        let (store, _) = connected(["Work/a.md": "a", "b.md": "b"])
        try await store.sync(config: server, password: "test")
        let before = try await store.notes()
        do { _ = try await store.follow(vault("/Wrok"), password: "test"); XCTFail("missing folder accepted") }
        catch VaultError.http(404) { }
        let after = try await store.notes()
        XCTAssertEqual(after, before)
        // Another user's vault: the edit can't be uploaded with this password, so the switch waits.
        let b = try XCTUnwrap(before.first { $0.path == "b.md" })
        try await store.saveEditedText(id: b.id, text: "b edited")
        do { _ = try await store.follow(vault("/", user: "other"), password: "test"); XCTFail("unsent edit dropped") }
        catch VaultError.unsent { }
        try await store.sync(config: server, password: "test")
        XCTAssertEqual(FakeServer.texts, ["Work/a.md": "a", "b.md": "b edited"])
        _ = try await store.follow(vault("/", user: "other"), password: "test")
        let cleared = try await store.notes()
        XCTAssertEqual(cleared, [])
        XCTAssertEqual(FakeServer.texts, ["Work/a.md": "a", "b.md": "b edited"])
    }
    func testFoldersFollowTheAddress() {
        let inside = VaultMove(from: vault(""), to: vault("/Work/")), outside = VaultMove(from: vault("/Work"), to: vault("/"))
        XCTAssertEqual(inside.folder("Work"), "")
        XCTAssertEqual(inside.folder("Work/Trips"), "Trips")
        XCTAssertNil(inside.folder("Workshop"))
        XCTAssertNil(inside.folder(""))
        XCTAssertNil(inside.file("Work"))
        XCTAssertEqual(outside.folder(""), "Work")
        XCTAssertEqual(outside.file("a.md"), "Work/a.md")
        XCTAssertEqual(VaultMove(from: vault(""), to: vault("/")).file("a.md"), "a.md")
        XCTAssertNil(VaultMove(from: vault("/Work"), to: vault("/Other")).file("a.md"))
        XCTAssertFalse(VaultMove(from: vault(""), to: vault("", user: "other")).sameServer)
    }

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

    func testNewNoteIsNamedInsideItsFolder() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VaultStore(directory: dir)
        let id = UUID(), moved = UUID()
        try await store.saveCapture(VaultNote(id: id, path: "Work/Trips/\(id.uuidString).md", text: "# Lisbon"))
        try await store.saveCapture(VaultNote(id: moved, path: "\(moved.uuidString).md", text: "Budget"))
        try await store.move(id: moved, to: "Work")
        let folders = try await store.folders()
        XCTAssertEqual(folders, ["Work", "Work/Trips"])
        try await store.prepareCaptureNames(remotePaths: ["Lisbon.md", "Work/Trips/lisbon.md"], excluding: [])
        let paths = try await VaultStore(directory: dir).notes().map(\.path)
        XCTAssertEqual(paths, ["Work/Budget.md", "Work/Trips/Lisbon (2).md"])
        do {
            try await store.saveCapture(VaultNote(path: "../\(UUID().uuidString).md", text: "x"))
            XCTFail("unsafe folder accepted")
        } catch { }
    }

    func testMoveKeepsTheNoteAndNeverReplacesAnother() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VaultStore(directory: dir)
        let note = VaultNote(path: "Inbox/Plan.md", text: "mine"), other = VaultNote(path: "Work/plan.md", text: "other")
        try await store.save(note)
        try await store.save(other)
        try await store.updateFolders(["Work", "Empty", "Work/_attachments", "_attachments"])
        try await store.move(id: note.id, to: "Work")
        let notes = try await VaultStore(directory: dir).notes()
        XCTAssertEqual(Set(notes.map(\.path)), ["Work/Plan (2).md", "Work/plan.md"])
        XCTAssertTrue(notes.contains(other))
        XCTAssertEqual(notes.first { $0.id == note.id }?.text, "mine")
        let folders = try await store.folders()
        XCTAssertEqual(folders, ["Empty", "Work"])
        do {
            try await store.move(id: note.id, to: "../outside")
            XCTFail("unsafe folder accepted")
        } catch { }
        try await store.move(id: note.id, to: "")
        let path = try await store.notes().first { $0.id == note.id }?.path
        XCTAssertEqual(path, "Plan (2).md")
    }

    /// The server still has the file until the next sync, so going back must not look like a second, new file.
    func testMovingAwayAndBackKeepsTheServerVersion() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID(), journal = dir.appendingPathComponent("journal.json")
        let json = "{\"notes\":[{\"note\":{\"id\":\"\(id.uuidString)\",\"path\":\"Inbox/a.md\",\"text\":\"x\"},\"etag\":\"v1\",\"dirty\":false,\"revision\":\"\(UUID().uuidString)\"}],\"attachments\":[],\"deletions\":[]}"
        try Data(json.utf8).write(to: journal)
        func saved() throws -> (etag: String?, deletions: [String]) {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any]
            let notes = object?["notes"] as? [[String: Any]], deletions = object?["deletions"] as? [[String: Any]]
            return (notes?.first?["etag"] as? String, (deletions ?? []).compactMap { $0["path"] as? String })
        }
        let store = VaultStore(directory: dir)
        try await store.move(id: id, to: "Work")
        let away = try saved()
        XCTAssertNil(away.etag)
        XCTAssertEqual(away.deletions, ["Inbox/a.md"])
        try await store.move(id: id, to: "Inbox")
        let back = try saved()
        XCTAssertEqual(back.etag, "v1")
        XCTAssertEqual(back.deletions, [])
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

    func testLinksFindTheirFileTheWayObsidianDoes() {
        let paths = ["Obsidian/_attachments/Door.png", "Obsidian/_attachments/a/Bill.pdf", "joplin/صورة.jpg", "Top.png", "Obsidian/Trip/Map 1.png"]
        func find(_ link: String, _ note: String) -> String? { AttachmentLookup.path(link, from: note, in: paths) }
        XCTAssertEqual(find("Door.png", "Obsidian/Home.md"), "Obsidian/_attachments/Door.png")
        XCTAssertEqual(find("door.PNG|300", "Home.md"), "Obsidian/_attachments/Door.png")
        XCTAssertEqual(find("_attachments/a/Bill.pdf|Bill.pdf", "Obsidian/Home.md"), "Obsidian/_attachments/a/Bill.pdf")
        XCTAssertEqual(find("Bill.pdf#page=2", "joplin/Home.md"), "Obsidian/_attachments/a/Bill.pdf")
        XCTAssertEqual(find("../Top.png", "joplin/Home.md"), "Top.png")
        XCTAssertEqual(find("../../../Top.png", "joplin/Home.md"), "Top.png")
        XCTAssertEqual(find("Map%201.png", "Obsidian/Trip/Day.md"), "Obsidian/Trip/Map 1.png")
        XCTAssertEqual(find("صورة.jpg", "Obsidian/Home.md"), "joplin/صورة.jpg")
        XCTAssertNil(find("oor.png", "Obsidian/Home.md"))
        XCTAssertNil(find("https://example.com/Door.png", "Obsidian/Home.md"))
        XCTAssertNil(find("Missing.png", "Obsidian/Home.md"))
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
