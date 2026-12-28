import Foundation
import UIKit

/// A small WebDAV server inside the app of the UI tests. Its files lie in a folder the tests can read and change.
/// Like the real one behind Cloudflare it gives no tag after an upload, and puts W/ before the tag of a downloaded file.
final class TestServer: URLProtocol {
    static let address = "https://example.invalid/vault"
    private static var root = URL(fileURLWithPath: "/")
    private static let lock = NSLock()
    /// With NOTTS_HOLD, uploads fail like without a connection for as long as the app is on screen.
    private static var holds = false
    private static func hold(_ on: Bool) { lock.lock(); holds = on; lock.unlock() }

    /// NOTTS_SERVER is the folder. The interval is long, so nothing arrives by waiting.
    static func start() -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["NOTTS_SERVER"] else { return false }
        root = URL(fileURLWithPath: folder, isDirectory: true)
        UserDefaults.standard.set(900.0, forKey: "syncSeconds")
        UserDefaults.standard.set(environment["NOTTS_PULL"] != "NO", forKey: "syncPull")
        DAVClient.protocols = [TestServer.self]
        if environment["NOTTS_HOLD"] == "YES" {
            holds = true
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in hold(true) }
            NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { _ in hold(false) }
        }
        return true
    }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "example.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { }
    override func startLoading() {
        Self.lock.lock()
        let held = Self.holds && request.httpMethod == "PUT"
        let (status, headers, body) = held ? (0, [:], Data()) : answer()
        Self.lock.unlock()
        if held { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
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
    private func tag(_ data: Data) -> String {
        "\"\(data.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 })\""
    }
    private func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }
    private func answer() -> (Int, [String: String], Data) {
        let path = request.url!.path.dropFirst("/vault".count).split(separator: "/").joined(separator: "/")
        let target = path.isEmpty ? Self.root : Self.root.appendingPathComponent(path), folder = isFolder(target)
        let file = folder ? nil : try? Data(contentsOf: target)
        if let match = request.value(forHTTPHeaderField: "If-Match"), match != file.map(tag) { return (412, [:], Data()) }
        switch request.httpMethod {
        case "GET", "HEAD":
            guard let file else { return (404, [:], Data()) }
            return (200, ["ETag": "W/" + tag(file)], request.httpMethod == "GET" ? file : Data())
        case "PUT":
            if file != nil, request.value(forHTTPHeaderField: "If-None-Match") == "*" { return (412, [:], Data()) }
            let data = sent()
            guard (try? data.write(to: target)) != nil else { return (409, [:], Data()) }
            return (201, [:], Data())
        case "DELETE":
            guard (try? FileManager.default.removeItem(at: target)) != nil else { return (404, [:], Data()) }
            return (204, [:], Data())
        case "MOVE":
            guard folder, let to = request.value(forHTTPHeaderField: "Destination").flatMap(URL.init(string:)) else { return (404, [:], Data()) }
            let place = Self.root.appendingPathComponent(to.path.dropFirst("/vault".count).split(separator: "/").joined(separator: "/"))
            if FileManager.default.fileExists(atPath: place.path) { return (412, [:], Data()) }
            guard (try? FileManager.default.moveItem(at: target, to: place)) != nil else { return (409, [:], Data()) }
            return (204, [:], Data())
        case "MKCOL":
            if folder { return (405, [:], Data()) }
            guard (try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)) != nil else { return (409, [:], Data()) }
            return (201, [:], Data())
        case "PROPFIND":
            guard folder else { return (404, [:], Data()) }
            return (207, [:], Data(listing(path, target).utf8))
        default: return (400, [:], Data())
        }
    }
    private func listing(_ path: String, _ folder: URL) -> String {
        func entry(_ path: String, tag: String?) -> String {
            let href = ("/vault/" + path + (tag == nil && !path.isEmpty ? "/" : "")).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
            let properties = tag.map { "<d:resourcetype/><d:getetag>\($0)</d:getetag><d:getlastmodified>Sun, 27 Dec 2026 09:00:00 GMT</d:getlastmodified>" }
                ?? "<d:resourcetype><d:collection/></d:resourcetype>"
            return "<d:response><d:href>\(href)</d:href><d:propstat><d:prop>\(properties)</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
        }
        var out = entry(path, tag: nil)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let item = folder.appendingPathComponent(name), itemPath = path.isEmpty ? name : path + "/" + name
            if isFolder(item) { out += entry(itemPath, tag: nil) }
            else if let data = try? Data(contentsOf: item) { out += entry(itemPath, tag: tag(data)) }
        }
        return "<d:multistatus xmlns:d=\"DAV:\">" + out + "</d:multistatus>"
    }
}
