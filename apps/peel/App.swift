import Foundation

enum StickerKind: String, CaseIterable {
    case still, animated
    var title: String { self == .still ? "Still" : "Animated" }
}

enum StickerPack {
    static let url = URL(string: "whatsapp://stickerPack")!
    static let pasteboardType = "net.whatsapp.third-party.sticker-pack"
    enum Failure: Error { case invalidCount }

    static func payload(for kind: StickerKind, id: String, tray: String, images: [String]) throws -> Data {
        guard (3...30).contains(images.count), Set(images).count == images.count else { throw Failure.invalidCount }
        var pack: [String: Any] = [
            "identifier": id,
            "name": "Peel \(kind.title)",
            "publisher": "Peel",
            "tray_image": tray,
            "stickers": images.map { ["image_data": $0, "emojis": ["✨"]] as [String: Any] }
        ]
        if kind == .animated { pack["animated_sticker_pack"] = true }
        return try JSONSerialization.data(withJSONObject: pack)
    }

}

enum StickerCrop {
    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    static func move(_ rect: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
        CGRect(x: min(1 - rect.width, max(0, rect.minX + dx)), y: min(1 - rect.height, max(0, rect.minY + dy)), width: rect.width, height: rect.height)
    }
    static func zoom(_ rect: CGRect, by amount: CGFloat) -> CGRect {
        let factor = max(0.08 / min(rect.width, rect.height), min(1 / max(rect.width, rect.height), 1 / amount))
        let width = min(1, rect.width * factor), height = min(1, rect.height * factor)
        let resized = CGRect(x: 0, y: 0, width: width, height: height)
        return move(resized, dx: rect.midX - width / 2, dy: rect.midY - height / 2)
    }
    static func resizeCropCorner(_ rect: CGRect, corner: Int, dx: CGFloat, dy: CGFloat) -> CGRect {
        let right = corner % 2 == 1, bottom = corner >= 2
        let left = right ? rect.minX : max(0, min(rect.maxX - 0.08, rect.minX + dx))
        let top = bottom ? rect.minY : max(0, min(rect.maxY - 0.08, rect.minY + dy))
        let x = right ? min(1, max(rect.minX + 0.08, rect.maxX + dx)) : rect.maxX
        let y = bottom ? min(1, max(rect.minY + 0.08, rect.maxY + dy)) : rect.maxY
        return CGRect(x: left, y: top, width: x - left, height: y - top)
    }
}

enum TrimRange {
    static func moving(_ end: Bool, to time: Double, start: Double, finish: Double, duration: Double) -> ClosedRange<Double> {
        let limit = min(10, duration), minimum = min(0.1, duration)
        if end {
            let right = min(duration, max(minimum, time))
            return max(0, right - limit, min(start, right - minimum))...right
        }
        let left = min(max(0, duration - minimum), max(0, time))
        return left...min(duration, left + limit, max(finish, left + minimum))
    }
}

#if os(iOS)
import SwiftUI

@main
struct PeelApp: App {
    var body: some Scene {
        WindowGroup { StickerEditor() }
    }
}
#endif
