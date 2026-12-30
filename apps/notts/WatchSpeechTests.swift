import Foundation

/// Arguments: a recording and a word that must be in its text, and so on.
@main struct WatchSpeechTests {
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "-serve" { return try await serve(URL(fileURLWithPath: arguments[1])) }
        for i in stride(from: 0, to: arguments.count - 1, by: 2) {
            let url = URL(fileURLWithPath: arguments[i])
            for code in ["en-US", "ar-SA"] {
                try await NottsSpeech.prepare([code])
                let found = try await NottsSpeech.read(url, Locale(identifier: code))
                print("  \(url.lastPathComponent) as \(code): \(String(format: "%.2f", found.score)) \(found.text)")
            }
            for languages in [["en-US", "ar-KW"], ["ar", "en-GB"]] {
                let text = try await NottsSpeech.text(of: url, languages: languages)
                precondition(text?.first?.isLetter == true && text?.localizedCaseInsensitiveContains(arguments[i + 1]) == true, "\(url.lastPathComponent): \(text ?? "no words")")
            }
        }
        print("Speech: \(arguments.count / 2) recordings became text in the right language")
    }
    /// Answers for an app in the simulator until it is stopped.
    static func serve(_ box: URL) async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        while true {
            for url in try FileManager.default.contentsOfDirectory(at: box, includingPropertiesForKeys: nil) where url.pathExtension == "m4a" {
                let base = url.deletingPathExtension()
                let languages = try String(contentsOf: base.appendingPathExtension("languages"), encoding: .utf8).components(separatedBy: ",")
                let text = try await NottsSpeech.text(of: url, languages: languages) ?? ""
                print("Mac answered \(languages): \(text)")
                try text.write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
                try FileManager.default.removeItem(at: url)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}
