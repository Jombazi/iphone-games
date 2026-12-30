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
    private var opening = false
    var notes: [WatchPin] { library.list(pins: pins, waiting: waiting) }
    private var snapshot = WatchPins()
    private var tasks: [WKWatchConnectivityRefreshBackgroundTask] = []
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
    }

    func applicationDidBecomeActive() { sendWaiting() }

    /// Opens dictation. Right after a launch there is nothing yet that could show it.
    func dictate(_ done: @escaping @MainActor (UUID) -> Void) {
        guard !opening else { return }
        opening = true
        Task {
            defer { opening = false }
            for _ in 0..<50 {
                if let screen = WKApplication.shared().visibleInterfaceController {
                    // No suggestions at all goes straight to the microphone; an empty list would not.
                    screen.presentTextInputController(withSuggestions: nil, allowedInputMode: .plain, completion: Self.heard { [weak self] text in
                        guard let self, let note = WatchPin(dictated: text) else { return }
                        self.add(note)
                        done(note.id)
                    })
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            error = "Dictation didn’t open."
        }
    }
    /// WatchKit may answer on any thread, so this closure can't belong to the main actor.
    nonisolated private static func heard(_ deliver: @escaping @MainActor (String) -> Void) -> ([Any]?) -> Void {
        { results in
            let text = results?.first as? String ?? ""
            Task { @MainActor in deliver(text) }
        }
    }

    /// Saved here first, then sent. It waits for the iPhone if that is out of reach.
    private func add(_ note: WatchPin) {
        waiting.append(note)
        do { try WatchFile.save(waiting, to: Self.waitingFile) } catch { self.error = error.localizedDescription }
        WKInterfaceDevice.current().play(.success)
        sendWaiting()
    }

    /// The iPhone skips a note it already has, so sending one again is safe.
    private func sendWaiting() {
        guard WCSession.isSupported(), !waiting.isEmpty else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let queued = Set(session.outstandingUserInfoTransfers.compactMap { WatchPin(message: $0.userInfo)?.id })
        for note in waiting where !queued.contains(note.id) {
            do { session.transferUserInfo(try note.message()) } catch { self.error = error.localizedDescription }
        }
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            if let connectivity = task as? WKWatchConnectivityRefreshBackgroundTask { tasks.append(connectivity) }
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
            else { self?.sendWaiting(); self?.completeTasks() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        if file.metadata?["notts-notes"] as? Bool == true {
            let result = Result { try WatchFile.load(WatchLibrary.self, from: file.fileURL) }
            DispatchQueue.main.async { [weak self] in self?.receiveLibrary(result) }
            return
        }
        guard file.metadata?["notts-pins"] as? Bool == true else { return }
        // WatchConnectivity removes its file as soon as this callback returns.
        let result = Result { try WatchPins.load(from: file.fileURL) }
        DispatchQueue.main.async { [weak self] in self?.receive(result) }
    }

    private func receiveLibrary(_ result: Result<WatchLibrary?, Error>) {
        defer { completeTasks() }
        do {
            guard let next = try result.get(), next.updated > library.updated else { return }
            try WatchFile.save(next, to: Self.libraryFile)
            library = next
            let left = next.waiting(waiting)
            if left != waiting { try WatchFile.save(left, to: Self.waitingFile); waiting = left }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func receive(_ result: Result<WatchPins, Error>) {
        defer { completeTasks() }
        do {
            var next = snapshot
            guard next.accept(try result.get()) else { return }
            guard let file = WatchPinStore.file else { throw WatchPinStore.StoreError.sharedGroup }
            try next.save(to: file)
            snapshot = next; pins = next.notes; error = nil
            WidgetCenter.shared.reloadTimelines(ofKind: WatchPins.widgetKind)
        } catch { self.error = error.localizedDescription }
    }
}

@main struct NottsWatch: App {
    @WKApplicationDelegateAdaptor private var receiver: WatchReceiver
    @State private var path: [UUID] = []
    private let arguments = ProcessInfo.processInfo.arguments

    var body: some Scene {
        WindowGroup {
            if arguments.contains("-demoCard") {
                PinCard(note: receiver.pins.first).frame(height: 72).border(.gray)
            } else {
                screens.task { if arguments.contains("-demoNew") { new() } }
            }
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
        .onOpenURL { url in
            switch WatchRoute(url: url) {
            case .list: path = []
            case .new: new()
            case .note(let id): path = receiver.notes.contains(where: { $0.id == id }) ? [id] : []
            case nil: break
            }
        }
    }

    private func new() {
        path = []
        receiver.dictate { path = [$0] }
    }
}

private struct NoteScreen: View {
    let note: WatchPin
    var body: some View {
        ScrollView {
            // Lazy, because one note can have thousands of lines.
            LazyVStack(alignment: .leading, spacing: 4) {
                Text(note.title).font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(Array(note.bodyLines.enumerated()), id: \.offset) { _, line in WatchPin.line(line.isEmpty ? " " : line).font(.body) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
