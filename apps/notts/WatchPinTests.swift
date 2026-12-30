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
        precondition(WatchRoute(url: WatchRoute.new.url) == .new)

        let day = Date(timeIntervalSince1970: 86_400)
        precondition(WatchPin(dictated: "  \n ") == nil)
        let milk = WatchPin(dictated: " Buy milk\nand bread ", at: day)!
        precondition(milk.title == "Buy milk" && milk.text == "Buy milk\nand bread" && milk.date == day)
        let message = try milk.message()
        precondition(WatchPin(message: message) == milk && WatchPin(message: ["notts-pins": true]) == nil)
        let inbox = WatchInbox(folder: folder.appendingPathComponent("inbox"))
        precondition(inbox.notes().isEmpty)
        try inbox.add(milk); try inbox.add(milk)
        precondition(inbox.notes() == [milk], "Delivered twice must stay one note")
        try inbox.remove(milk.id)
        precondition(inbox.notes().isEmpty)
        let new = WatchPin(id: UUID(), title: "New", text: "New", date: day.addingTimeInterval(-1))
        let undated = WatchPin(id: UUID(), title: "Old", text: "Old")
        var library = WatchLibrary(updated: day, notes: [undated, gate, new])
        precondition(library.list(pins: [edited], waiting: [milk]).map(\.id) == [gate.id, milk.id, new.id, undated.id])
        library.received = [milk.id]
        precondition(library.waiting([milk]).isEmpty, "A saved note stops waiting, also when it was deleted since")
        library.received = []; library.notes.append(milk)
        precondition(library.waiting([milk]).isEmpty && library.list(pins: [], waiting: [milk]).filter { $0.id == milk.id }.count == 1)
        let saved = folder.appendingPathComponent(WatchLibrary.filename)
        let missing = try WatchFile.load(WatchLibrary.self, from: saved)
        try WatchFile.save(library, to: saved)
        let reloaded = try WatchFile.load(WatchLibrary.self, from: saved)
        precondition(missing == nil && reloaded == library)
        // The Watch asks, the iPhone answers, until both have the same notes.
        func ask(_ watch: inout WatchLibrary, _ pins: inout WatchPins, _ waiting: [WatchPin], _ phone: WatchLibrary, _ phonePins: WatchPins) throws -> (rounds: Int, largest: Int, last: WatchAnswer) {
            var rounds = 0, largest = 0
            while true {
                let sent = try JSONEncoder().encode(WatchAsk(library: watch, pins: pins.updated, waiting: waiting))
                let reply = try JSONEncoder().encode(try phone.answer(try JSONDecoder().decode(WatchAsk.self, from: sent), pins: phonePins))
                largest = max(largest, sent.count, reply.count); rounds += 1
                let answer = try JSONDecoder().decode(WatchAnswer.self, from: reply)
                watch.take(answer)
                if let new = answer.pins { _ = pins.accept(new) }
                if !answer.more { return (rounds, largest, answer) }
                precondition(rounds < 100, "Asking must end")
            }
        }
        let many = (0..<400).map { WatchPin(id: UUID(), title: "N\($0)", text: "N\($0)\n" + String(repeating: "ملاحظة \"x\"/", count: $0 % 90), date: day.addingTimeInterval(Double($0) / 7)) }
        var phone = WatchLibrary(updated: day, notes: many + [milk], received: [milk.id]), watch = WatchLibrary(), watchPins = WatchPins(), phonePins = WatchPins()
        _ = phonePins.pin(gate, at: day)
        func same() -> Bool { Set(watch.notes.map(\.mark)) == Set(phone.notes.map(\.mark)) && watch.notes.count == phone.notes.count && watch.updated == phone.updated }
        let first = try ask(&watch, &watchPins, [milk], phone, phonePins)
        precondition(same() && first.rounds > 1 && first.largest < 60_000, "All notes in messages below the limit")
        precondition(watchPins == phonePins && watch.waiting([milk]).isEmpty)
        let idle = try ask(&watch, &watchPins, [], phone, phonePins).last
        precondition(idle.changed.isEmpty && idle.removed.isEmpty && idle.pins == nil, "Nothing new, nothing sent")
        phone.notes.removeFirst(3); phone.notes[0] = WatchPin(id: many[3].id, title: "Edited", text: "Edited", date: day); phone.updated = day + 1
        let change = try ask(&watch, &watchPins, [], phone, phonePins).last
        precondition(same() && change.changed.count == 1 && change.removed.count == 3, "Edits and deletions reach the Watch")
        // Still on its way: the iPhone must not claim it, or it would vanish from the Watch.
        let bread = WatchPin(dictated: "Bread", at: day)!
        let early = try ask(&watch, &watchPins, [bread], phone, phonePins).last
        precondition(early.received.isEmpty && watch.list(pins: [], waiting: [bread]).contains(bread))
        let huge = WatchPin(id: UUID(), title: "Huge", text: "Huge\n" + String(repeating: "x", count: 185_000), date: day + 9)
        phone.notes += [huge, bread]; phone.updated = day + 2
        let big = try ask(&watch, &watchPins, [bread], phone, phonePins)
        precondition(big.last.large && big.largest < 60_000 && watch.notes.contains(bread) && watch.updated < phone.updated, "A huge note must not hold up the others or refuse its file")
        _ = phonePins.pin(huge, at: day + 3)
        let short = phonePins.short()
        let size = try JSONEncoder().encode(short).count
        precondition(size <= 12_000 && short.updated == phonePins.updated && short.face == phonePins.face)
        precondition(phone.list(pins: short.notes, waiting: []).first == huge, "The list shows the whole pinned note")
        _ = phonePins.remove([huge.id, gate.id], at: day + 4)
        precondition(phonePins.face.isEmpty)
        // A recording comes in pieces, in any order, some twice.
        let recordings = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: recordings) }
        let box = WatchRecordings(folder: recordings), sound = Data((0..<130_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }), voice = UUID(), other = UUID()
        let pieces = WatchRecordings.pieces(sound)
        precondition(pieces.count == 3 && pieces.reduce(Data(), +) == sound && WatchRecordings.pieces(Data()).isEmpty)
        var whole = try box.add(pieces[2], index: 2, of: 3, id: voice, date: day)
        precondition(!whole && box.all().isEmpty)
        whole = try box.add(pieces[0], index: 0, of: 3, id: voice, date: day); precondition(!whole)
        whole = try box.add(pieces[0], index: 0, of: 3, id: voice, date: day); precondition(!whole)
        whole = try box.add(pieces[1], index: 1, of: 3, id: voice, date: day); precondition(whole && box.has(voice))
        whole = try box.add(pieces[1], index: 1, of: 3, id: voice, date: day); precondition(whole, "One that is here already is not started again")
        try box.save(Data([1]), id: voice, date: day)
        try box.save(Data([1]), id: other, date: day - 60)
        let kept = box.all(), back = try Data(contentsOf: kept[1].url)
        precondition(kept.map(\.id) == [other, voice] && back == sound && abs(kept[1].date.timeIntervalSince(day)) < 1)
        box.remove(voice); precondition(box.all().map(\.id) == [other])
        // The recording shows as a note until its text is here.
        let spoken = WatchPin(id: voice, title: "Voice note", text: "", date: day, audio: true)
        precondition(try! JSONDecoder().decode(WatchPin.self, from: JSONEncoder().encode(spoken)) == spoken)
        var heard = WatchLibrary()
        precondition(heard.list(pins: [], waiting: [spoken]) == [spoken])
        heard.notes = [WatchPin(id: voice, title: "Eggs", text: "Eggs", date: day)]
        precondition(heard.list(pins: [], waiting: [spoken]).map(\.title) == ["Eggs"] && heard.waiting([spoken]).isEmpty)
        print("Recordings: pieces, repeats, order and replacing by text passed")
        print("Watch and iPhone: \(first.rounds) messages for 401 notes, largest \(first.largest) bytes; edits, deletions, dictated and huge notes passed")
        print("Watch notes: dictation, delivery, waiting and list order passed")
        print("Watch pins: ordering, edits, persistence, full text, out-of-order sync, unpin and tap routes passed")
    }
}
