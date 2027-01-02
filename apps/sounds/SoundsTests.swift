import Foundation

@main
struct SoundsTests {
    static func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 0.001 }

    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        let files = Sounds.all.map(\.file)
        precondition(files.count == 8 && Set(files).count == files.count, "file names are unique")
        precondition(Set(Sounds.all.map(\.label)).count == files.count, "labels are unique")
        precondition(files.allSatisfy { $0.hasSuffix(".caf") && !$0.contains("/") && !$0.contains(" ") }, "safe .caf names")
        print("names ok")

        // Handoff's loudest sample is about -9.66 dBFS.
        let handoff = Float(pow(10, -9.664 / 20))
        precondition(Sounds.gain(peak: handoff, boostDB: 0) == 1, "no boost leaves the tone as recorded")
        precondition(near(Sounds.gain(peak: handoff, boostDB: 3), Float(pow(10, 3.0 / 20))), "+3 dB")
        precondition(near(Sounds.gain(peak: handoff, boostDB: 6), Float(pow(10, 6.0 / 20))), "+6 dB")
        let most = Sounds.gain(peak: handoff, boostDB: Sounds.loudest)
        precondition(near(handoff * most, Float(pow(10, Sounds.ceilingDB / 20))), "Max ends at the ceiling")
        print("boost ok")

        precondition(Sounds.gain(peak: 0.99, boostDB: 6) == 1, "a tone above the ceiling is not made louder")
        precondition(Sounds.gain(peak: 0.99, boostDB: 0) == 1, "and not made quieter")
        precondition(Sounds.gain(peak: 0, boostDB: 6) == 1, "silence stays silence")
        let loud = Float(pow(10, -2.0 / 20))
        precondition(near(loud * Sounds.gain(peak: loud, boostDB: 6), Float(pow(10, Sounds.ceilingDB / 20))), "boost capped at the ceiling")
        print("cap ok")
        print("all tests passed")
    }
}
