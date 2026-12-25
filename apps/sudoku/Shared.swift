import Foundation

enum Difficulty: String, Codable, CaseIterable, Identifiable {
    case easy, medium, hard, expert, master
    var id: String { rawValue }
}

private let allDigits: UInt16 = 0x3fe
private func bit(_ n: Int) -> UInt16 { UInt16(1) << n }
private let units: [[Int]] = {
    var result = (0..<9).map { r in (0..<9).map { r * 9 + $0 } }
    result += (0..<9).map { c in (0..<9).map { $0 * 9 + c } }
    for br in 0..<3 { for bc in 0..<3 {
        result.append((0..<9).map { (br * 3 + $0 / 3) * 9 + bc * 3 + $0 % 3 })
    } }
    return result
}()
private let peerTable: [[Int]] = (0..<81).map { i in
    Array(Set(units.filter { $0.contains(i) }.flatMap { $0 }).subtracting([i])).sorted()
}
private func candidates(_ board: [Int], _ i: Int) -> UInt16 {
    guard board.count == 81, (0..<81).contains(i), board[i] == 0 else { return 0 }
    var mask = allDigits
    for p in peerTable[i] where (1...9).contains(board[p]) { mask &= ~bit(board[p]) }
    return mask
}
private func solutionCount(_ input: [Int], limit: Int = 2) -> Int {
    var board = input
    var count = 0
    func visit() {
        if count >= limit { return }
        var best = -1, options: UInt16 = 0, size = 10
        for i in 0..<81 where board[i] == 0 {
            let m = candidates(board, i), n = m.nonzeroBitCount
            if n == 0 { return }
            if n < size { best = i; options = m; size = n }
        }
        if best == -1 { count += 1; return }
        for n in 1...9 where options & bit(n) != 0 {
            board[best] = n; visit(); board[best] = 0
            if count >= limit { return }
        }
    }
    visit()
    return count
}

// Independently checked for exactly one solution and graded by the hardest deduction needed.
private let ratedPuzzles: [[String]] = [
    [ // Naked single
        "090102308813050070246738091300924785900000000004006020032007809079000054680090200597142368813659472246738591361924785928375146754816923432567819179283654685491237",
        "600124503030009604154000090070300950000015347045096801427030060500200400003450082689124573732589614154673298871342956296815347345796821427938165518267439963451782",
        "095080310003019040000000908912068074500000680600045000304256890156000730029073065495682317783519246261437958912368574547921683638745129374256891156894732829173465",
        "490060103830000900200349867000030600500914708129006005602780309300090200910620500497268153836157942251349867784532691563914728129876435642785319375491286918623574",
        "080040720000000800362187950001629400204008600009031082503004290726093000940005306185946723497352861362187954851629437234578619679431582513764298726893145948215376",
        "009008041380960000025000609260100834053400000490300720002009563510640972030002410679258341384961257125734689267195834853427196491386725742819563518643972936572418",
        "250006300107000260006052470805400607073060059012005843040000010301007904720804530254786391187349265936152478895431627473268159612975843548693712361527984729814536",
        "008607400000050078160008095091080002080100740670049000000914057043802906719360804258697431934251678167438295491783562385126749672549183826914357543872916719365824",
        "600003000254709030007156409026000017503978004000000000075612003102807506069534070691423758254789631387156429926345817513978264748261395475612983132897546869534172",
        "927004600308907504004080000092000873040008052783509106070002380039070460061040090927154638318967524654283719592416873146738952783529146475692381239871465861345297",
        "320900080906004023040235019450190802067400030800300061030079006670542300009013000325961784916784523748235619453196872167428935892357461234879156671542398589613247",
        "020000080906004023000235019450090000007000000800300061000079006670540300000010000325961784916784523748235619453196872167428935892357461234879156671542398589613247",
    ],
    [ // Hidden single
        "090102308813050070240730091300904705900000000004006020030007809079000004680090200597142368813659472246738591361924785928375146754816923432567819179283654685491237",
        "600124503030000004104000090070000950000005347045006800427030060500200400003450080689124573732589614154673298871342956296815347345796821427938165518267439963451782",
        "005080300003010040000000908912060004000000680000045000304250890100000730029003000495682317783519246261437958912368574547921683638745129374256891156894732829173465",
        "490060003830000900200309807000030000500914008029000005000700309000000200910620500497268153836157942251349867784532691563914728129876435642785319375491286918623574",
        "080040020000000800302187950001609000000008600009031080500004290700003000940005300185946723497352861362187954851629437234578619679431582513764298726893145948215376",
        "009008041080960000025000609260000834050400000490300020000009063510040902030002410679258341384961257125734689267195834853427196491386725742819563518643972936572418",
        "200006000107000260000052470005400607073060059000005843040000010301007904720804530254786391187349265936152478895431627473268159612975843548693712361527984729814536",
        "008007400000050078160000095091080002080100740070049000000014007043802906019360804258697431934251678167438295491783562385126749672549183826914357543872916719365824",
        "600003000054709030007056409026000017003908004000000000070002003100807000009530070691423758254789631387156429926345817513978264748261395475612983132897546869534172",
        "027004600308907504004080000000000873040000002703509106070002000039070060061040090927154638318967524654283719592416873146738952783529146475692381239871465861345297",
        "020000080906004023000235000450090000007000000800300061000079006670500300000010000325961784916784523748235619453196872167428935892357461234879156671542398589613247",
        "480500091002001003501043006800090500000050000000702080010000900060409200200000605483526791692871453571943826837194562124658379956732184318265947765419238249387615",
    ],
    [ // Locked candidates
        "008460000060007020300000900040010300000008064800006012002005000000090000001704030528469173169837425374251986746512398213978564895346712932185647487693251651724839",
        "000002008007598020005000100003906000970300050000004009000000000040080203090600000469712538317598624825463197183956742974321856652874319738245961546189273291637485",
        "005060003803400000690070004004200900200690000900030070000040890100000350009008400425869713873451629691372584514287936237695148986134275762543891148926357359718462",
        "000806000895001006003000200601000020000050300000000000000080410070000000000074809724896153895321746163745298681437925249658371537912684956283417478169532312574869",
        "060048000028050060000000007000400000895007000400300600300090070070020309000800000563748912728951463941632857236415798895267134417389625382194576174526389659873241",
        "523000060000039020000502300039005200000070934070000005942800600687950000000000008523781469768439521491562387839145276156278934274396815942817653687953142315624798",
        "000603000010040000005020390259004870380000205700058009000000024030700000002005010827693451913547682465821397259134876381976245746258139178369524534712968692485713",
        "000005004836010020070200060000040000210090000000081002000000276050000400004320008129865734836417925475239861563742189218593647947681352381954276652178493794326518",
        "810000000407506002000000074008074900700169340000005000000001030000020000200000157815742693497536812623918574168374925752169348349285761974851236531627489286493157",
        "000040007120000005000302800000050091700900000280700306500400079000000000006000540398541267124867935675392814463258791751936428289714356512483679947625183836179542",
        "005670130007000920003080000509706010000000042001340000004900000000134060010000400425679138687413925193285674549726813836591742271348596764952381958134267312867459",
        "007863410008010970000700000060000025000630700200508003600000200000040350090000060957863412328415976146729538763194825485632791219578643634951287871246359592387164",
    ],
    [ // Naked pair
        "000002008007098020005000100003906000970300050000004009000000000040080203090600000469712538317598624825463197183956742974321856652874319738245961546189273291637485",
        "800007015010000290000060008100003000004080051000000302367000009950000180000950000849327615613845297275169438126593874734682951598471362367218549952734186481956723",
        "086000020130006000000070000902000070000000081000509004000080140574100000000700009486931725137256498295874613942318576653427981718569234329685147574193862861742359",
        "170400000000000002006008040003092000020560900000100400000607010800041009600200008172436895348915672596728341463892157721564983985173426239687514857341269614259738",
        "001060003000004090003001480020030041100000208009000300600010000417053000300009000241968753586374192973521486725836941134795268869142375698217534417653829352489617",
        "045003720610000000300765008039180040000000000400007300108000003503001070900500100845913726617824539392765418739186245251349687486257391168472953523691874974538162",
        "070500004020600001000089000004700000000000830002006905005001006001008309000900000178532694923647581456189723584793162619254837732816945895321476261478359347965218",
        "000006001000098600080400090500380000060010000002000300006500030100870050900630807293756481457198623681423795519387264368214579742965318876549132134872956925631847",
        "560001000019060007000030002630000500000000360007000000900200000000005700001400080562741893319862457478539612634928571295174368187356924946287135823615749751493286",
        "000200800402008000030075000600700230000090000500000400000102600000000003006003970165239847472618359938475162619784235324596718587321496793152684841967523256843971",
        "005094060010076000060050037000260053900000000070010006300048000007000009002000005735194268218376594469852137184267953926583741573419826351948672847625319692731485",
        "400100007000005000000034000020580900600000004010409030082001090940308021050902060435196287869725143271834659324587916698213574517469832782641395946358721153972468",
    ],
    [ // X-wing
        "800007010010000290000060008100003000004080050000000302367000009950000080000950000849327615613845297275169438126593874734682951598471362367218549952734186481956723",
        "500080000003000506067002001000421700001600908050000012290008007070005600000010000542186379813974526967532841389421765421657938756893412294368157178245693635719284",
        "080400000000000120002070004070000060061700090000008040100000300000050000903806010385412679497683125612579834874195263261734598539268741128947356746351982953826417",
        "000009006205030010009600870000304080000007090020806000103000400000000000400070102748159326265738914319642875651394287834527691927816543173285469592461738486973152",
        "000005003000900700290001050010002000970006040406000107500000006309000075700530800148765293635924781297381654813472569972156348456893127581247936329618475764539812",
        "095010400000000076200000100600000001800200000400563009030000500984000007000400960395716482148952376267348195623894751859271634471563829736129548984635217512487963",
        "020010005010000032008009006000102000000000600052006903005048070280000000700030001326814795914567832578329146637192458891453627452786913165248379283971564749635281",
        "000000006005000400008054290000700600200000500000043000000900010560078000003000809437289156925617438618354297351792684294861573786543921842936715569178342173425869",
        "308100700905020400027608309080000007203400000004072006030000901002009070000001080368194752915723468427658319681935247273416895594872136836547921152389674749261583",
        "180000705000000000207540000000900470030800000002004001000107080000000050350600900183296745645718239297543168861925473439871526572364891926157384718439652354682917",
        "000000370700100000069002001010607054005049010600200000257000100098000060006050400541896372782134695369572841913687254825349716674215938257463189498721563136958427",
        "802000100010050060000004002003007906040000030500020000070609010605010009090030000852376194914258763367194582123487956749561238586923471278649315635712849491835627",
    ],
]

struct Puzzle: Codable, Equatable {
    let givens: [Int]
    let solution: [Int]
    let difficulty: Difficulty

    var isValid: Bool {
        guard givens.count == 81, solution.count == 81,
              givens.allSatisfy({ (0...9).contains($0) }),
              solution.allSatisfy({ (1...9).contains($0) }),
              units.allSatisfy({ Set($0.map { solution[$0] }).count == 9 }),
              givens.indices.allSatisfy({ givens[$0] == 0 || givens[$0] == solution[$0] }) else { return false }
        return solutionCount(givens) == 1
    }

    // Isomorphic transformations preserve both the rules of each deduction and uniqueness.
    // SplitMix64 keeps daily puzzles stable across launches and devices.
    static func make(_ difficulty: Difficulty, seed: UInt64) -> Puzzle {
        var rng = Seeded(seed: seed)
        let level = Difficulty.allCases.firstIndex(of: difficulty)!
        let group = ratedPuzzles[level]
        let source: [Int] = group[Int(rng.next() % UInt64(group.count))].utf8.map { Int($0 - 48) }
        func shuffle<T>(_ input: [T], _ rng: inout Seeded) -> [T] {
            var a = input
            if a.count > 1 { for i in stride(from: a.count - 1, through: 1, by: -1) {
                let j = Int(rng.next() % UInt64(i + 1)); a.swapAt(i, j)
            } }
            return a
        }
        func axis(_ rng: inout Seeded) -> [Int] {
            shuffle([0, 1, 2], &rng).flatMap { band in shuffle([0, 1, 2], &rng).map { band * 3 + $0 } }
        }
        let rows = axis(&rng), cols = axis(&rng), digits = [0] + shuffle(Array(1...9), &rng)
        let transpose = rng.next() & 1 == 1
        var givens = Array(repeating: 0, count: 81), solution = givens
        for r in 0..<9 { for c in 0..<9 {
            let old = transpose ? rows[c] * 9 + cols[r] : rows[r] * 9 + cols[c]
            givens[r * 9 + c] = digits[source[old]]; solution[r * 9 + c] = digits[source[old + 81]]
        } }
        return Puzzle(givens: givens, solution: solution, difficulty: difficulty)
    }
}
private struct Seeded {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed &+= 0x9e3779b97f4a7c15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
}

struct SudokuHint: Equatable {
    let index: Int
    let digit: Int // Zero represents a candidate elimination.
    let related: [Int]
    let technique: String
    var remove: [Int: UInt16] = [:]
}

struct SudokuGame: Codable {
    let puzzle: Puzzle
    private(set) var entries: [Int]
    private(set) var notes: [UInt16]
    private struct Snapshot: Codable {
        var entries: [Int]
        var notes: [UInt16]
        var eliminations: [UInt16]
    }
    private var eliminations = Array(repeating: UInt16(0), count: 81)
    private var past: [Snapshot] = []
    private var future: [Snapshot] = []
    private var valid: Bool

    init(puzzle: Puzzle) {
        self.puzzle = puzzle
        let checked = puzzle.isValid
        valid = checked
        entries = checked ? puzzle.givens : Array(repeating: 0, count: 81)
        notes = Array(repeating: 0, count: 81)
    }
    private enum CodingKeys: String, CodingKey { case puzzle, entries, notes, eliminations, past, future }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let p = try c.decode(Puzzle.self, forKey: .puzzle)
        guard p.isValid else { throw DecodingError.dataCorruptedError(forKey: .puzzle, in: c, debugDescription: "Invalid puzzle") }
        let e = try c.decode([Int].self, forKey: .entries)
        let n = try c.decode([UInt16].self, forKey: .notes)
        let eliminated = try c.decodeIfPresent([UInt16].self, forKey: .eliminations) ?? Array(repeating: 0, count: 81)
        let previous = try c.decodeIfPresent([Snapshot].self, forKey: .past) ?? []
        let next = try c.decodeIfPresent([Snapshot].self, forKey: .future) ?? []
        func acceptable(_ s: Snapshot) -> Bool {
            guard s.entries.count == 81, s.notes.count == 81, s.eliminations.count == 81 else { return false }
            for i in 0..<81 {
                let entry: Int = s.entries[i]
                let given: Int = p.givens[i]
                let note: UInt16 = s.notes[i]
                let eliminated: UInt16 = s.eliminations[i]
                guard entry >= 0, entry <= 9 else { return false }
                guard note & ~allDigits == 0, eliminated & ~allDigits == 0 else { return false }
                guard eliminated & bit(p.solution[i]) == 0 else { return false }
                guard given == 0 || entry == given else { return false }
                guard entry == 0 || note == 0 else { return false }
            }
            return true
        }
        guard acceptable(Snapshot(entries: e, notes: n, eliminations: eliminated)), previous.allSatisfy(acceptable), next.allSatisfy(acceptable) else {
            throw DecodingError.dataCorruptedError(forKey: .entries, in: c, debugDescription: "Invalid game state")
        }
        puzzle = p; entries = e; notes = n; eliminations = eliminated; past = previous; future = next; valid = true
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(puzzle, forKey: .puzzle); try c.encode(entries, forKey: .entries)
        try c.encode(notes, forKey: .notes); try c.encode(past, forKey: .past); try c.encode(future, forKey: .future)
        try c.encode(eliminations, forKey: .eliminations)
    }
    var solved: Bool { valid && entries == puzzle.solution }
    var mistakes: Set<Int> {
        guard valid else { return [] }
        return Set((0..<81).filter { entries[$0] != 0 && entries[$0] != puzzle.solution[$0] })
    }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var remainingDigits: [Int] {
        var counts = Array(repeating: 9, count: 9)
        for n in entries where n != 0 { counts[n - 1] = max(0, counts[n - 1] - 1) }
        return counts
    }
    func candidateMask(at i: Int, automatic: Bool) -> UInt16 {
        guard entries.indices.contains(i), entries[i] == 0 else { return 0 }
        return automatic ? possible(i) : notes[i]
    }
    static func peers(_ i: Int) -> [Int] { (0..<81).contains(i) ? peerTable[i] : [] }
    func possible(_ i: Int) -> UInt16 {
        guard valid, (0..<81).contains(i) else { return 0 }
        return candidates(entries, i) & ~eliminations[i]
    }
    private mutating func record() { past.append(Snapshot(entries: entries, notes: notes, eliminations: eliminations)); future.removeAll() }
    mutating func input(_ n: Int, at i: Int, pencil: Bool, autoClear: Bool) {
        guard valid, (0..<81).contains(i), (0...9).contains(n), puzzle.givens[i] == 0 else { return }
        if pencil {
            guard n != 0, entries[i] == 0 else { return }
            record(); notes[i] ^= bit(n); return
        }
        guard entries[i] != n || notes[i] != 0 else { return }
        record()
        if entries[i] != 0 || n != puzzle.solution[i] { eliminations = Array(repeating: 0, count: 81) }
        entries[i] = n; notes[i] = 0
        if autoClear && n != 0 { for p in peerTable[i] { notes[p] &= ~bit(n) } }
    }
    mutating func fillNotes() {
        guard valid else { return }
        let updated = (0..<81).map { possible($0) }
        guard updated != notes else { return }
        record(); notes = updated
    }
    mutating func undo() {
        guard let s = past.popLast() else { return }
        future.append(Snapshot(entries: entries, notes: notes, eliminations: eliminations)); entries = s.entries; notes = s.notes; eliminations = s.eliminations
    }
    mutating func redo() {
        guard let s = future.popLast() else { return }
        past.append(Snapshot(entries: entries, notes: notes, eliminations: eliminations)); entries = s.entries; notes = s.notes; eliminations = s.eliminations
    }
    mutating func reset() {
        guard valid, entries != puzzle.givens || notes.contains(where: { $0 != 0 }) || eliminations.contains(where: { $0 != 0 }) else { return }
        record(); entries = puzzle.givens; notes = Array(repeating: 0, count: 81); eliminations = Array(repeating: 0, count: 81)
    }
    func hint() -> SudokuHint? {
        guard valid, mistakes.isEmpty, !solved else { return nil }
        let masks = (0..<81).map { possible($0) }
        for i in 0..<81 where masks[i].nonzeroBitCount == 1 {
            let n = masks[i].trailingZeroBitCount
            if puzzle.solution[i] == n { return SudokuHint(index: i, digit: n, related: peerTable[i], technique: "Naked single") }
        }
        for unit in units { for n in 1...9 {
            let cells = unit.filter { masks[$0] & bit(n) != 0 }
            if cells.count == 1, puzzle.solution[cells[0]] == n {
                return SudokuHint(index: cells[0], digit: n, related: unit, technique: "Hidden single")
            }
        } }
        // A box's candidates confined to a row or column eliminate outside it.
        for box in units[18..<27] { for n in 1...9 {
            let cells = box.filter { masks[$0] & bit(n) != 0 }
            guard cells.count >= 2 else { continue }
            for unit in units[0..<18] where cells.allSatisfy({ unit.contains($0) }) {
                var removed: [Int: UInt16] = [:]
                for i in unit where !box.contains(i) && masks[i] & bit(n) != 0 && puzzle.solution[i] != n { removed[i] = bit(n) }
                if let first = removed.keys.sorted().first {
                    return SudokuHint(index: first, digit: 0, related: cells, technique: "Locked candidates", remove: removed)
                }
            }
        } }
        for unit in units {
            let pairCells = unit.filter { masks[$0].nonzeroBitCount == 2 }
            for a in pairCells { for b in pairCells where b > a && masks[a] == masks[b] {
                // Three cells with the same pair are not a naked pair.
                if pairCells.filter({ masks[$0] == masks[a] }).count != 2 { continue }
                var removed: [Int: UInt16] = [:]
                for i in unit where i != a && i != b {
                    let m = masks[i] & masks[a] & ~bit(puzzle.solution[i])
                    if m != 0 { removed[i] = m }
                }
                if let first = removed.keys.sorted().first {
                    return SudokuHint(index: first, digit: 0, related: [a, b], technique: "Naked pair", remove: removed)
                }
            } }
        }
        // X-wing: two lines confine a digit to the same two perpendicular lines.
        for transpose in [false, true] {
            func cell(_ a: Int, _ b: Int) -> Int { transpose ? b * 9 + a : a * 9 + b }
            for n in 1...9 {
                let digit = bit(n)
                let places = (0..<9).map { a in (0..<9).filter { masks[cell(a, $0)] & digit != 0 } }
                for a in 0..<8 where places[a].count == 2 {
                    for b in (a + 1)..<9 where places[b] == places[a] {
                        var removed: [Int: UInt16] = [:]
                        for line in 0..<9 where line != a && line != b {
                            for p in places[a] {
                                let i = cell(line, p)
                                if masks[i] & digit != 0 && puzzle.solution[i] != n { removed[i] = digit }
                            }
                        }
                        if let first = removed.keys.sorted().first {
                            let corners = places[a].flatMap { [cell(a, $0), cell(b, $0)] }
                            return SudokuHint(index: first, digit: 0, related: corners, technique: "X-wing", remove: removed)
                        }
                    }
                }
            }
        }
        return nil
    }
    mutating func applyHint(_ hint: SudokuHint, autoClear: Bool) {
        // Only accept the currently justified deduction, not stale/forged hints.
        guard let current = self.hint(), current == hint else { return }
        if hint.digit != 0 { input(hint.digit, at: hint.index, pencil: false, autoClear: autoClear); return }
        record()
        for (i, mask) in hint.remove { notes[i] &= ~mask; eliminations[i] |= mask }
    }
}
