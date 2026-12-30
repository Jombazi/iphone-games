#if os(iOS)
import Foundation
import WatchConnectivity
import OSLog

/// Pins go to the Watch by the route Apple gives watch faces. Notes go when the Watch asks for them, and as a file in between.
@MainActor final class WatchPhone: NSObject, WCSessionDelegate {
    nonisolated static let log = Logger(subsystem: "com.jombazi.nottswatchtest", category: "WatchConnectivity")
    private static let spool = URL.applicationSupportDirectory.appendingPathComponent("WatchTransfers", isDirectory: true)
    static let file = URL.applicationSupportDirectory.appendingPathComponent(WatchPins.filename)
    private static let faceKey = "watchFace"
    private var pins = WatchPins()
    private var sentPins: Date?
    private var library = WatchLibrary()
    private var sentFile: Date?
    private var fileWanted = false
    /// The Watch app has asked for notes, so it is installed even when the system hasn't noticed yet.
    private var asked = false
    /// A dictated note arrived. It is already in the inbox.
    static var received: @MainActor () -> Void = {}
    /// A recording arrived. It is already on disk.
    static var heard: @MainActor () -> Void = {}
    /// There is a Watch with Notts on it.
    static var linked: @MainActor () -> Void = {}
    /// Brings `library` up to date before the Watch gets an answer.
    static var prepare: @MainActor () async -> Void = {}
    /// False when no Watch would get the notes.
    var wanted: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState != .activated || (session.isPaired && (session.isWatchAppInstalled || asked))
    }
    private var ready: WCSession? {
        guard WCSession.isSupported() else { return nil }
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && (session.isWatchAppInstalled || asked) ? session : nil
    }

    func send(_ snapshot: WatchPins) {
        pins = snapshot
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate !== self {
            session.delegate = self
            session.activate()
        }
        sendPins()
    }
    private func sendPins() {
        guard let session = ready, pins.updated != .distantPast, sentPins != pins.updated else { return }
        do {
            // An identical context is not delivered again, for example after the Watch app was reinstalled.
            let message: [String: Any] = ["notts-pins": try JSONEncoder().encode(pins.short()), "sent": Date()]
            try session.updateApplicationContext(message)
            sentPins = pins.updated
            let face = pins.face
            if session.isComplicationEnabled, UserDefaults.standard.stringArray(forKey: Self.faceKey) != face {
                for old in session.outstandingUserInfoTransfers where old.isCurrentComplicationInfo { old.cancel() }
                session.transferCurrentComplicationUserInfo(message)
                UserDefaults.standard.set(face, forKey: Self.faceKey)
            }
            nudge()
        } catch { Self.log.error("Could not send Watch pins: \(error.localizedDescription, privacy: .private)") }
    }

    func send(notes: [WatchPin], received: [UUID], file: Bool) {
        if notes != library.notes || received != library.received || library.updated == .distantPast {
            library = WatchLibrary(updated: max(library.updated.addingTimeInterval(0.001), .now), notes: notes, received: received)
            nudge()
        }
        if file { fileWanted = true; sendFile() }
    }
    /// One at a time: calling off the last one for a newer one meant that none arrived while notes kept changing.
    private func sendFile() {
        guard fileWanted, let session = ready, library.updated != .distantPast,
              !session.outstandingFileTransfers.contains(where: { $0.file.metadata?["notts-notes"] != nil }) else { return }
        fileWanted = false
        guard sentFile != library.updated else { return }
        do {
            let file = Self.spool.appendingPathComponent(UUID().uuidString).appendingPathExtension("json")
            try WatchFile.save(library, to: file)
            sentFile = library.updated
            session.transferFile(file, metadata: ["notts-notes": true])
        } catch { Self.log.error("Could not queue Watch notes: \(error.localizedDescription, privacy: .private)") }
    }
    /// Notts is open on the Watch: it can ask right away.
    private func nudge() {
        guard let session = ready, session.isReachable else { return }
        session.sendMessage(["notts-changed": true], replyHandler: nil, errorHandler: nil)
    }

    private struct Reply: @unchecked Sendable { let send: ([String: Any]) -> Void }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let reply = Reply(send: replyHandler), start = Date()
        if let piece = message["notts-recording"] as? Data { return reply.send(["whole": Self.keep(piece, message)]) }
        guard let data = message["notts-ask"] as? Data, let ask = try? JSONDecoder().decode(WatchAsk.self, from: data) else { return reply.send([:]) }
        for note in ask.waiting where note.audio != true { Self.keep(note) }
        Task { @MainActor in
            self.asked = true
            Self.linked()
            if !WatchRecordings.phone.all().isEmpty { Self.heard() }
            await Self.prepare()
            // Without a loaded vault there is nothing to say about which notes exist.
            guard self.library.updated != .distantPast, let answer = try? self.library.answer(ask, pins: self.pins),
                  let data = try? JSONEncoder().encode(answer) else {
                Self.log.notice("The Watch asked, no notes ready; installed \(WCSession.default.isWatchAppInstalled, privacy: .public)")
                return reply.send([:])
            }
            Self.log.notice("The Watch asked: \(answer.changed.count, privacy: .public) of \(self.library.notes.count, privacy: .public) notes, \(data.count, privacy: .public) bytes in \(Int(Date().timeIntervalSince(start) * 1000), privacy: .public) ms; installed \(WCSession.default.isWatchAppInstalled, privacy: .public)")
            if answer.large { self.fileWanted = true; self.sendFile() }
            reply.send(["notts-answer": data])
        }
    }
    nonisolated private static func keep(_ note: WatchPin) {
        do { try WatchInbox.phone.add(note) }
        catch { log.error("Could not keep a dictated note: \(error.localizedDescription, privacy: .private)") }
    }
    /// True when the whole recording is here, or was before.
    nonisolated private static func keep(_ piece: Data, _ message: [String: Any]) -> Bool {
        guard let id = (message["id"] as? String).flatMap(UUID.init(uuidString:)), let date = message["date"] as? Date,
              let index = message["index"] as? Int, let count = message["count"] as? Int else { return false }
        if done(id) { return true }
        do {
            guard try WatchRecordings.phone.add(piece, index: index, of: count, id: id, date: date) else { return false }
            log.notice("A recording arrived in \(count, privacy: .public) messages")
            Task { @MainActor in heard() }
            return true
        } catch {
            log.error("Could not keep a recording: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }
    nonisolated private static func done(_ id: UUID) -> Bool { UserDefaults.standard.stringArray(forKey: "dictated")?.contains(id.uuidString) == true }
    /// The file is gone as soon as this returns.
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let id = (file.metadata?["id"] as? String).flatMap(UUID.init(uuidString:)), let date = file.metadata?["date"] as? Date, !Self.done(id) else { return }
        do { try WatchRecordings.phone.save(Data(contentsOf: file.fileURL), id: id, date: date) }
        catch { Self.log.error("Could not keep a recording: \(error.localizedDescription, privacy: .private)") }
        Self.log.notice("A recording arrived as a file")
        Task { @MainActor in Self.heard() }
    }
    /// The system hands over a note once, so it goes to disk before this returns.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let note = WatchPin(message: userInfo) else { return }
        Self.keep(note)
        Task { @MainActor in Self.received() }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Self.log.notice("Watch link: state \(activationState.rawValue, privacy: .public), paired \(session.isPaired, privacy: .public), installed \(session.isWatchAppInstalled, privacy: .public), reachable \(session.isReachable, privacy: .public)")
        guard activationState == .activated else { return }
        let installed = session.isWatchAppInstalled
        Task { @MainActor [weak self] in self?.sendPins(); self?.sendFile(); if installed { Self.linked() } }
    }
    /// Also called when a complication is put on the watch face or taken off it.
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let installed = session.isWatchAppInstalled
        Task { @MainActor [weak self] in
            self?.sentPins = nil
            if !installed { self?.asked = false; self?.sentFile = nil; UserDefaults.standard.removeObject(forKey: Self.faceKey) }
            self?.sendPins(); self?.sendFile()
            if installed { Self.linked() }
        }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.sentPins = nil; self?.sentFile = nil
            UserDefaults.standard.removeObject(forKey: Self.faceKey)
            WCSession.default.activate()
        }
    }
    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let url = fileTransfer.file.fileURL
        Task { @MainActor [weak self] in
            if let error {
                self?.sentFile = nil
                Self.log.error("Watch notes transfer failed: \(error.localizedDescription, privacy: .private)")
            }
            try? FileManager.default.removeItem(at: url)
            self?.sendFile()
        }
    }
}
#endif
