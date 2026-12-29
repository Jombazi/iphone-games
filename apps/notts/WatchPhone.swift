#if os(iOS)
import Foundation
import WatchConnectivity
import OSLog

/// Watch Connectivity queues a file when the Watch is offline, without a message-size limit on notes.
@MainActor final class WatchPhone: NSObject, WCSessionDelegate {
    private static let log = Logger(subsystem: "com.jombazi.notts.watchtest", category: "WatchConnectivity")
    private static let spool = URL.applicationSupportDirectory.appendingPathComponent("WatchTransfers", isDirectory: true)
    static let file = URL.applicationSupportDirectory.appendingPathComponent(WatchPins.filename)
    private var latest = WatchPins()
    private var queued: Date?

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
        Task { @MainActor [weak self] in self?.enqueue() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.queued = nil; self?.enqueue() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.queued = nil; WCSession.default.activate() }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let url = fileTransfer.file.fileURL
        Task { @MainActor [weak self] in
            if let error, let sent = try? WatchPins.load(from: url), self?.queued == sent.updated {
                self?.queued = nil
                Self.log.error("Watch pin transfer failed: \(error.localizedDescription, privacy: .private)")
            }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
#endif
