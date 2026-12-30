import Foundation
import SwiftUI
import WatchConnectivity
import WatchKit
import WidgetKit

@MainActor final class WatchReceiver: NSObject, WKApplicationDelegate, WCSessionDelegate, ObservableObject {
    @Published private(set) var pins: [WatchPin] = []
    @Published private(set) var library = WatchLibrary()
    /// Dictated here and not yet known to be on the iPhone.
    @Published private(set) var waiting: [WatchPin] = []
    @Published private(set) var error: String?
    private static let libraryFile = URL.applicationSupportDirectory.appendingPathComponent(WatchLibrary.filename)
    private static let waitingFile = URL.applicationSupportDirectory.appendingPathComponent("WatchWaiting.json")
    /// Recordings that are completely on the iPhone, which may still be turning them into text.
    private var delivered: Set<UUID> = []
    private var sending = false
    var notes: [WatchPin] { library.list(pins: pins, waiting: waiting) }
    private var snapshot = WatchPins()
    private var tasks: [WKRefreshBackgroundTask] = []
    private var asking = false, askAgain = false
    private var pending: NSKeyValueObservation?
    private var activation: NSKeyValueObservation?

    func applicationDidFinishLaunching() {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-demoWatchPins") {
            pins = [WatchPin(id: UUID(), title: "Packing", text: "Packing\nChargers\nPassport\nHeadphones"),
                    WatchPin(id: UUID(), title: "Gate", text: "Gate\nB14 · Seat 12A")]
            library.notes = [WatchPin(id: UUID(), title: "Groceries", text: "Groceries\n- [ ] Milk\n- [x] Bread", date: .now),
                             WatchPin(id: UUID(), title: "رحلة", text: "رحلة\nجواز السفر", date: .distantPast)]
            return
        }
        #endif
        do { snapshot = try WatchPinStore.load(); pins = snapshot.notes }
        catch { self.error = error.localizedDescription }
        do {
            library = try WatchFile.load(WatchLibrary.self, from: Self.libraryFile) ?? WatchLibrary()
            waiting = try WatchFile.load([WatchPin].self, from: Self.waitingFile) ?? []
        } catch { self.error = error.localizedDescription }
        #if targetEnvironment(simulator)
        followTest()
        #endif
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        pending = session.observe(\.hasContentPending) { [weak self] _, _ in
            DispatchQueue.main.async { self?.completeTasks() }
        }
        activation = session.observe(\.activationState) { [weak self] _, _ in
            DispatchQueue.main.async { self?.completeTasks() }
        }
        session.activate()
        scheduleRefresh()
        keepAsking()
    }

    /// The iPhone can't always reach this app, so while Notts is on screen it asks too. Often when text is due.
    private func keepAsking() {
        Task {
            while true {
                try? await Task.sleep(for: .seconds(waiting.isEmpty ? 15 : 3))
                if WKApplication.shared().applicationState != .background { sendWaiting(); refresh() }
            }
        }
    }

    func applicationDidBecomeActive() { sendWaiting(); refresh() }

    /// Starting the app now and then lets in pins the system was holding back.
    private func scheduleRefresh() {
        WKApplication.shared().scheduleBackgroundRefresh(withPreferredDate: .now + 15 * 60, userInfo: nil) { _ in }
    }

    /// Asks the iPhone for whatever is missing here. This starts Notts on the iPhone if needed.
    private func refresh() {
        guard !asking else { askAgain = true; return }
        asking = true
        Task {
            defer { asking = false }
            var empty = 0
            repeat {
                askAgain = false
                var more = true
                while more {
                    let session = WCSession.default
                    guard session.activationState == .activated, session.isReachable else { return }
                    do {
                        let ask = try JSONEncoder().encode(WatchAsk(library: library, pins: snapshot.updated, waiting: waiting))
                        guard let answer = try await Self.answer(to: ask) else {
                            // Notts on the iPhone is still starting.
                            empty += 1
                            guard empty < 5 else { return }
                            try await Task.sleep(for: .seconds(2))
                            continue
                        }
                        if let pins = answer.pins { try accept(pins) }
                        var next = library
                        next.take(answer)
                        if next != library { try show(next) }
                        more = answer.more
                    } catch { return } // Out of reach. What is queued still arrives, and opening Notts asks again.
                }
            } while askAgain
        }
    }
    /// WatchConnectivity answers on its own thread, so nothing here can belong to the main actor.
    nonisolated private static func answer(to ask: Data) async throws -> WatchAnswer? {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<WatchAnswer?, Error>) in
            WCSession.default.sendMessage(["notts-ask": ask], replyHandler: { reply in
                done.resume(with: Result { try (reply["notts-answer"] as? Data).map { try JSONDecoder().decode(WatchAnswer.self, from: $0) } })
            }, errorHandler: { done.resume(throwing: $0) })
        }
    }

    /// A recording is a note from the start; the text follows from the iPhone.
    func add(recording id: UUID, at date: Date) { add(WatchPin(id: id, title: "Voice note", text: "", date: date, audio: true)) }

    /// Saved here first, then sent. It waits for the iPhone if that is out of reach.
    private func add(_ note: WatchPin) {
        waiting.append(note)
        do { try WatchFile.save(waiting, to: Self.waitingFile) } catch { self.error = error.localizedDescription }
        WKInterfaceDevice.current().play(.success)
        sendWaiting(); refresh()
    }

    /// The iPhone skips a note it already has, so sending one again is safe.
    private func sendWaiting() {
        guard WCSession.isSupported(), !waiting.isEmpty else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let queued = Set(session.outstandingUserInfoTransfers.compactMap { WatchPin(message: $0.userInfo)?.id })
        for note in waiting where note.audio != true && !queued.contains(note.id) {
            do { session.transferUserInfo(try note.message()) } catch { self.error = error.localizedDescription }
        }
        sendRecordings()
    }

    /// Queued as a file, which arrives even when Notts is closed here, and sent right away when the iPhone is in reach.
    private func sendRecordings() {
        let session = WCSession.default
        let queued = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata?["id"] as? String })
        for note in unsent where !queued.contains(note.id.uuidString) {
            session.transferFile(Recorder.file(note.id), metadata: ["id": note.id.uuidString, "date": note.date ?? .now])
        }
        guard !sending, session.isReachable else { return }
        sending = true
        Task {
            defer { sending = false }
            while let note = unsent.first {
                do {
                    let pieces = WatchRecordings.pieces(try Data(contentsOf: Recorder.file(note.id)))
                    var whole = false
                    for (index, piece) in pieces.enumerated() where !whole {
                        whole = try await Self.send(piece, index: index, of: pieces.count, id: note.id, date: note.date ?? .now)
                    }
                    guard whole else { return }
                    delivered.insert(note.id)
                    for old in session.outstandingFileTransfers where old.file.metadata?["id"] as? String == note.id.uuidString { old.cancel() }
                } catch { return } // The queued file still arrives.
            }
        }
    }
    private var unsent: [WatchPin] { waiting.filter { $0.audio == true && !delivered.contains($0.id) && FileManager.default.fileExists(atPath: Recorder.file($0.id).path) } }
    /// True when the iPhone has all of it.
    nonisolated private static func send(_ piece: Data, index: Int, of count: Int, id: UUID, date: Date) async throws -> Bool {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Bool, Error>) in
            WCSession.default.sendMessage(["notts-recording": piece, "index": index, "count": count, "id": id.uuidString, "date": date],
                                          replyHandler: { done.resume(returning: $0["whole"] as? Bool == true) }, errorHandler: { done.resume(throwing: $0) })
        }
    }
    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard error == nil, let id = (fileTransfer.file.metadata?["id"] as? String).flatMap(UUID.init(uuidString:)) else { return }
        Task { @MainActor [weak self] in self?.delivered.insert(id) }
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            if task is WKApplicationRefreshBackgroundTask { scheduleRefresh(); tasks.append(task) }
            else if task is WKWatchConnectivityRefreshBackgroundTask { tasks.append(task) }
            else { task.setTaskCompletedWithSnapshot(false) }
        }
        completeTasks()
    }

    private func completeTasks() {
        let session = WCSession.default
        guard session.activationState == .inactive || (session.activationState == .activated && !session.hasContentPending) else { return }
        finishTasks()
    }

    private func finishTasks() {
        for task in tasks { task.setTaskCompletedWithSnapshot(false) }
        tasks.removeAll()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor [weak self] in
            if let error { self?.error = error.localizedDescription; self?.finishTasks() }
            else { self?.sendWaiting(); self?.refresh(); self?.completeTasks() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.sendWaiting(); self?.refresh() }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor [weak self] in self?.refresh() }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { receive(context) }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { receive(userInfo) }

    nonisolated private func receive(_ message: [String: Any]) {
        guard let data = message["notts-pins"] as? Data else { return }
        let result = Result { try JSONDecoder().decode(WatchPins.self, from: data) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            do { try self.accept(result.get()) } catch { self.error = error.localizedDescription }
            self.completeTasks()
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard file.metadata?["notts-notes"] as? Bool == true else { return }
        // WatchConnectivity removes its file as soon as this callback returns.
        let result = Result { try WatchFile.load(WatchLibrary.self, from: file.fileURL) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            do { if let next = try result.get(), next.updated > self.library.updated { try self.show(next) } }
            catch { self.error = error.localizedDescription }
            self.completeTasks()
        }
    }

    private func show(_ next: WatchLibrary) throws {
        try WatchFile.save(next, to: Self.libraryFile)
        library = next
        let left = next.waiting(waiting)
        if left != waiting {
            try WatchFile.save(left, to: Self.waitingFile)
            let kept = Set(left.map(\.id))
            for note in waiting where note.audio == true && !kept.contains(note.id) { try? FileManager.default.removeItem(at: Recorder.file(note.id)) }
            waiting = left
        }
        error = nil
    }

    private func accept(_ received: WatchPins) throws {
        var next = snapshot
        guard next.accept(received) else { return }
        guard let file = WatchPinStore.file else { throw WatchPinStore.StoreError.sharedGroup }
        try next.save(to: file)
        snapshot = next; pins = next.notes; error = nil
        WidgetCenter.shared.reloadTimelines(ofKind: WatchPins.widgetKind)
    }

    #if targetEnvironment(simulator)
    /// The pair test puts a file here in place of speaking.
    private func followTest() {
        // The iPhone can start this app too, and then there are no arguments.
        if ProcessInfo.processInfo.arguments.contains("-pairTest") { UserDefaults.standard.set(true, forKey: "pairTest") }
        guard UserDefaults.standard.bool(forKey: "pairTest") else { return }
        Task {
            while true {
                try? await Task.sleep(for: .milliseconds(300))
                let step = FileManager.default.temporaryDirectory.appendingPathComponent("dictate.m4a"), id = UUID()
                guard FileManager.default.fileExists(atPath: step.path) else { continue }
                try? FileManager.default.createDirectory(at: Recorder.file(id).deletingLastPathComponent(), withIntermediateDirectories: true)
                do { try FileManager.default.moveItem(at: step, to: Recorder.file(id)); add(recording: id, at: .now) }
                catch { self.error = error.localizedDescription }
            }
        }
    }
    #endif
}

@main struct NottsWatch: App {
    @WKApplicationDelegateAdaptor private var receiver: WatchReceiver
    var body: some Scene { WindowGroup { WatchScreens(receiver: receiver) } }
}

/// A view of its own, so that it follows every change of the notes.
private struct WatchScreens: View {
    @ObservedObject var receiver: WatchReceiver
    @StateObject private var recorder = Recorder()
    @State private var path: [UUID] = []
    private let arguments = ProcessInfo.processInfo.arguments

    var body: some View {
        if arguments.contains("-demoCard") {
            PinCard(note: arguments.contains("-demoBlank") ? nil : receiver.pins.first).frame(height: 72).border(.gray)
        } else {
            ZStack { if recorder.phase == .off { screens } else { RecordScreen(recorder: recorder) } }
                .onOpenURL { open($0) }
                .task { if arguments.contains("-demoNew") { new() } }
        }
    }

    private var screens: some View {
        NavigationStack(path: $path) {
            let notes = receiver.notes, pinned = Set(receiver.pins.map(\.id))
            List {
                if let error = receiver.error { Text(error).foregroundStyle(.red) }
                ForEach(notes) { note in
                    NavigationLink(value: note.id) {
                        HStack {
                            Text(note.title).font(.headline).lineLimit(2)
                            if note.audio == true {
                                Spacer(minLength: 4)
                                Image(systemName: "waveform").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Recording")
                            }
                            if pinned.contains(note.id) {
                                Spacer(minLength: 4)
                                Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Pinned")
                            }
                        }
                    }
                }
            }
            .overlay { if notes.isEmpty, receiver.error == nil { Label("No notes", systemImage: "note.text").foregroundStyle(.secondary) } }
            .navigationTitle("Notes")
            .navigationDestination(for: UUID.self) { id in
                if let note = receiver.notes.first(where: { $0.id == id }) { NoteScreen(note: note) }
                else { Label("No note", systemImage: "note.text").foregroundStyle(.secondary) }
            }
        }
    }

    private func open(_ url: URL) {
        switch WatchRoute(url: url) {
        case .list: path = []
        case .new: new()
        case .note(let id): path = receiver.notes.contains(where: { $0.id == id }) ? [id] : []
        case nil: break
        }
    }

    private func new() {
        path = []
        recorder.start { id, date in
            receiver.add(recording: id, at: date)
            path = [id]
        }
    }
}

private struct NoteScreen: View {
    let note: WatchPin
    var body: some View {
        ScrollView {
            // Lazy, because one note can have thousands of lines.
            LazyVStack(alignment: .leading, spacing: 4) {
                Text(note.title).font(.headline).accessibilityAddTraits(.isHeader)
                if note.audio == true { Label("Waiting for iPhone", systemImage: "iphone").foregroundStyle(.secondary) }
                ForEach(Array(note.bodyLines.enumerated()), id: \.offset) { _, line in WatchPin.line(line.isEmpty ? " " : line).font(.body) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
