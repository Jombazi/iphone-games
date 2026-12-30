#if os(iOS)
import Foundation
import WatchConnectivity
import OSLog

/// Watch Connectivity queues a file when the Watch is offline, without a message-size limit on notes.
@MainActor final class WatchPhone: NSObject, WCSessionDelegate {
    private static let log = Logger(subsystem: "com.jombazi.nottswatchtest", category: "WatchConnectivity")
    private static let spool = URL.applicationSupportDirectory.appendingPathComponent("WatchTransfers", isDirectory: true)
    static let file = URL.applicationSupportDirectory.appendingPathComponent(WatchPins.filename)
    private var latest = WatchPins()
    private var queued: Date?
    private var library = WatchLibrary()
    private var queuedLibrary: Date?
    /// A dictated note arrived. It is already in the inbox.
    static var received: @MainActor () -> Void = {}
    /// False when no Watch would get the notes.
    var wanted: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState != .activated || (session.isPaired && session.isWatchAppInstalled)
    }

    func send(notes: [WatchPin], received: [UUID]) {
        if notes != library.notes || received != library.received {
            library = WatchLibrary(updated: max(library.updated.addingTimeInterval(0.001), .now), notes: notes, received: received)
        }
        enqueueLibrary()
    }

    private func enqueueLibrary() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard library.updated != .distantPast, session.activationState == .activated,
              session.isPaired, session.isWatchAppInstalled, queuedLibrary != library.updated else { return }
        // The newest list holds everything, so an older one still on its way is not needed.
        for old in session.outstandingFileTransfers where old.file.metadata?["notts-notes"] != nil { old.cancel() }
        do {
            let file = Self.spool.appendingPathComponent(UUID().uuidString).appendingPathExtension("json")
            try WatchFile.save(library, to: file)
            queuedLibrary = library.updated
            session.transferFile(file, metadata: ["notts-notes": true, "updated": library.updated])
        } catch { Self.log.error("Could not queue Watch notes: \(error.localizedDescription, privacy: .private)") }
    }

    /// The system hands over a note once, so it goes to disk before this returns.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let note = WatchPin(message: userInfo) else { return }
        do { try WatchInbox.phone.add(note) }
        catch { Self.log.error("Could not keep a dictated note: \(error.localizedDescription, privacy: .private)") }
        Task { @MainActor in Self.received() }
    }

    func send(_ snapshot: WatchPins) {
        latest = snapshot
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate !== self {
            session.delegate = self
            session.activate()
        }
        enqueue()
    }

    private func enqueue() {
        let session = WCSession.default
        guard latest.updated != .distantPast, session.activationState == .activated,
              session.isPaired, session.isWatchAppInstalled, queued != latest.updated else { return }
        do {
            let file = Self.spool.appendingPathComponent(UUID().uuidString).appendingPathExtension("json")
            try latest.save(to: file)
            queued = latest.updated
            session.transferFile(file, metadata: ["notts-pins": true])
        } catch { Self.log.error("Could not queue Watch pins: \(error.localizedDescription, privacy: .private)") }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard activationState == .activated else { return }
        Task { @MainActor [weak self] in self?.enqueue(); self?.enqueueLibrary() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.queued = nil; self?.queuedLibrary = nil; self?.enqueue(); self?.enqueueLibrary() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.queued = nil; self?.queuedLibrary = nil; WCSession.default.activate() }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let url = fileTransfer.file.fileURL
        let notes = fileTransfer.file.metadata?["notts-notes"] != nil, updated = fileTransfer.file.metadata?["updated"] as? Date
        Task { @MainActor [weak self] in
            if notes {
                if let error, self?.queuedLibrary == updated {
                    self?.queuedLibrary = nil
                    Self.log.error("Watch notes transfer failed: \(error.localizedDescription, privacy: .private)")
                }
            } else if let error, let sent = try? WatchPins.load(from: url), self?.queued == sent.updated {
                self?.queued = nil
                Self.log.error("Watch pin transfer failed: \(error.localizedDescription, privacy: .private)")
            }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
#endif
