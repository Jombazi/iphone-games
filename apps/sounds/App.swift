import Foundation

// Alert sounds for volume tests. Each file is copied from the phone's own tones into
// Library/Sounds, where a push can name it in "sound". Boosts are capped so no sample clips.
struct Sound: Equatable {
    let file: String
    let label: String
    let source: String
    let boostDB: Double
}

enum Sounds {
    static let root = "/System/Library/PrivateFrameworks/ToneLibrary.framework/AlertTones/"
    static let handoff = root + "EncoreInfinitum/Handoff-EncoreInfinitum.caf"
    static let loudest = Double.infinity
    static let ceilingDB = -0.5

    static let all: [Sound] = [
        Sound(file: "Handoff-0.caf", label: "Handoff", source: handoff, boostDB: 0),
        Sound(file: "Handoff-3.caf", label: "Handoff +3 dB", source: handoff, boostDB: 3),
        Sound(file: "Handoff-6.caf", label: "Handoff +6 dB", source: handoff, boostDB: 6),
        Sound(file: "Handoff-max.caf", label: "Handoff Max", source: handoff, boostDB: loudest),
        Sound(file: "Passage.caf", label: "Passage", source: root + "EncoreInfinitum/Passage-EncoreInfinitum.caf", boostDB: 0),
        Sound(file: "Antic.caf", label: "Antic", source: root + "EncoreInfinitum/Antic-EncoreInfinitum.caf", boostDB: 0),
        Sound(file: "Rebound.caf", label: "Rebound", source: root + "EncoreInfinitum/Rebound-EncoreInfinitum.caf", boostDB: 0),
        Sound(file: "Tri-Tone.caf", label: "Tri-Tone", source: root + "Classic/Tri-Tone.m4r", boostDB: 0),
    ]

    /// Linear factor for a tone whose loudest sample is `peak` (0...1): the requested boost,
    /// lowered so that sample ends at or under the ceiling. Never makes a tone quieter.
    static func gain(peak: Float, boostDB: Double) -> Float {
        guard peak > 0, boostDB > 0 else { return 1 }
        let room = ceilingDB - 20 * log10(Double(peak))
        let db = min(boostDB, max(room, 0))
        return Float(pow(10, db / 20))
    }
}

#if os(iOS)
import AVFoundation
import SwiftUI
import UIKit
import UserNotifications

@main
struct SoundsApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        WindowGroup { SoundList(model: Model.shared).preferredColorScheme(.dark) }
    }
}

final class Model: ObservableObject {
    static let shared = Model()
    @Published var ready: Set<String> = []
    @Published var failed: Set<String> = []
    @Published var pushFailed = false

    func prepare() {
        DispatchQueue.global(qos: .userInitiated).async {
            var ready = Set<String>(), failed = Set<String>()
            for sound in Sounds.all {
                do { try ToneFiles.make(sound); ready.insert(sound.file) } catch {
                    NSLog("Sounds: %@ not made: %@", sound.file, String(describing: error))
                    failed.insert(sound.file)
                }
            }
            DispatchQueue.main.async { self.ready = ready; self.failed = failed }
        }
    }
}

enum ToneFiles {
    static var folder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sounds", isDirectory: true)
    }

    static func make(_ sound: Sound) throws {
        let files = FileManager.default
        let target = folder.appendingPathComponent(sound.file)
        if files.fileExists(atPath: target.path) { return }
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
        // The simulator keeps system files under its runtime root.
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        let input = try AVAudioFile(forReading: URL(fileURLWithPath: root + sound.source))
        let format = input.processingFormat
        let frames = AVAudioFrameCount(min(Double(input.length), format.sampleRate * 29))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try input.read(into: buffer, frameCount: frames)
        if let data = buffer.floatChannelData {
            let channels = Int(format.channelCount), count = Int(buffer.frameLength)
            var peak: Float = 0
            for c in 0..<channels { for i in 0..<count { peak = max(peak, abs(data[c][i])) } }
            let factor = Sounds.gain(peak: peak, boostDB: sound.boostDB)
            if factor != 1 {
                for c in 0..<channels { for i in 0..<count { data[c][i] = max(-1, min(1, data[c][i] * factor)) } }
            }
        }
        let temporary = folder.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? files.removeItem(at: temporary) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                                       AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                                       AVLinearPCMIsNonInterleaved: false]
        do {
            let output = try AVAudioFile(forWriting: temporary, settings: settings, commonFormat: format.commonFormat,
                                         interleaved: format.isInterleaved)
            try output.write(from: buffer)
        }
        try? files.setAttributes(protection, ofItemAtPath: temporary.path)
        try files.moveItem(at: temporary, to: target)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Model.shared.prepare()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            DispatchQueue.main.async { application.registerForRemoteNotifications() }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Registration.send(token: deviceToken.map { String(format: "%02x", $0) }.joined())
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("Sounds: push registration failed: %@", String(describing: error))
        DispatchQueue.main.async { Model.shared.pushFailed = true }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}

/// Gives the push token to the push server (address and key are added to Info.plist at signing).
enum Registration {
    static func send(token: String) {
        guard let server = Bundle.main.object(forInfoDictionaryKey: "PushServer") as? String,
              let key = Bundle.main.object(forInfoDictionaryKey: "PushKey") as? String,
              let base = URL(string: server) else { return }
        let device = UIDevice.current.identifierForVendor?.uuidString ?? "phone"
        var request = URLRequest(url: base.appendingPathComponent("devices").appendingPathComponent(device))
        request.httpMethod = "PUT"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["token": token, "environment": "production"])
        URLSession.shared.dataTask(with: request) { _, response, error in
            let ok = error == nil && (response as? HTTPURLResponse)?.statusCode == 200
            if !ok { NSLog("Sounds: server registration failed") }
            DispatchQueue.main.async { Model.shared.pushFailed = !ok }
        }.resume()
    }
}

struct SoundList: View {
    @ObservedObject var model: Model

    var body: some View {
        NavigationStack {
            List {
                if model.pushFailed {
                    Label("Push registration failed", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
                ForEach(Sounds.all, id: \.file) { sound in
                    HStack {
                        Text(sound.label)
                        Spacer()
                        if model.ready.contains(sound.file) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                .accessibilityLabel("Ready")
                        } else if model.failed.contains(sound.file) {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                                .accessibilityLabel("Failed")
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(minHeight: 44)
                }
            }
            .navigationTitle("Sounds")
        }
    }
}
#endif
