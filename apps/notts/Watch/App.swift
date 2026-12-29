import Foundation
import SwiftUI
import WatchConnectivity
import WatchKit
import WidgetKit

@MainActor final class WatchReceiver: NSObject, WKApplicationDelegate, WCSessionDelegate, ObservableObject {
    @Published private(set) var pins: [WatchPin] = []
    @Published private(set) var error: String?
    private var snapshot = WatchPins()
    private var tasks: [WKWatchConnectivityRefreshBackgroundTask] = []
    private var pending: NSKeyValueObservation?
    private var activation: NSKeyValueObservation?

    func applicationDidFinishLaunching() {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-demoWatchPins") {
            pins = [WatchPin(id: UUID(), title: "Packing", text: "Packing\nChargers\nPassport\nHeadphones"),
                    WatchPin(id: UUID(), title: "Gate", text: "Gate\nB14 · Seat 12A")]
            return
        }
        #endif
        do { snapshot = try WatchPinStore.load(); pins = snapshot.notes }
        catch { self.error = error.localizedDescription }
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
            else { self?.completeTasks() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard file.metadata?["notts-pins"] as? Bool == true else { return }
        // WatchConnectivity removes its file as soon as this callback returns.
        let result = Result { try WatchPins.load(from: file.fileURL) }
        DispatchQueue.main.async { [weak self] in self?.receive(result) }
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

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                Group {
                    if receiver.pins.isEmpty {
                        if let error = receiver.error { Text(error).multilineTextAlignment(.center) }
                        else { Label("No pins", systemImage: "pin.slash").foregroundStyle(.secondary) }
                    } else {
                        List(receiver.pins) { pin in
                            NavigationLink(value: pin.id) { Text(pin.title).font(.headline) }
                        }
                    }
                }
                .navigationTitle("Pinned Notes")
                .navigationDestination(for: UUID.self) { id in
                    if let pin = receiver.pins.first(where: { $0.id == id }) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(pin.title).font(.headline).accessibilityAddTraits(.isHeader)
                                if !pin.bodyText.isEmpty { Text(pin.bodyText).font(.body) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else { Label("No pins", systemImage: "pin.slash").foregroundStyle(.secondary) }
                }
            }
            .onOpenURL { url in
                switch WatchRoute(url: url) {
                case .list: path = []
                case .note(let id): path = receiver.pins.contains(where: { $0.id == id }) ? [id] : []
                case nil: break
                }
            }
        }
    }
}
