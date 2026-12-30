import Foundation
import Vision

// Prints the words on a screenshot.
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.recognitionLanguages = ["en-US", "ar-SA"]
try VNImageRequestHandler(url: URL(fileURLWithPath: CommandLine.arguments[1])).perform([request])
for line in request.results ?? [] { if let text = line.topCandidates(1).first?.string { print(text) } }
