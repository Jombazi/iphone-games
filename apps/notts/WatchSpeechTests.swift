import Foundation

/// Arguments: a recording and a word that must be in its text, and so on.
@main struct WatchSpeechTests {
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        for i in stride(from: 0, to: arguments.count - 1, by: 2) {
            let url = URL(fileURLWithPath: arguments[i])
            for code in ["en-US", "ar-SA"] {
                try await NottsSpeech.prepare([code])
                let found = try await NottsSpeech.read(url, Locale(identifier: code))
                print("  \(url.lastPathComponent) as \(code): \(String(format: "%.2f", found.score)) \(found.text)")
            }
            for languages in [["en-US", "ar-KW"], ["ar", "en-GB"]] {
                let text = try await NottsSpeech.text(of: url, languages: languages)
                precondition(text?.localizedCaseInsensitiveContains(arguments[i + 1]) == true, "\(url.lastPathComponent): \(text ?? "no words")")
            }
        }
        print("Speech: \(arguments.count / 2) recordings became text in the right language")
    }
}
