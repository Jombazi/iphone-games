import AVFoundation
import SwiftUI
import WatchKit

/// Records a new note. watchOS has no speech to text for apps, so the iPhone does that part.
@MainActor final class Recorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    enum Phase: Equatable { case off, starting, on(Date), failed(String) }
    @Published private(set) var phase = Phase.off
    /// 0 to 1.
    @Published private(set) var level = 0.0
    private static let folder = URL.applicationSupportDirectory.appendingPathComponent("Recordings", isDirectory: true)
    static func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString).appendingPathExtension("m4a") }
    private var recorder: AVAudioRecorder?
    private var id = UUID()
    private var loudest: Float = -160
    /// The recorder forgets it once it has stopped.
    private var length = 0.0
    private var meter: Task<Void, Never>?
    private var deliver: ((UUID, Date) -> Void)?
    private var interruption: NSObjectProtocol?

    func start(_ deliver: @escaping (UUID, Date) -> Void) {
        switch phase { case .starting, .on: return; case .off, .failed: break }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-demoLevel") { phase = .on(.now.addingTimeInterval(-7)); level = 0.7; return }
        #endif
        phase = .starting
        self.deliver = deliver
        Task {
            guard await AVAudioApplication.requestRecordPermission() else {
                if phase == .starting { phase = .failed("Turn on the microphone for Notts in Settings › Privacy & Security.") }
                return
            }
            var problem: Error?
            // Just after a launch from the watch face the microphone can still be refused.
            for _ in 0..<10 {
                guard phase == .starting else { return }
                do { try begin(); return } catch { problem = error }
                try? await Task.sleep(for: .milliseconds(200))
            }
            if phase == .starting { phase = .failed(problem?.localizedDescription ?? "The microphone didn’t start.") }
        }
    }

    private struct Refused: LocalizedError { var errorDescription: String? { "The microphone didn’t start." } }
    private func begin() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .default)
        try audio.setActive(true)
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        id = UUID()
        let new = try AVAudioRecorder(url: Self.file(id), settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000])
        new.delegate = self
        new.isMeteringEnabled = true
        guard new.record() else { try? FileManager.default.removeItem(at: Self.file(id)); throw Refused() }
        recorder = new; loudest = -160; length = 0
        phase = .on(.now)
        WKInterfaceDevice.current().play(.start)
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.finish() }
        }
        meter = Task { [weak self] in
            while !Task.isCancelled {
                self?.measure()
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }
    private func measure() {
        guard let recorder, recorder.isRecording else { return }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        loudest = max(loudest, power)
        length = recorder.currentTime
        level = Double(max(0, min(1, (power + 50) / 40)))
        // One forgotten on the wrist must not run the battery down.
        if length > 600 { finish() }
    }

    /// Keeps what was said.
    func finish() {
        guard case .on(let date) = phase, recorder != nil else { return }
        measure()
        stop()
        if length < 0.5 || loudest < -60 {
            try? FileManager.default.removeItem(at: Self.file(id))
            WKInterfaceDevice.current().play(.failure)
            phase = .failed("No sound was recorded.")
        } else {
            phase = .off
            deliver?(id, date)
        }
        deliver = nil
    }
    func cancel() {
        if recorder != nil { stop(); try? FileManager.default.removeItem(at: Self.file(id)) }
        phase = .off; deliver = nil
    }
    private func stop() {
        meter?.cancel(); meter = nil; level = 0
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        recorder?.delegate = nil
        recorder?.stop(); recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    /// The system ended it.
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in self?.finish() }
    }
}

struct RecordScreen: View {
    @ObservedObject var recorder: Recorder
    var body: some View {
        VStack(spacing: 8) {
            switch recorder.phase {
            case .failed(let message):
                ScrollView { Text(message).multilineTextAlignment(.center).frame(maxWidth: .infinity) }
            case .on(let date):
                microphone
                Text(date, style: .timer).font(.title3.monospacedDigit()).multilineTextAlignment(.center)
            case .off, .starting:
                microphone.opacity(0.4)
                Text("0:00").font(.title3.monospacedDigit())
            }
            HStack(spacing: 12) {
                Button { recorder.cancel() } label: { Image(systemName: "xmark").fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .accessibilityLabel("Cancel")
                if case .on = recorder.phase {
                    Button { recorder.finish() } label: { Image(systemName: "checkmark").fontWeight(.semibold).frame(maxWidth: .infinity) }
                        .tint(.green).accessibilityLabel("Done")
                }
            }
        }
        .padding(.horizontal, 4)
    }
    private var microphone: some View {
        ZStack {
            Circle().fill(.red.opacity(0.3)).scaleEffect(0.75 + 0.25 * recorder.level)
            Circle().fill(.red).padding(12)
            Image(systemName: "mic.fill").font(.title2).foregroundStyle(.white)
        }
        .frame(maxHeight: 84)
        .animation(.linear(duration: 0.08), value: recorder.level)
        .accessibilityLabel("Recording")
    }
}
