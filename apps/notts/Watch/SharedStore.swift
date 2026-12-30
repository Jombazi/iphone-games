import Foundation
import SwiftUI
import WidgetKit

/// FlareStore may replace the App Group at signing time. Use the group both nested targets can open.
enum WatchPinStore {
    private static let hint = "group.com.jombazi.notts"
    static let file: URL? = {
        let bundle = Bundle.main.bundleURL
        let app = bundle.pathExtension == "appex" ? bundle.deletingLastPathComponent().deletingLastPathComponent() : bundle
        var names: [String] = []
        for folder in [app, bundle] {
            if let info = NSDictionary(contentsOf: folder.appendingPathComponent("Info.plist")), let group = info["AppGroup"] as? String { names.append(group) }
            for filename in ["embedded.mobileprovision", "embedded.provisionprofile"] {
                guard let data = try? Data(contentsOf: folder.appendingPathComponent(filename)),
                      let start = data.range(of: Data("<?xml".utf8)),
                      let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
                      let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
                      let entitlements = plist["Entitlements"] as? [String: Any],
                      let groups = entitlements["com.apple.security.application-groups"] as? [String] else { continue }
                names += groups
            }
        }
        names.append(hint)
        return names.lazy.compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }.first?
            .appendingPathComponent(WatchPins.filename)
    }()

    static func load() throws -> WatchPins {
        guard let file else { throw StoreError.sharedGroup }
        return try WatchPins.load(from: file)
    }

    enum StoreError: LocalizedError {
        case sharedGroup
        var errorDescription: String? { "Notts can’t open shared Watch storage." }
    }
}

struct NottsRibbon: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        return Path { p in
            p.move(to: .zero); p.addLine(to: CGPoint(x: w, y: 0))
            p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w / 2, y: h * 0.77))
            p.addLine(to: CGPoint(x: 0, y: h)); p.closeSubpath()
        }
    }
}

extension WatchPin {
    /// The lines under the title.
    var bodyLines: [String] {
        let lines = text.components(separatedBy: "\n")
        return lines.first == title ? Array(lines.dropFirst()) : lines
    }
    /// A line with a real box instead of the Markdown for one.
    static func line(_ line: String) -> Text {
        for (mark, symbol) in [("- [ ] ", "square"), ("- [x] ", "checkmark.square.fill")] where line.hasPrefix(mark) {
            return Text(Image(systemName: symbol)) + Text(" ") + Text(verbatim: String(line.dropFirst(mark.count)))
        }
        return Text(verbatim: line)
    }
}

/// The large complication.
struct PinCard: View {
    let note: WatchPin?
    var body: some View {
        VStack(spacing: 2) {
            if let note {
                Text(note.title).font(.headline).lineLimit(1).widgetAccentable()
                let lines = note.bodyLines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(2).map(WatchPin.line)
                if let first = lines.first {
                    lines.dropFirst().reduce(first) { $0 + Text("\n") + $1 }.font(.caption).lineLimit(2)
                }
            } else {
                Label("No pins", systemImage: "pin.slash").font(.headline)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}
