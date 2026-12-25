import Foundation
import ImageIO

@main
struct PeelTests {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    static func checkWebP(_ data: Data, kind: StickerKind) throws {
        let bytes = Array(data)
        func name(at i: Int) -> String { String(decoding: bytes[i..<i+4], as: UTF8.self) }
        func uint(at i: Int, count: Int) -> Int {
            (0..<count).reduce(0) { $0 | (Int(bytes[i + $1]) << (8 * $1)) }
        }
        try expect(bytes.count >= 12 && name(at: 0) == "RIFF" && name(at: 8) == "WEBP", "Invalid WebP header")
        try expect(uint(at: 4, count: 4) + 8 == bytes.count, "Incorrect RIFF length")
        try expect(bytes.count <= (kind == .animated ? 500_000 : 100_000), "Sticker exceeds size limit")
        var offset = 12, frames = 0, duration = 0
        var hasCanvas = false, loops = false
        while offset + 8 <= bytes.count {
            let length = uint(at: offset + 4, count: 4)
            let start = offset + 8
            try expect(start + length <= bytes.count, "Invalid WebP chunk size")
            switch name(at: offset) {
            case "VP8X":
                try expect(length == 10 && uint(at: start + 4, count: 3) == 511 && uint(at: start + 7, count: 3) == 511,
                           "Wrong extended WebP canvas")
                hasCanvas = true
            case "ANIM":
                try expect(length == 6 && uint(at: start + 4, count: 2) == 0, "Invalid animation loop")
                loops = true
            case "ANMF":
                try expect(length >= 16, "Truncated WebP frame")
                let ms = uint(at: start + 12, count: 3)
                try expect(ms >= 8, "Frame too short")
                duration += ms
                frames += 1
            default: break
            }
            offset = start + length + length % 2
        }
        if kind == .animated {
            // Individual WebP frames may be cropped deltas; the canvas is always 512×512.
            try expect(hasCanvas && loops && frames == 8 && duration == 1_000, "Invalid animated WebP")
        } else {
            try expect(!loops && frames == 0, "Static sticker has animation chunks")
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw Failure(description: "Could not decode still WebP")
            }
            try expect(image.width == 512 && image.height == 512, "Wrong still WebP size")
        }
    }

    static func main() throws {
        try checkWebP(Data(base64Encoded: PeelMedia.still0)!, kind: .still)
        try checkWebP(Data(base64Encoded: PeelMedia.motion0)!, kind: .animated)
        do {
            _ = try StickerPack.payload(for: .still, id: "peel", tray: "tray", images: ["one", "two"])
            throw Failure(description: "Accepted a pack of two stickers")
        } catch StickerPack.Failure.invalidCount {}
        let pack = try StickerPack.payload(for: .animated, id: "peel", tray: "tray", images: ["one", "two", "three"])
        let json = try JSONSerialization.jsonObject(with: pack) as! [String: Any]
        try expect((json["stickers"] as? [[String: Any]])?.count == 3 && json["animated_sticker_pack"] as? Bool == true, "Invalid WhatsApp handoff payload")
        try expect(TrimRange.moving(true, to: 19, start: 1, finish: 3, duration: 20) == 9...19, "End drag must keep the selected end and obey the 10-second limit")
        try expect(TrimRange.moving(false, to: 2, start: 1, finish: 4, duration: 5) == 2...4, "Start drag must keep the existing end")
        try expect(TrimRange.moving(true, to: 4, start: 1, finish: 3, duration: 5) == 1...4, "End drag must keep the existing start")
        try expect(TrimRange.moving(true, to: 0, start: 0, finish: 0.05, duration: 0.05) == 0...0.05, "Short clip must retain a playable range")
        let box = StickerCrop.resizeCropCorner(StickerCrop.full, corner: 0, dx: 0.25, dy: 0.5)
        try expect(box == CGRect(x: 0.25, y: 0.5, width: 0.75, height: 0.5), "Crop must keep the opposite corner fixed")
        try expect(StickerCrop.move(box, dx: -2, dy: -2).origin == .zero, "Crop cannot leave source image")
        try expect(StickerCrop.zoom(StickerCrop.full, by: 2) == CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), "Pinch must shrink the selected area around its center")
        print("PASS single still and animated WebP: dimensions, byte limits, and frame timing")
    }
}
