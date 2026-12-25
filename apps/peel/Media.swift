import Foundation
import AVFoundation
import UIKit
import Vision
import CoreImage
import ImageIO

struct StickerEdit: Codable, Equatable {
    var zoom = 1.0
    var x = 0.0
    var y = 0.0
    var start = 0.0
    var end = 3.0
    var cutout = false
    var cropRegion: CGRect?
}

enum PeelError: LocalizedError {
    case media, subject, size, pack, whatsapp
    var errorDescription: String? {
        switch self {
        case .media: return "Couldn’t read this photo or video."
        case .subject: return "No foreground subject found. Use Crop instead."
        case .size: return "The sticker exceeds WhatsApp’s size limit. Try a shorter trim or a tighter crop."
        case .pack: return "Add at least three different stickers of this type before exporting a pack."
        case .whatsapp: return "Couldn’t open WhatsApp. Check that it’s installed."
        }
    }
}

enum StickerEngine {
    static func photo(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1536
              ] as CFDictionary) else { throw PeelError.media }
        return image
    }

    static func cutout(_ image: CGImage) throws -> CGImage {
        if #available(iOS 17.0, *) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: image)
            try handler.perform([request])
            guard let result = request.results?.first, !result.allInstances.isEmpty else { throw PeelError.subject }
            let pixels = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: true)
            let ci = CIImage(cvPixelBuffer: pixels)
            guard let resultImage = CIContext().createCGImage(ci, from: ci.extent) else { throw PeelError.subject }
            return resultImage
        }
        throw PeelError.subject
    }

    static func generator(_ url: URL) -> AVAssetImageGenerator {
        let reader = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        reader.appliesPreferredTrackTransform = true
        reader.maximumSize = CGSize(width: 768, height: 768)
        reader.requestedTimeToleranceBefore = CMTime(seconds: 0.04, preferredTimescale: 600)
        reader.requestedTimeToleranceAfter = CMTime(seconds: 0.04, preferredTimescale: 600)
        return reader
    }

    static func duration(_ url: URL) async throws -> Double {
        let seconds = try await AVURLAsset(url: url).load(.duration).seconds
        guard seconds.isFinite, seconds > 0 else { throw PeelError.media }
        return seconds
    }

    static func frames(_ url: URL, edit: StickerEdit, count: Int) async throws -> [CGImage] {
        let reader = generator(url)
        let times = (0..<count).map { i in
            CMTime(seconds: edit.start + (edit.end - edit.start) * Double(i) / Double(count), preferredTimescale: 600)
        }
        // A requested sample can fall between two source frames, especially when
        // sampling a low-frame-rate clip at 24 fps. Don't abort for that gap.
        if count > 1 {
            reader.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
            reader.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        }
        var frames: [Int64: CGImage] = [:]
        var decodeError: Error?
        for await result in reader.images(for: times) {
            try Task.checkCancellation()
            let key = result.requestedTime.convertScale(600, method: .default).value
            do { frames[key] = try render(result.image, edit: edit) }
            catch { decodeError = error }
        }
        guard !frames.isEmpty else { throw decodeError ?? PeelError.media }
        return times.map { time in
            if let image = frames[time.value] { return image }
            let nearest = frames.min { abs($0.key - time.value) < abs($1.key - time.value) }
            return nearest!.value
        }
    }

    static func render(_ source: CGImage, edit: StickerEdit, edge: Int = 512) throws -> CGImage {
        let image: CGImage
        if let r = edit.cropRegion {
            let width = CGFloat(source.width), height = CGFloat(source.height)
            let pixels = CGRect(x: r.minX * width, y: r.minY * height, width: r.width * width, height: r.height * height)
            guard let cut = source.cropping(to: pixels.integral) else { throw PeelError.media }
            image = cut
        } else { image = source }
        guard let ctx = CGContext(data: nil, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: edge * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw PeelError.media }
        let side = CGFloat(edge)
        let scale = min(side / CGFloat(image.width), side / CGFloat(image.height)) * edit.zoom
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        let rect = CGRect(x: (side - w) / 2 + edit.x * side, y: (side - h) / 2 - edit.y * side, width: w, height: h)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)
        guard let rendered = ctx.makeImage() else { throw PeelError.media }
        return rendered
    }

    static func png(_ image: CGImage, edge: Int = 512) throws -> Data {
        let img = edge == image.width ? image : try render(image, edit: StickerEdit(), edge: edge)
        guard let data = UIImage(cgImage: img).pngData() else { throw PeelError.media }
        return data
    }
}

@_silgen_name("PeelWebP")
private func PeelWebP(_ pixels: UnsafePointer<UInt8>, _ edge: Int32, _ quality: Float, _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>) -> Int
@_silgen_name("PeelFree")
private func PeelFree(_ ptr: UnsafeMutableRawPointer)

@_silgen_name("PeelAnimStart") private func PeelAnimStart(_ edge: Int32) -> OpaquePointer?
@_silgen_name("PeelAnimAdd") private func PeelAnimAdd(_ encoder: OpaquePointer, _ rgba: UnsafePointer<UInt8>, _ edge: Int32, _ ms: Int32, _ quality: Float) -> Int32
@_silgen_name("PeelAnimFinish") private func PeelAnimFinish(_ encoder: OpaquePointer, _ ms: Int32, _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>) -> Int
@_silgen_name("PeelAnimDestroy") private func PeelAnimDestroy(_ encoder: OpaquePointer)

enum StickerCodec {
    static func encode(_ images: [CGImage], duration: Double) throws -> Data {
        guard let first = images.first else { throw PeelError.media }
        if images.count == 1 {
            for quality: Float in [78, 56, 34, 15, 3, 0] {
                try Task.checkCancellation()
                let still = try webp(first, quality: quality)
                if still.count <= 100_000 { return still }
            }
        } else {
            var previous = 0
            for fps in [24, 18, 14, 10, 7, 4, 2] {
                let count = min(images.count, max(2, Int((duration * Double(fps)).rounded())))
                guard previous != count else { continue }
                previous = count
                let selected = (0..<count).map { images[$0 * images.count / count] }
                let floor: Float = fps > 10 ? 28 : 12
                for quality: Float in [74, 50, floor] {
                    let data = try encodeMotion(selected, duration: duration, quality: quality)
                    if data.count <= 500_000 { return data }
                }
            }
        }
        throw PeelError.size
    }

    private static func encodeMotion(_ images: [CGImage], duration: Double, quality: Float) throws -> Data {
        let total = Int((duration * 1000).rounded())
        guard let enc = PeelAnimStart(512) else { throw PeelError.media }
        defer { PeelAnimDestroy(enc) }
        for (i, image) in images.enumerated() {
            try Task.checkCancellation()
            let ms = Int32(i * total / images.count)
            let pixels = try rgba(image)
            let ok = pixels.withUnsafeBufferPointer { PeelAnimAdd(enc, $0.baseAddress!, 512, ms, quality) }
            guard ok != 0 else { throw PeelError.media }
        }
        var output: UnsafeMutablePointer<UInt8>?
        let length = PeelAnimFinish(enc, Int32(total), &output)
        guard length > 0, let output else { throw PeelError.media }
        defer { PeelFree(UnsafeMutableRawPointer(output)) }
        let data = Data(bytes: output, count: length)
        if data.range(of: Data("ANIM".utf8)) != nil { return data }
        // libwebp collapses a clip with no visible movement to a still. Keep it an animation.
        let still = try webp(images[0], quality: quality)
        return try animation([still, still], duration: duration)
    }

    private static func rgba(_ image: CGImage) throws -> [UInt8] {
        let edge = 512
        var bytes = [UInt8](repeating: 0, count: edge * edge * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: edge, height: edge, bitsPerComponent: 8,
                                      bytesPerRow: edge * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: edge, height: edge))
            return true
        }
        guard drawn else { throw PeelError.media }
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let a = Int(bytes[i + 3])
            if a > 0 && a < 255 {
                for c in i..<i+3 { bytes[c] = UInt8(min(255, (Int(bytes[c]) * 255 + a/2) / a)) }
            }
        }
        return bytes
    }

    private static func webp(_ image: CGImage, quality: Float) throws -> Data {
        let bytes = try rgba(image)
        var output: UnsafeMutablePointer<UInt8>?
        let length = bytes.withUnsafeBufferPointer { PeelWebP($0.baseAddress!, 512, quality, &output) }
        guard length > 0, let output else { throw PeelError.media }
        defer { PeelFree(UnsafeMutableRawPointer(output)) }
        return Data(bytes: output, count: length)
    }

    // Each full-canvas frame replaces the previous one, preserving transparent edges.
    private static func animation(_ frames: [Data], duration: Double) throws -> Data {
        func le(_ n: Int, _ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) }) }
        func chunk(_ name: String, _ bytes: Data) -> Data {
            Data(name.utf8) + le(bytes.count, 4) + bytes + (bytes.count.isMultiple(of: 2) ? Data() : Data([0]))
        }
        var body = Data("WEBP".utf8)
        body += chunk("VP8X", Data([0x12, 0, 0, 0]) + le(511, 3) + le(511, 3))
        body += chunk("ANIM", Data(repeating: 0, count: 6))
        let total = Int((duration * 1000).rounded())
        for (i, file) in frames.enumerated() {
            var subchunks = Data(), offset = 12
            while offset + 8 <= file.count {
                let name = String(decoding: file[offset..<offset+4], as: UTF8.self)
                let size = (0..<4).reduce(0) { $0 | Int(file[offset + 4 + $1]) << (8 * $1) }
                let next = offset + 8 + size + size % 2
                guard next <= file.count else { throw PeelError.media }
                if ["ALPH", "VP8 ", "VP8L"].contains(name) { subchunks += file[offset..<next] }
                offset = next
            }
            guard !subchunks.isEmpty else { throw PeelError.media }
            let ms = max(8, (i + 1) * total / frames.count - i * total / frames.count)
            let header = Data(repeating: 0, count: 6) + le(511, 3) + le(511, 3) + le(ms, 3) + Data([2])
            body += chunk("ANMF", header + subchunks)
        }
        return Data("RIFF".utf8) + le(body.count, 4) + body
    }
}
