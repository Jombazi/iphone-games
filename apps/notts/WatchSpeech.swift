import AVFoundation
import Speech

/// Turns a recording into text on the iPhone itself, with the models of the system's own dictation.
enum NottsSpeech {
    struct Missing: LocalizedError { var errorDescription: String? { "Dictation isn’t available for the languages of your keyboards." } }

    static func locale(for code: String) async -> Locale? {
        let wanted = Locale(identifier: code), supported = await DictationTranscriber.supportedLocales
        let close = supported.filter { $0.language.languageCode == wanted.language.languageCode }
        return close.first { $0.region == wanted.region } ?? close.first { ["en-US", "ar-SA"].contains($0.identifier(.bcp47)) } ?? close.first
    }
    private static func locales(_ languages: [String]) async -> [Locale] {
        var found: [Locale] = []
        for code in languages { if let locale = await locale(for: code), !found.contains(locale) { found.append(locale) } }
        return found
    }
    private static func transcriber(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [.transcriptionConfidence])
    }

    /// Downloads what is missing. Afterwards no connection is needed.
    static func prepare(_ languages: [String]) async throws {
        for locale in await locales(languages) {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)]) { try await request.downloadAndInstall() }
        }
    }

    /// Tries each language and keeps the one it is surest of. Nil when there are no words.
    static func text(of url: URL, languages: [String]) async throws -> String? {
        #if targetEnvironment(simulator)
        if let box = ProcessInfo.processInfo.environment["NOTTS_SPEECH_BOX"] ?? UserDefaults.standard.string(forKey: "speechBox") { return try await ask(URL(fileURLWithPath: box), url, languages) }
        #endif
        let locales = await locales(languages)
        guard !locales.isEmpty else { throw Missing() }
        var best: (text: String, score: Double)?, failure: Error?
        for locale in locales {
            do {
                try await prepare([locale.identifier(.bcp47)])
                let found = try await read(url, locale)
                if !found.text.isEmpty, found.score > best?.score ?? -1 { best = found }
            } catch { failure = error }
        }
        // Without one of the languages, a weak result is probably speech in that language.
        if let failure, best?.score ?? 0 < 0.6 { throw failure }
        return best?.text
    }

    #if targetEnvironment(simulator)
    /// The simulator has no speech models. The pair test runs this same file on the Mac to answer.
    private static func ask(_ box: URL, _ url: URL, _ languages: [String]) async throws -> String? {
        let name = UUID().uuidString, answer = box.appendingPathComponent(name + ".txt")
        try languages.joined(separator: ",").write(to: box.appendingPathComponent(name + ".languages"), atomically: true, encoding: .utf8)
        try FileManager.default.copyItem(at: url, to: box.appendingPathComponent(name + ".part"))
        try FileManager.default.moveItem(at: box.appendingPathComponent(name + ".part"), to: box.appendingPathComponent(name + ".m4a"))
        for _ in 0..<200 {
            if let text = try? String(contentsOf: answer, encoding: .utf8) { return text.isEmpty ? nil : text }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw Missing()
    }
    #endif

    /// Arabic comes with an invisible direction mark in front.
    private static let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200E}\u{200F}"))
    static func read(_ url: URL, _ locale: Locale) async throws -> (text: String, score: Double) {
        let transcriber = transcriber(locale)
        let reading = Task { () -> (String, Double, Double) in
            var text = "", sum = 0.0, count = 0.0
            for try await result in transcriber.results {
                text += String(result.text.characters)
                for run in result.text.runs {
                    guard let confidence = run.transcriptionConfidence else { continue }
                    let length = Double(result.text[run.range].characters.count)
                    sum += confidence * length; count += length
                }
            }
            return (text, sum, count)
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            if let end = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: url)) { try await analyzer.finalizeAndFinish(through: end) }
            else { await analyzer.cancelAndFinishNow() }
        } catch {
            await analyzer.cancelAndFinishNow()
            reading.cancel()
            throw error
        }
        let (text, sum, count) = try await reading.value
        return (text.trimmingCharacters(in: edges), count > 0 ? sum / count : 0)
    }
}
