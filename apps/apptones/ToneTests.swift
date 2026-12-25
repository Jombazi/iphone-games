import Foundation

@main
struct ToneTests {
    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)

        // Sync parsing: names, bundles, dedupe, junk lines, sorting.
        let text = "Conduit|com.milim.relay\nChatGPT|com.openai.chat\n\nbad line\nDup|com.openai.chat\nA|B|com.x.y\n|no.name\nSpaced|has space.id\n"
        let apps = Store.parseSync(text)
        precondition(apps.map(\.bundle) == ["com.x.y", "com.openai.chat", "com.milim.relay", "no.name"], "\(apps)")
        precondition(apps[0].name == "A|B", "name keeps inner bars")
        precondition(apps[3].name == "no.name", "empty name falls back to bundle")
        print("parse ok")

        // Sync keeps saved tones; removing then re-adding an app restores it.
        var s = Store()
        precondition(s.applySync(text) == 4)
        let glass = Catalog.groups[2].tones.first { $0.name == "Glass" }!
        s.choices["com.milim.relay"] = glass
        _ = s.applySync("ChatGPT|com.openai.chat")
        precondition(s.apps.count == 1 && s.choices["com.milim.relay"] == glass)
        _ = s.applySync("Conduit|com.milim.relay")
        precondition(s.label(for: "com.milim.relay") == "Glass")
        precondition(s.label(for: "com.openai.chat") == "Default")
        print("sync ok")

        // What the shortcut receives.
        precondition(s.pathResult(for: "com.milim.relay") == Catalog.root + "Classic/Glass.m4r")
        precondition(s.pathResult(for: " com.milim.relay\n") == Catalog.root + "Classic/Glass.m4r", "trims")
        precondition(s.pathResult(for: "com.unknown.app") == "")
        s.addCustom("Ping.mp3")
        s.choices["com.openai.chat"] = Tone(kind: .custom, name: "Ping", ref: "Ping.mp3")
        precondition(s.pathResult(for: "com.openai.chat") == "custom")
        s.removeCustom("Ping.mp3")
        precondition(s.pathResult(for: "com.openai.chat") == "" && s.choices["com.openai.chat"] == nil, "deleted sound -> default")
        precondition(s.choices["com.milim.relay"] == glass, "other choices kept")
        print("path ok")

        // Catalog: 48 tones, unique names per group, paths match the proven shortcut paths.
        let all = Catalog.groups.flatMap(\.tones)
        precondition(all.count == 48, "\(all.count)")
        precondition(Set(all.map(\.ref)).count == 48)
        precondition(Catalog.groups[0].tones[0].ref == Catalog.root + "EncoreInfinitum/Antic-EncoreInfinitum.caf")
        precondition(Catalog.groups[1].tones.contains { $0.ref == Catalog.root + "Modern/Chord.m4r" })
        precondition(all.allSatisfy { $0.kind == .system && $0.ref.hasPrefix("file:///System/") })
        print("catalog ok")

        // Imported file names: safe and unique.
        precondition(Store.customFileName(for: "My Bell.m4a", existing: []) == "My Bell.m4a")
        precondition(Store.customFileName(for: "My Bell.M4A", existing: ["My Bell.m4a"]) == "My Bell 2.m4a")
        precondition(Store.customFileName(for: "a/b:c?.mp3", existing: []) == "b_c_.mp3")
        precondition(Store.customFileName(for: "???", existing: []) == "___")
        precondition(Store.displayName(ofCustom: "My Bell 2.m4a") == "My Bell 2")
        var c = Store()
        c.addCustom("b.mp3"); c.addCustom("A.wav"); c.addCustom("b.mp3")
        precondition(c.customs == ["A.wav", "b.mp3"])
        // Import rules: audio only, already-imported sounds are skipped.
        precondition(Store.importName(for: "Bell.m4a", existing: []) == "Bell.m4a")
        precondition(Store.importName(for: "Bell.M4A", existing: ["Bell.m4a"]) == nil, "duplicate skipped")
        precondition(Store.importName(for: "notes.txt", existing: []) == nil, "non-audio skipped")
        precondition(Store.importName(for: "Ring?.mp3", existing: []) == "Ring_.mp3")
        precondition(Store.importName(for: "noext", existing: []) == nil)
        precondition(Store.addedName(for: "Bell.m4a", existing: []) == "Bell.m4a")
        precondition(Store.addedName(for: "Bell.m4a", existing: ["bell.m4a"]) == "Bell 2.m4a", "same name kept, numbered")
        precondition(Store.addedName(for: "Bell.m4a", existing: ["Bell.m4a", "Bell 2.m4a"]) == "Bell 3.m4a")
        precondition(Store.addedName(for: "Bell", existing: []) == "Bell.m4a", "no extension -> m4a")
        precondition(Store.addedName(for: "Ring?.mp3", existing: []) == "Ring_.mp3")
        precondition(Store.addedName(for: "/tmp/x/Ding.caf", existing: []) == "Ding.caf")
        print("files ok")

        // Store round-trips through JSON (what the intents read).
        let data = try! JSONEncoder().encode(s)
        precondition(try! JSONDecoder().decode(Store.self, from: data) == s)
        print("json ok")

        // The app plays the tone itself; the shortcut must then play nothing.
        precondition(!Store.playedReply.contains("file") && Store.playedReply != "custom" && !Store.playedReply.isEmpty)
        let alertNames = all.map(Store.alertFileName(for:))
        precondition(Set(alertNames).count == 48, "alert copies unique")
        precondition(Store.alertFileName(for: Catalog.groups[2].tones.first { $0.name == "Tri-Tone" }!) == "system-Tri-Tone.caf")
        let bellA = Store.alertFileName(for: Tone(kind: .custom, name: "Bell", ref: "Bell.mp3"))
        let bellB = Store.alertFileName(for: Tone(kind: .custom, name: "x", ref: "Bell.m4a"))
        precondition(bellA == "custom-Bell_mp3.caf" && bellA != bellB, bellA)
        precondition(Store.alertFileName(for: Tone(kind: .custom, name: "", ref: "My Bell 2.m4a")) == "custom-My_Bell_2_m4a.caf")
        print("alert ok")
        print("ALL TESTS PASSED")
    }
}
