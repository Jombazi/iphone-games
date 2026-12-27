#if os(iOS)
import SwiftUI
import UIKit

/// Everything in Settings that changes how the editor looks or types.
struct EditorStyle: Equatable {
    enum Face: String, CaseIterable { case system, serif, rounded, mono }
    enum Spacing: String, CaseIterable { case tight, normal, relaxed, loose }
    enum Margin: String, CaseIterable { case narrow, normal, wide }
    enum TitleSize: String, CaseIterable { case small, normal, large }
    enum PictureSize: String, CaseIterable { case small, medium, full }

    var face = Face.system
    var size = 17.0              // points, 13...28
    var spacing = Spacing.normal
    var margin = Margin.normal
    var titleSize = TitleSize.normal
    var pictureSize = PictureSize.full
    var strikeDone = true
    var continueLists = true
    var predictions = true
    var scrollHidesKeyboard = false
    var haptics = true
    var bar = BarButton.standard
    var autocorrect = true
    var spelling = true
    var capitals = true
    var smartPunctuation = false

    var design: UIFontDescriptor.SystemDesign {
        switch face {
        case .system: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        case .mono: return .monospaced
        }
    }
    /// The first line, compared with the text below it.
    var titleScale: CGFloat {
        switch titleSize {
        case .small: return 1.3
        case .normal: return 1.6
        case .large: return 2
        }
    }
    /// How much of the text's width a picture may take.
    var pictureScale: CGFloat {
        switch pictureSize {
        case .small: return 0.4
        case .medium: return 0.7
        case .full: return 1
        }
    }
    /// Extra points between lines.
    var lineSpacing: CGFloat {
        switch spacing {
        case .tight: return 0
        case .normal: return 3
        case .relaxed: return 6
        case .loose: return 10
        }
    }
    /// Space at each side of the text.
    var sideMargin: CGFloat {
        switch margin {
        case .narrow: return 10
        case .normal: return 18
        case .wide: return 32
        }
    }
    func font(scale: CGFloat = 1, bold: Bool = false, italic: Bool = false) -> UIFont {
        let base = UIFont.systemFont(ofSize: size * scale, weight: bold ? .bold : .regular)
        var descriptor = base.fontDescriptor.withDesign(design) ?? base.fontDescriptor
        if italic { descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic)) ?? descriptor }
        return UIFont(descriptor: descriptor, size: size * scale)
    }
}

/// The buttons above the keyboard.
enum BarButton: String, CaseIterable {
    case paste, checklist, bold, format, attach, italic, strike, code, quote, link, note, bullet, numbered, hide

    static let standard: [BarButton] = [.paste, .checklist, .bold, .format, .attach]
    static func stored(_ value: String) -> [BarButton] { value.split(separator: ",").compactMap { BarButton(rawValue: String($0)) } }
    static func store(_ buttons: [BarButton]) -> String { buttons.map(\.rawValue).joined(separator: ",") }

    var title: String {
        switch self {
        case .paste: return "Paste"
        case .checklist: return "Checklist"
        case .bold: return "Bold"
        case .format: return "Format"
        case .attach: return "Attach"
        case .italic: return "Italic"
        case .strike: return "Strikethrough"
        case .code: return "Code"
        case .quote: return "Quote"
        case .link: return "Link"
        case .note: return "Internal link"
        case .bullet: return "Bulleted list"
        case .numbered: return "Numbered list"
        case .hide: return "Hide keyboard"
        }
    }
    var icon: String {
        switch self {
        case .paste: return "doc.on.clipboard"
        case .checklist: return "checklist"
        case .bold: return "bold"
        case .format: return "textformat"
        case .attach: return "paperclip"
        case .italic: return "italic"
        case .strike: return "strikethrough"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .quote: return "text.quote"
        case .link: return "link"
        case .note: return "doc.text"
        case .bullet: return "list.bullet"
        case .numbered: return "list.number"
        case .hide: return "keyboard.chevron.compact.down"
        }
    }
    /// Nil for the buttons that do something other than formatting.
    var action: MarkdownAction? {
        switch self {
        case .checklist: return .checklist
        case .bold: return .bold
        case .italic: return .italic
        case .strike: return .strike
        case .code: return .code
        case .quote: return .quote
        case .link: return .link
        case .note: return .internalLink
        case .bullet: return .bullet
        case .numbered: return .numbered
        case .paste, .format, .attach, .hide: return nil
        }
    }
}
#endif
