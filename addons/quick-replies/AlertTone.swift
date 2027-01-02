// Copies the phone's own Handoff tone into Library/Sounds once, 7 dB louder, so a push with
// "sound": "Handoff7.caf" plays it for this app only. Alert sounds must be PCM and
// under 30 seconds, so the copy is converted like JombTones does.
import AVFoundation
import Foundation

private let toneName = "Handoff7.caf"
private let boostDB = 7.0
// The boost is lowered if it would push the loudest sample above this, so nothing distorts.
private let ceilingDB = -0.5
private let toneSource = "/System/Library/PrivateFrameworks/ToneLibrary.framework/AlertTones/EncoreInfinitum/Handoff-EncoreInfinitum.caf"

@_cdecl("hqr_prepare_tone")
public func hqrPrepareTone() {
    DispatchQueue.global(qos: .utility).async {
        do {
            let files = FileManager.default
            let folder = files.urls(for: .libraryDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Sounds", isDirectory: true)
            let target = folder.appendingPathComponent(toneName)
            if files.fileExists(atPath: target.path) { return }
            // The simulator keeps system files under its runtime root.
            let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
            let source = URL(fileURLWithPath: root + toneSource)
            let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
            let temporary = folder.appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? files.removeItem(at: temporary) }
            try convert(source, to: temporary)
            try? files.setAttributes(protection, ofItemAtPath: temporary.path)
            try files.moveItem(at: temporary, to: target)
        } catch {
            NSLog("QuickReplies: alert tone not copied: %@", String(describing: error))
        }
    }
}

private func convert(_ source: URL, to target: URL) throws {
    let input = try AVAudioFile(forReading: source)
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
        if peak > 0 {
            let db = min(boostDB, max(ceilingDB - 20 * log10(Double(peak)), 0))
            let factor = Float(pow(10, db / 20))
            for c in 0..<channels { for i in 0..<count { data[c][i] = max(-1, min(1, data[c][i] * factor)) } }
        }
    }
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                                   AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 16,
                                   AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                                   AVLinearPCMIsNonInterleaved: false]
    let output = try AVAudioFile(forWriting: target, settings: settings, commonFormat: format.commonFormat,
                                 interleaved: format.isInterleaved)
    try output.write(from: buffer)
}
