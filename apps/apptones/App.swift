import Foundation

// MARK: - Logic (pure Swift, tested)

struct TrackedApp: Codable, Equatable, Hashable, Identifiable {
    var name: String
    var bundle: String
    var id: String { bundle }
}

enum ToneKind: String, Codable { case system, custom }

/// A tone: a built-in alert tone (ref = file URL) or an imported sound (ref = file name).
struct Tone: Codable, Equatable, Hashable, Identifiable {
    var kind: ToneKind
    var name: String
    var ref: String
    var id: String { kind.rawValue + ":" + ref }
}

enum Catalog {
    static let root = "file:///System/Library/PrivateFrameworks/ToneLibrary.framework/AlertTones/"
    static let newNames = ["Antic", "Cheers", "Droplet", "Handoff", "Milestone", "Passage", "Portal",
                           "Rattle", "Rebound", "Slide", "Welcome"]
    static let modernNames = ["Aurora", "Bamboo", "Chord", "Circles", "Complete", "Hello", "Input",
                              "Keys", "Note", "Popcorn", "Pulse", "Synth"]
    static let classicNames = ["Alert", "Anticipate", "Bell", "Bloom", "Calypso", "Chime", "Descent",
                               "Ding", "Electronic", "Fanfare", "Glass", "Horn", "Ladder", "Minuet",
                               "Noir", "Spell", "Suspense", "Swish", "Swoosh", "Telegraph", "Tiptoes",
                               "Tri-Tone", "Tweet", "Typewriters", "Update"]

    static let groups: [(title: String, tones: [Tone])] = [
        ("New tones", newNames.map { Tone(kind: .system, name: $0, ref: root + "EncoreInfinitum/\($0)-EncoreInfinitum.caf") }),
        ("Modern tones", modernNames.map { Tone(kind: .system, name: $0, ref: root + "Modern/\($0).m4r") }),
        ("Classic tones", classicNames.map { Tone(kind: .system, name: $0, ref: root + "Classic/\($0).m4r") }),
    ]

    static let audioExtensions: Set<String> = ["m4a", "mp3", "wav", "caf", "aif", "aiff", "m4r", "aac"]
}

struct Store: Codable, Equatable {
    var apps: [TrackedApp] = []
    var choices: [String: Tone] = [:]
    var customs: [String] = []

    /// Lines of "Name|bundle.id" sent by the App Tones shortcut.
    static func parseSync(_ text: String) -> [TrackedApp] {
        var seen = Set<String>()
        var result: [TrackedApp] = []
        for raw in text.components(separatedBy: .newlines) {
            guard let bar = raw.lastIndex(of: "|") else { continue }
            let name = raw[..<bar].trimmingCharacters(in: .whitespaces)
            let bundle = raw[raw.index(after: bar)...].trimmingCharacters(in: .whitespaces)
            guard bundle.contains("."), !bundle.contains(" "), seen.insert(bundle).inserted else { continue }
            result.append(TrackedApp(name: name.isEmpty ? bundle : name, bundle: bundle))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Replace the app list; saved tones are kept so re-adding an app restores its tone.
    mutating func applySync(_ text: String) -> Int {
        apps = Store.parseSync(text)
        return apps.count
    }

    /// What the shortcut plays: a built-in tone URL, "custom" (then it fetches the file), or "" (app default).
    func pathResult(for bundle: String) -> String {
        guard let tone = choices[bundle.trimmingCharacters(in: .whitespacesAndNewlines)] else { return "" }
        switch tone.kind {
        case .system: return tone.ref
        case .custom: return customs.contains(tone.ref) ? "custom" : ""
        }
    }

    func label(for bundle: String) -> String { choices[bundle]?.name ?? "Default" }

    mutating func addCustom(_ fileName: String) {
        if !customs.contains(fileName) { customs.append(fileName) }
        customs.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Delete an imported sound; apps that used it go back to their default.
    mutating func removeCustom(_ fileName: String) {
        customs.removeAll { $0 == fileName }
        choices = choices.filter { !($0.value.kind == .custom && $0.value.ref == fileName) }
    }

    /// The stored file name for an imported sound; nil when it is not audio or already imported.
    static func importName(for original: String, existing: [String]) -> String? {
        let ext = (original as NSString).pathExtension.lowercased()
        guard Catalog.audioExtensions.contains(ext) else { return nil }
        let name = customFileName(for: original, existing: [])
        return existing.contains(name) ? nil : name
    }

    /// A safe, unique file name for an imported sound.
    static func customFileName(for original: String, existing: [String]) -> String {
        let ext = (original as NSString).pathExtension.lowercased()
        var base = ((original as NSString).lastPathComponent as NSString).deletingPathExtension
        base = String(base.map { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" ? $0 : "_" })
            .trimmingCharacters(in: .whitespaces)
        if base.isEmpty { base = "Sound" }
        let suffix = ext.isEmpty ? "" : "." + ext
        var name = base + suffix
        var n = 2
        while existing.contains(name) { name = "\(base) \(n)\(suffix)"; n += 1 }
        return name
    }

    /// The stored file name for a sound sent by a shortcut; a name already in use gets a number.
    static func addedName(for original: String, existing: [String]) -> String {
        var file = (original as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension.lowercased()
        if !Catalog.audioExtensions.contains(ext) {
            file = (ext.isEmpty ? file : (file as NSString).deletingPathExtension) + ".m4a"
        }
        let lower = existing.map { $0.lowercased() }
        let first = customFileName(for: file, existing: [])
        if !lower.contains(first.lowercased()) { return first }
        let base = (first as NSString).deletingPathExtension, sfx = "." + (first as NSString).pathExtension
        var n = 2
        while lower.contains("\(base) \(n)\(sfx)".lowercased()) { n += 1 }
        return "\(base) \(n)\(sfx)"
    }

    static func displayName(ofCustom fileName: String) -> String { (fileName as NSString).deletingPathExtension }

    /// Reply after the app played the tone itself; the shortcut's Play Sound steps ignore it.
    static let playedReply = "played"

    /// File name of a tone's alert copy (PCM .caf), unique per tone.
    static func alertFileName(for tone: Tone) -> String {
        let source = tone.kind == .system
            ? "system-" + ((URL(string: tone.ref)?.lastPathComponent ?? tone.ref) as NSString).deletingPathExtension
            : "custom-" + tone.ref
        return String(source.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }) + ".caf"
    }
}

enum Storage {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("AppTones", isDirectory: true)
    }
    static var soundsFolder: URL { folder.appendingPathComponent("Sounds", isDirectory: true) }
    static var storeURL: URL { folder.appendingPathComponent("store.json") }

    static func ensureFolders() {
        try? FileManager.default.createDirectory(at: soundsFolder, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }

    static func load() -> Store {
        guard let data = try? Data(contentsOf: storeURL),
              let store = try? JSONDecoder().decode(Store.self, from: data) else { return Store() }
        return store
    }

    static func save(_ store: Store) {
        ensureFolders()
        if let data = try? JSONEncoder().encode(store) {
            // Readable while the phone is locked (after the first unlock), so notifications can use it.
            try? data.write(to: storeURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func soundURL(_ fileName: String) -> URL { soundsFolder.appendingPathComponent(fileName) }
}

#if os(iOS)
import SwiftUI
import AppIntents
import AVFoundation
import UniformTypeIdentifiers
import AudioToolbox

/// Plays a tone the way iPhone alert sounds play: quiet when the phone is on Silent, ringer volume otherwise.
enum AlertTone {
    static var folder: URL { Storage.folder.appendingPathComponent("Alerts", isDirectory: true) }
    static func url(for tone: Tone) -> URL { folder.appendingPathComponent(Store.alertFileName(for: tone)) }

    /// A PCM .caf copy of at most 29 s (the format and length alert sounds need), made once.
    @discardableResult
    static func prepare(_ tone: Tone, source: URL? = nil) throws -> URL {
        let dst = url(for: tone)
        if FileManager.default.fileExists(atPath: dst.path) { return dst }
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
        let tmp = folder.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let src = source ?? (tone.kind == .system ? URL(string: tone.ref)! : Storage.soundURL(tone.ref))
        try convert(src, to: tmp)
        try? FileManager.default.setAttributes(protection, ofItemAtPath: tmp.path)
        try FileManager.default.moveItem(at: tmp, to: dst)
        return dst
    }

    private static func convert(_ src: URL, to dst: URL) throws {
        let input = try AVAudioFile(forReading: src)
        let format = input.processingFormat
        let frames = AVAudioFrameCount(min(Double(input.length), format.sampleRate * 29))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw ToneError.none }
        try input.read(into: buffer, frameCount: frames)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                                       AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                                       AVLinearPCMIsNonInterleaved: false]
        let output = try AVAudioFile(forWriting: dst, settings: settings, commonFormat: format.commonFormat,
                                     interleaved: format.isInterleaved)
        try output.write(from: buffer)
    }

    /// Plays and waits until the sound ends (at most 31 s).
    static func play(_ tone: Tone) async throws {
        let file = try prepare(tone)
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(file as CFURL, &id) == noErr else { throw ToneError.none }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let once = Once()
            AudioServicesPlaySystemSoundWithCompletion(id) { once.run { c.resume() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 31) { once.run { c.resume() } }
        }
        AudioServicesDisposeSystemSoundID(id)
    }

    /// Make alert copies ahead of time so a notification doesn't wait for the conversion.
    static func warm(_ tones: [Tone]) {
        DispatchQueue.global(qos: .utility).async { tones.forEach { _ = try? prepare($0) } }
    }
}

final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ body: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        if !done { done = true; body() }
    }
}

// MARK: - Shortcuts actions

struct GetTonePathIntent: AppIntent {
    static var title: LocalizedStringResource = "Get App Tone"
    static var description = IntentDescription("Returns the saved tone for an app: a tone URL, \"custom\", or empty for the app's default sound.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Bundle ID")
    var bundleID: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = Storage.load()
        let reply = store.pathResult(for: bundleID)
        guard !reply.isEmpty, let tone = store.choices[bundleID.trimmingCharacters(in: .whitespacesAndNewlines)] else {
            return .result(value: reply)
        }
        do {
            try await AlertTone.play(tone)
            return .result(value: Store.playedReply)
        } catch {
            return .result(value: reply) // the shortcut plays it instead
        }
    }
}

struct GetToneFileIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Custom Tone File"
    static var description = IntentDescription("Returns the imported sound saved for an app.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Bundle ID")
    var bundleID: String

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let store = Storage.load()
        guard let tone = store.choices[bundleID.trimmingCharacters(in: .whitespacesAndNewlines)], tone.kind == .custom else {
            throw ToneError.none
        }
        let url = Storage.soundURL(tone.ref)
        let data = try Data(contentsOf: url)
        let type = UTType(filenameExtension: url.pathExtension) ?? .audio
        return .result(value: IntentFile(data: data, filename: tone.ref, type: type))
    }
}

struct SyncAppsIntent: AppIntent {
    static var title: LocalizedStringResource = "Set App Tones Apps"
    static var description = IntentDescription("Saves the apps from the App Tones trigger, one \"Name|bundle.id\" per line.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Apps")
    var apps: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var store = Storage.load()
        let count = store.applySync(apps)
        Storage.save(store)
        return .result(value: "\(count)")
    }
}

struct AddSoundIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Sound"
    static var description = IntentDescription("Adds an audio file to My sounds.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Sound")
    var sound: IntentFile

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var store = Storage.load()
        let name = Store.addedName(for: sound.filename, existing: store.customs)
        let data: Data
        if let url = sound.fileURL {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            data = try Data(contentsOf: url)
        } else {
            data = sound.data
        }
        guard !data.isEmpty else { throw ToneError.empty }
        Storage.ensureFolders()
        try data.write(to: Storage.soundURL(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        store.addCustom(name)
        Storage.save(store)
        return .result(value: Store.displayName(ofCustom: name))
    }
}

enum ToneError: Error, CustomLocalizedStringResourceConvertible {
    case none, empty
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .none: return "No custom tone is saved for this app."
        case .empty: return "The sound file is empty."
        }
    }
}

// MARK: - App

final class Model: ObservableObject {
    @Published var store: Store
    private var player: AVAudioPlayer?
    @Published var previewFailed = false

    init() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-demo") {
            var s = Store()
            _ = s.applySync("Conduit|com.milim.relay\nChatGPT|com.openai.chat\nAfterShip|com.aftership.AfterShip\nProton Mail|ch.protonmail.protonmail")
            s.customs = ["Doorbell.m4a", "Ping.mp3"]
            s.choices["com.milim.relay"] = Catalog.groups[2].tones[10]
            s.choices["com.openai.chat"] = Tone(kind: .custom, name: "Ping", ref: "Ping.mp3")
            store = s
        } else if args.contains("-empty") {
            store = Store()
        } else {
            store = Storage.load()
        }
    }

    var isDemo: Bool { ProcessInfo.processInfo.arguments.contains("-demo") || ProcessInfo.processInfo.arguments.contains("-empty") }

    func reload() {
        guard !isDemo else { return }
        store = Storage.load()
        AlertTone.warm(Array(Set(store.choices.values)))
    }
    func persist() { if !isDemo { Storage.save(store) } }

    func save(_ tone: Tone?, for bundle: String) {
        store.choices[bundle] = tone
        persist()
        if let tone, !isDemo { AlertTone.warm([tone]) }
    }

    func remove(custom fileName: String) {
        stop()
        try? FileManager.default.removeItem(at: Storage.soundURL(fileName))
        try? FileManager.default.removeItem(at: AlertTone.url(for: Tone(kind: .custom, name: "", ref: fileName)))
        store.removeCustom(fileName)
        persist()
    }

    /// Copy picked sound files into the app (off the main thread).
    /// `copied`: the picker already copied the files into a temporary inbox (delete them afterwards).
    func importItems(_ urls: [URL], copied: Bool, done: @escaping (Int, String?) -> Void) {
        let existing = store.customs
        DispatchQueue.global(qos: .userInitiated).async {
            Storage.ensureFolders()
            var taken = existing
            var names: [String] = []
            var firstError: String?
            func copy(_ file: URL) {
                guard let name = Store.importName(for: file.lastPathComponent, existing: taken) else { return }
                do {
                    let data = try Data(contentsOf: file)
                    try data.write(to: Storage.soundURL(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    taken.append(name)
                    names.append(name)
                } catch {
                    if firstError == nil { firstError = error.localizedDescription }
                }
            }
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                copy(url)
                if access { url.stopAccessingSecurityScopedResource() }
                if copied { try? FileManager.default.removeItem(at: url) }
            }
            DispatchQueue.main.async {
                names.forEach { self.store.addCustom($0) }
                if !names.isEmpty { self.persist() }
                done(names.count, firstError)
            }
        }
    }

    func play(_ tone: Tone) {
        stop()
        let url = tone.kind == .system ? URL(string: tone.ref)! : Storage.soundURL(tone.ref)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(contentsOf: url)
            p.play()
            player = p
            previewFailed = false
        } catch {
            previewFailed = true
        }
    }

    func stop() { player?.stop(); player = nil }
}

@main
struct AppTonesApp: App {
    @StateObject private var model = Model()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(.purple)
                .onOpenURL { _ in model.reload() }
                .onChange(of: phase) { p in if p == .active { model.reload() } }
        }
    }
}

enum Links {
    static let run = URL(string: "shortcuts://x-callback-url/run-shortcut?name=App%20Tones&x-success=apptones%3A%2F%2Frefresh")!
    static let edit = URL(string: "shortcuts://open-shortcut?name=App%20Tones")!
    static func settings(_ bundle: String) -> URL {
        var c = URLComponents(string: "shortcuts://run-shortcut")!
        c.queryItems = [URLQueryItem(name: "name", value: "App Tones Settings"),
                        URLQueryItem(name: "input", value: "text"),
                        URLQueryItem(name: "text", value: bundle)]
        return c.url!
    }
}

struct HomeView: View {
    @EnvironmentObject var model: Model
    @Environment(\.openURL) private var openURL
    @State private var picking: TrackedApp?
    @State private var showSounds = false
    @State private var alertTest: String?

    /// Simulator check: make alert copies of an imported WAV and built-in tones and load them as alert sounds.
    func runAlertTest() {
        Storage.ensureFolders()
        try? DocumentPicker.testWAV().write(to: Storage.soundURL("Beep.wav"))
        let tones = [Tone(kind: .custom, name: "Beep", ref: "Beep.wav"), Catalog.groups[0].tones[0],
                     Catalog.groups[1].tones[2], Catalog.groups[2].tones[0]]
        Task {
            var lines: [String] = []
            for tone in tones {
                do {
                    // The simulator keeps system files under its runtime root.
                    let simRoot = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
                    let source = tone.kind == .system && !simRoot.isEmpty
                        ? URL(fileURLWithPath: simRoot + URL(string: tone.ref)!.path) : nil
                    let file = try AlertTone.prepare(tone, source: source)
                    var id: SystemSoundID = 0
                    let status = AudioServicesCreateSystemSoundID(file as CFURL, &id)
                    AudioServicesDisposeSystemSoundID(id)
                    lines.append("\(tone.name): \(status == noErr ? "ok" : "load \(status)")")
                } catch {
                    lines.append("\(tone.name): \(error.localizedDescription)")
                }
            }
            alertTest = lines.joined(separator: "\n")
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.store.apps.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "bell.badge").font(.system(size: 48)).foregroundStyle(.purple)
                        Text("No apps yet").font(.title2.bold())
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(model.store.apps) { app in
                        HStack(spacing: 12) {
                            Button { picking = app } label: {
                                HStack {
                                    Text(app.name).foregroundStyle(.primary)
                                    Spacer()
                                    Text(model.store.label(for: app.bundle))
                                        .foregroundStyle(model.store.choices[app.bundle] == nil ? Color.secondary : Color.purple)
                                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button { openURL(Links.settings(app.bundle)) } label: {
                                Image(systemName: "bell.slash")
                                    .font(.title3)
                                    .foregroundStyle(.purple)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(app.name) notification settings")
                        }
                    }
                }
            }
            .navigationTitle("JombTones")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSounds = true } label: { Label("My sounds", systemImage: "music.note.list") }
                }
            }
            .sheet(isPresented: $showSounds) { SoundsView().environmentObject(model) }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    Button { openURL(Links.edit) } label: {
                        Label("Add apps", systemImage: "plus")
                            .font(.title3.bold())
                            .frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(.bordered)
                    Button { openURL(Links.run) } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .font(.title3.bold())
                            .frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(.borderedProminent).tint(.purple)
                }
                .padding(.horizontal).padding(.vertical, 10)
                .background(.bar)
            }
            .sheet(item: $picking) { app in
                ToneSheet(app: app, initial: model.store.choices[app.bundle])
                    .environmentObject(model)
            }
            .alert(alertTest ?? "", isPresented: Binding(get: { alertTest != nil }, set: { if !$0 { alertTest = nil } })) {
                Button("OK", role: .cancel) {}
            }
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("-alertTest") { runAlertTest() }
                if ProcessInfo.processInfo.arguments.contains("-demoSounds") { showSounds = true }
                if ProcessInfo.processInfo.arguments.contains("-demoPicker") { picking = model.store.apps.first { $0.bundle == "com.milim.relay" } }
            }
        }
    }
}

struct ToneSheet: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) private var dismiss
    let app: TrackedApp
    @State var selected: Tone?

    init(app: TrackedApp, initial: Tone?) {
        self.app = app
        _selected = State(initialValue: initial)
    }

    var customTones: [Tone] {
        model.store.customs.map { Tone(kind: .custom, name: Store.displayName(ofCustom: $0), ref: $0) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !customTones.isEmpty {
                    Section("My sounds") { ForEach(customTones) { tone in row(tone) } }
                }
                ForEach(Catalog.groups, id: \.title) { group in
                    Section(group.title) { ForEach(group.tones) { tone in row(tone) } }
                }
            }
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 6) {
                    if model.previewFailed {
                        Text("Couldn't preview this sound.").font(.footnote).foregroundStyle(.orange)
                    }
                    HStack(spacing: 10) {
                        Button { model.stop(); dismiss() } label: { Text("Cancel").frame(maxWidth: .infinity, minHeight: 44) }
                            .buttonStyle(.bordered)
                        Button { model.stop(); model.save(nil, for: app.bundle); dismiss() } label: {
                            Text("Default").frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        Button { model.stop(); model.save(selected, for: app.bundle); dismiss() } label: {
                            Text("Save").bold().frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent).tint(.purple)
                        .disabled(selected == nil)
                    }
                }
                .padding(.horizontal).padding(.vertical, 10)
                .background(.bar)
            }
        }
        .onDisappear { model.stop() }
    }

    func row(_ tone: Tone) -> some View {
        Button {
            selected = tone
            model.play(tone)
        } label: {
            HStack {
                Text(tone.name).foregroundStyle(.primary)
                Spacer()
                if selected == tone {
                    Image(systemName: "checkmark").foregroundStyle(.purple).bold()
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
struct SoundsView: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.store.customs, id: \.self) { name in
                    Button { model.play(Tone(kind: .custom, name: Store.displayName(ofCustom: name), ref: name)) } label: {
                        HStack {
                            Text(Store.displayName(ofCustom: name)).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "play.circle").foregroundStyle(.purple)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { idx in
                    for name in idx.map({ model.store.customs[$0] }) { model.remove(custom: name) }
                }
            }
            .navigationTitle("My sounds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Done") { model.stop(); dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { picking = true } label: { Label("Import files", systemImage: "plus") }
                }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView().controlSize(.large) } }
            .sheet(isPresented: $picking) {
                DocumentPicker { urls in
                    picking = false
                    run(urls, copied: true)
                }
                .ignoresSafeArea()
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            }
            .onAppear { if ProcessInfo.processInfo.arguments.contains("-importTest") { selfTest() } }
        }
        .onDisappear { model.stop() }
    }

    func run(_ urls: [URL], copied: Bool) {
        guard !urls.isEmpty else { return }
        busy = true
        model.importItems(urls, copied: copied) { added, error in
            busy = false
            guard added == 0 else { return }
            // Wait for the picker to finish closing, or the alert is dropped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                message = error.map { "Couldn't import: \($0)" } ?? "No new sounds found."
            }
        }
    }

    /// Simulator check: import two sound files and skip a non-audio file.
    func selfTest() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("import-test", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let wav = DocumentPicker.testWAV()
        let files = ["Single Beep.wav", "Door Chime.m4a", "notes.txt"].map { root.appendingPathComponent($0) }
        files.forEach { try? wav.write(to: $0) }
        run(files, copied: false)
    }
}

/// UIKit document picker: the system copies the picked files (works for network drives).
struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.audio], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onPick(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onPick([]) }
    }

    /// A short 440 Hz WAV for the simulator self-test.
    static func testWAV() -> Data {
        let rate = 8000, count = 2000
        var d = Data("RIFF".utf8)
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        u32(36 + count * 2); d.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(count * 2)
        for i in 0..<count { u16(Int(Int16(sin(Double(i) * 2 * .pi * 440 / Double(rate)) * 8000)) & 0xFFFF) }
        return d
    }
}
#endif
