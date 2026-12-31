#if os(iOS)
import SwiftUI
import UIKit

/// The user's Drafts theme, "Todoist Dark" by mHack: https://directory.getdrafts.com/t/2BE
/// Names and values are the theme file's own.
enum Theme {
    private static func hex(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    // editor
    static let foreground = hex(0xdedede)
    static let heading = hex(0xc5a38a)
    static let strikethrough = hex(0xaaaaaa)
    static let link = hex(0xff827e)
    static let code = hex(0xaaaaaa)
    static let codeBackground = hex(0x242424)
    static let markup = hex(0x949494)
    // interface
    static let tint = hex(0xdedede)
    static let textCaret = hex(0xd93935)
    static let background = hex(0x282828)
    static let textBackground = hex(0x1d1d1d)
    static let backgroundCollection = hex(0x242424)
    static let textForeground = hex(0xe1e1e1)
    static let caption = hex(0x949494)
    static let actionBarBackground = hex(0x242424)
    static let actionBarKeyForeground = hex(0x949494)
    static let flagged = hex(0xff827e)
    static let delete = hex(0xd93935)
    static let tagBackground = hex(0x2f2f2f)
    static let border = hex(0x333333)
    static let tintYellow = hex(0xf7cb30)
    static let tintGreen = hex(0x118a37)
    static let tintBlue = hex(0x0083a1)
    /// Not from the theme file: the purple the Windows app shows bookmarks in.
    static let bookmark = hex(0xc2aafa)
    // the notes list, from the approved Tiles and Bar designs
    static let list = hex(0x111112)
    static let listTint = hex(0xc699fa)
    static let listInk = hex(0x111111)
    static let listField = hex(0x2a2a2c)
    static let listControl = hex(0x252526)
    static let listChosen = hex(0x594a72)
    static let listCard = hex(0x242424)
    static let listLine = hex(0x2f2f32)
    static let listPin = hex(0xff9f8e)
    static let listIcon = hex(0xd6d6da)
    static let listCount = hex(0xc9c9cc)
    static let listPreview = hex(0xf0f0f0)
    static let listFaint = hex(0xb9b9bd)
    static let listCaption = hex(0xa5a5aa)
}
#endif
