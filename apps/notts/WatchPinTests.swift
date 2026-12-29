import Foundation

@main struct WatchPinTests {
    static func main() throws {
        let gate = WatchPin(id: UUID(), title: "Gate", text: "Gate\nSeat B14")
        let edited = WatchPin(id: gate.id, title: "Gate", text: "Gate\nSeat C14")
        let list = WatchPin(id: UUID(), title: "List", text: "List\n" + String(repeating: "م", count: 3000))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("pins.json")
        defer { try? FileManager.default.removeItem(at: folder) }

        var snapshot = try WatchPins.load(from: file)
        precondition(snapshot.notes.isEmpty)
        precondition(snapshot.pin(gate, at: Date(timeIntervalSince1970: 1)))
        precondition(snapshot.pin(list, at: Date(timeIntervalSince1970: 2)))
        precondition(snapshot.notes.map(\.id) == [list.id, gate.id])
        precondition(snapshot.edit(edited, at: Date(timeIntervalSince1970: 3)))
        precondition(!snapshot.edit(edited))
        precondition(snapshot.notes.map(\.id) == [list.id, gate.id], "Editing must not reorder pins")
        try snapshot.save(to: file)
        let restored = try WatchPins.load(from: file)
        precondition(restored == snapshot && restored.notes.last?.text == edited.text && restored.notes.first?.text == list.text)
        let old = snapshot
        precondition(snapshot.remove([list.id, gate.id], at: Date(timeIntervalSince1970: 2)))
        precondition(snapshot.notes.isEmpty && snapshot.updated > old.updated, "An unpin must win after a clock adjustment")
        let empty = snapshot
        precondition(!snapshot.accept(old) && !snapshot.accept(empty))
        var receiver = old
        precondition(receiver.accept(snapshot) && receiver.notes.isEmpty, "An empty snapshot must clear the complication")
        precondition(WatchRoute(url: WatchRoute.list.url) == .list)
        precondition(WatchRoute(url: WatchRoute.note(gate.id).url) == .note(gate.id))
        precondition(WatchRoute(url: URL(string: "nottswatch://note?id=invalid")!) == nil)
        precondition(WatchRoute(url: URL(string: "notts://pins")!) == nil)
        print("Watch pins: ordering, edits, persistence, full text, out-of-order sync, unpin and tap routes passed")
    }
}
