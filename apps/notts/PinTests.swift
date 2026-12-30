import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

@main
struct PinTests {
    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        let plist = try! PropertyListSerialization.data(fromPropertyList: ["Entitlements": ["com.apple.security.application-groups": ["group.a", "group.b"]]], format: .xml, options: 0)
        precondition(SharedGroup.names(in: Data([0x30, 0x82, 0xff]) + plist + Data([0x00, 0xfe])) == ["group.a", "group.b"])
        precondition(SharedGroup.names(in: Data("junk".utf8)).isEmpty && SharedGroup.names(in: Data()).isEmpty); print("shared group ok")
        precondition(Pin.clean("  Shopping\nMilk\n\n  indented\n\n") == "Shopping\nMilk\n\n  indented"); print("free text kept ok")
        precondition(Pin.clean("   \n \n") == ""); print("empty ok")
        precondition(Pin.clean("# Heading\nbody") == "# Heading\nbody"); print("no title parsing ok")
        let long = Pin.clean(String(repeating: "b", count: 3000))
        precondition(long.count == Pin.maxText && long.hasSuffix("…")); print("clip ok")
        // Checklists
        precondition(Pin.clean("Shop\n- [ ] Milk\n* [X] Eggs\n[x]Bread\n  + [ ]   Tea\n- milk\n[y] no") ==
                     "Shop\n- [ ] Milk\n- [x] Eggs\n- [x] Bread\n- [ ]   Tea\n- milk\n[y] no"); print("item forms ok")
        precondition(Pin.item("- [ ]")! == (false, "")); print("empty item ok")
        precondition(Pin.item("-[ ] x") == nil && Pin.item("[] x") == nil && Pin.item("x [ ]") == nil); print("non-items ok")
        precondition(Pin.toggle("Shop\n- [ ] Milk\n- [x] Eggs", line: 1) == "Shop\n- [x] Milk\n- [x] Eggs")
        precondition(Pin.toggle("Shop\n- [ ] Milk\n- [x] Eggs", line: 2) == "Shop\n- [ ] Milk\n- [ ] Eggs")
        precondition(Pin.toggle("Shop\n- [ ] Milk", line: 0) == nil && Pin.toggle("Shop", line: 5) == nil); print("toggle ok")
        precondition(Pin.toggle("- [x] A", line: 0, to: true) == "- [x] A" && Pin.toggle("- [x] A", line: 0, to: false) == "- [ ] A"); print("set state ok")
        precondition(Pin.lines("A\n\n- [x] B").map(\.line) == [.text("A"), .gap, .item("B", done: true)]); print("lines ok")
        precondition(Pin.label("\n- [ ] Milk\nEggs") == "Milk" && Pin.label("") == "Photo"); print("label ok")
        precondition(Pin.join("Trip", "Seat 12A") == "Trip\nSeat 12A" && Pin.join(nil, "x") == "x" && Pin.join("", "x") == "x"
                     && Pin.join("Only", "") == "Only"); print("legacy title join ok")
        var l = Pin.link(URL(string: "notts://pin?text=Hi%0Athere%20%26%20more&x-success=obsidian%3A%2F%2Fopen%3Fvault%3DV")!)
        precondition(l?.action == .pin("Hi\nthere & more", image: nil) && l?.back?.absoluteString == "obsidian://open?vault=V"); print("pin link ok")
        precondition(Pin.link(URL(string: "notts://new")!)?.action == .compose,
                     "New Pin should open the composer")
        l = Pin.link(URL(string: "notts://new?x-success=obsidian%3A%2F%2Fopen")!)
        precondition(l?.action == .compose && l?.back == nil,
                     "New Pin should stay in LivePin")
        print("new pin link ok")
        let old = try! JSONDecoder().decode(PinContent.self, from: Data(#"{"body":"Old note","size":1}"#.utf8))
        precondition(old.title == nil && old.body == "Old note" && old.size == 1)
        var updated = old
        updated.title = ""
        updated.body = "Route\n- [ ] Gate B14"
        precondition(try! JSONDecoder().decode(PinContent.self, from: JSONEncoder().encode(updated)) == updated)
        print("edit content and backwards compatibility ok")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var library = try! PinLibrary.load(from: file)
        let legacy = Pinned(id: "old", title: "Trip", body: "Seat 12A", image: "thumb.jpg", source: "obsidian://open?vault=V")
        precondition(library.importLegacy([legacy]))
        try! library.save(to: file)
        library = try! PinLibrary.load(from: file)
        precondition(!library.importLegacy([]) && library.notes == [legacy.merged])
        precondition(library.notes[0].title == "" && library.notes[0].body == "Trip\nSeat 12A"); print("old titles merged ok")
        library.notes[0].body = "Seat 14A"
        precondition(!library.importLegacy([legacy]) && library.notes[0].body == "Seat 14A")
        library.notes.removeAll()
        try! library.save(to: file)
        library = try! PinLibrary.load(from: file)
        precondition(!library.importLegacy([legacy]) && library.notes.isEmpty)
        print("saved notes survive activity loss, and removed notes stay removed")
        // Notes saved by the previous build (title + body) load as one text.
        try! Data(#"{"notes":[{"id":"a","title":"Gate","body":"B14","image":null,"source":null}],"importedIDs":["a"]}"#.utf8).write(to: file)
        library = try! PinLibrary.load(from: file)
        precondition(library.notes.map(\.body) == ["Gate\nB14"] && library.toggle(id: "a", line: 0) == nil)
        library.notes[0].body = "- [ ] Gate"
        precondition(library.toggle(id: "a", line: 0) == "- [x] Gate" && library.notes[0].body == "- [x] Gate"); print("library toggle ok")
        l = Pin.link(URL(string: "notts://unpin")!)
        precondition(l?.action == .unpin(source: nil) && l?.back == nil); print("unpin link ok")
        l = Pin.link(URL(string: "notts://unpin?source=obsidian%3A%2F%2Fopen%3Fvault%3DV%26file%3DA%252FT.md&x-success=obsidian%3A%2F%2Fopen")!)
        precondition(l?.action == .unpin(source: "obsidian://open?vault=V&file=A%2FT.md") && l?.back != nil); print("unpin one ok")
        precondition(Pin.link(URL(string: "notts://unpin?source=")!)?.action == .unpin(source: nil)); print("empty source = all ok")
        precondition(Pin.link(URL(string: "notts://pin?text=%20")!) == nil); print("empty pin rejected")
        precondition(Pin.link(URL(string: "other://pin?text=x")!) == nil); print("wrong scheme rejected")
        precondition(Pin.link(URL(string: "notts://bogus")!) == nil); print("unknown action rejected")
        let sizes = CardSize.allCases
        for (a, b) in zip(sizes, sizes.dropFirst()) { precondition(b.points > a.points) }
        precondition(CardSize.scales.first == 1 && zip(CardSize.scales, CardSize.scales.dropFirst()).allSatisfy { $0 > $1 })
        print("sizes grow, shrink steps fall ok")
        precondition(CardSize(stored: nil) == .medium && CardSize(stored: 99) == .medium && CardSize(stored: 3) == .extraLarge); print("stored ok")
        precondition(CardTheme.allCases.count == 34 && CardTheme(stored: 5) == .violet && CardTheme(stored: 17) == .mint)
        precondition(CardTheme.darkPalette.map(\.name) == ["Obsidian", "Violet", "Nebula", "Indigo", "Abyss", "Plum", "Orchid", "Navy", "Aurora", "Pine", "Rosewood", "Wine", "Forest", "Slate", "Ember", "Teal"])
        precondition(CardTheme.choices(for: 17).last == .mint && CardTheme.choices(for: 18) == CardTheme.darkPalette)
        precondition(CardTheme.darkObsidian.stops[0].0 == 14.0 / 255 && CardTheme.darkNebula.stops.count == 2)
        print("old theme numbers and dark swatches ok")
        for theme in CardTheme.allCases {
            precondition(theme.contrast >= 4.5, "\(theme.name) contrast \(theme.contrast)")
        }
        print("theme contrast ok")
        precondition(CardTheme(stored: nil) == .midnight && CardTheme(stored: 42) == .midnight); print("theme stored ok")
        let obsidian = "obsidian://open?vault=My%20Vault&file=A%2FTrip.md"
        let tap = Pin.tapURL(source: obsidian, id: "X")!
        l = Pin.link(tap)
        precondition(l?.action == .go(URL(string: obsidian)!) && l?.back == nil); print("tap to source ok")
        l = Pin.link(Pin.tapURL(source: nil, id: "ABC-1")!)
        precondition(l?.action == .show("ABC-1")); print("tap to app ok")
        precondition(Pin.link(Pin.tapURL(source: "", id: "Z")!)?.action == .show("Z")); print("empty source ok")
        precondition(Pin.link(URL(string: "notts://go?url=notts%3A%2F%2Funpin")!) == nil); print("no self loop ok")
        // Live Activity data must stay under 4 KB even for long non-Latin notes.
        let arabic = Pin.clean(String(repeating: "م", count: 70) + "\n" + String(repeating: "ع", count: 5000))
        precondition(arabic.utf8.count + obsidian.utf8.count < 3000); print("4KB ok")
        // Images
        l = Pin.link(URL(string: "notts://save?text=&image=0A1B-2C.jpg")!)
        precondition(l?.action == .save("", image: .file("0A1B-2C.jpg")), "a shared picture must only be saved")
        precondition(Pin.link(URL(string: "notts://save?text=Hi")!)?.action == .save("Hi", image: nil), "shared text must only be saved")
        precondition(Pin.link(URL(string: "notts://save?text=%20")!) == nil); print("sharing saves without a pin")
        l = Pin.link(URL(string: "notts://pin?text=&image=0A1B-2C.jpg")!)
        precondition(l?.action == .pin("", image: .file("0A1B-2C.jpg"))); print("image-only file link ok")
        precondition(Pin.link(URL(string: "notts://pin?text=&image=..%2Fetc.jpg")!) == nil); print("path traversal rejected")
        precondition(Pin.link(URL(string: "notts://pin?text=x&image=a.png")!)?.action == .pin("x", image: nil)); print("bad name ignored")
        l = Pin.link(URL(string: "notts://pin?text=T&img=aGk%2BPj8%2Ffg%3D%3D")!)
        precondition(l?.action == .pin("T", image: .data(Data("hi>>??~".utf8)))); print("base64 link ok")
        precondition(PinImage.validName(UUID().uuidString + ".jpg") && !PinImage.validName("a/b.jpg") && !PinImage.validName(".jpg")); print("names ok")
        // A 1200x800 PNG becomes a JPEG at most 240 px on its longest side.
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        let png = CFDataCreateMutable(nil, 0)!
        let dest = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, nil); _ = CGImageDestinationFinalize(dest)
        let thumb = PinImage.thumbnail(png as Data)!
        let out = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(thumb as CFData, nil)!, 0, nil)!
        precondition(out.width == 240 && out.height == 160 && thumb.count < 20_000); print("thumbnail ok \(thumb.count) bytes")
        precondition(PinImage.thumbnail(Data("not an image".utf8)) == nil); print("non-image rejected")
        let name = PinImage.save(png as Data)!
        precondition(FileManager.default.fileExists(atPath: PinImage.url(name)!.path)); print("save ok")
        PinImage.prune(keeping: [], now: Date())
        precondition(FileManager.default.fileExists(atPath: PinImage.url(name)!.path)); print("fresh file kept")
        PinImage.prune(keeping: [], now: Date().addingTimeInterval(3600))
        precondition(!FileManager.default.fileExists(atPath: PinImage.url(name)!.path)); print("old file pruned")
        // A tick on the card reaches the right line of the note.
        func tick(_ line: Int, _ text: String, _ done: Bool) -> PinTick { PinTick(id: UUID(), noteID: "n", line: line, text: text, done: done) }
        precondition(Pin.apply(tick(1, "Milk", true), to: "heading\n  * [ ] Milk\n- [ ] Eggs") == "heading\n  * [x] Milk\n- [ ] Eggs")
        precondition(Pin.apply(tick(0, "Milk", true), to: "- [x] Milk") == "- [x] Milk"); print("tick kept, repeat safe")
        precondition(Pin.apply(tick(1, "Milk", true), to: "- [ ] Milk\n- [ ] Milk\n- [ ] Tea") == "- [ ] Milk\n- [x] Milk\n- [ ] Tea"); print("same words twice ok")
        precondition(Pin.apply(tick(1, "Milk", true), to: "\n\n- [ ] Milk\n- [ ] Milk") == "\n\n- [ ] Milk\n- [x] Milk"); print("blank lines on top ok")
        precondition(Pin.apply(tick(0, "Milk", false), to: "New first line\n- [X] Milk ") == "New first line\n- [ ] Milk "); print("moved line ok")
        precondition(Pin.apply(tick(0, "Milk", true), to: "- [ ] Bread") == nil); print("removed item ignored")
        let longItem = "- [ ] " + String(repeating: "word ", count: 400)
        let cut = Pin.lines(Pin.clean(longItem))[0]
        guard case let .item(shown, _) = cut.line else { preconditionFailure() }
        precondition(Pin.apply(tick(0, shown, true), to: longItem)?.hasPrefix("- [x] word") == true); print("cut-off item ok")
        // The card shows no Markdown, so its words are compared with the note's words.
        precondition(Pin.apply(tick(1, "Milk", true), to: "Hallway\n- [ ] **Milk**", words: { $0.replacingOccurrences(of: "*", with: "") }) == "Hallway\n- [x] **Milk**")
        print("formatted item ok")
        precondition(Pin.readsFromRight("- [x] حليب iPhone") == true && Pin.readsFromRight("2) حليب") == true && Pin.readsFromRight("iPhone حليب") == false)
        precondition(Pin.readsFromRight("- [x] Milk") == false && Pin.readsFromRight("- [x] 20%") == nil && Pin.readsFromRight("") == nil && Pin.readsFromRight("\u{FEE1}") == true)
        precondition(Pin.rowsFromRight(Pin.lines("Trip\nرحلة\n\n- [ ] 20\nMilk\n5")) == [1, 2, 3]); print("right-to-left ok")
        print("ALL PASSED")
    }
}
