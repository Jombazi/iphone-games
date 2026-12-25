import Foundation

// macOS: xcrun swiftc -O -parse-as-library apps/sudoku/Shared.swift apps/sudoku/SudokuTests.swift -o /tmp/sudoku-tests && /tmp/sudoku-tests
// Linux (when Swift is installed): swiftc -O -parse-as-library apps/sudoku/Shared.swift apps/sudoku/SudokuTests.swift -o /tmp/sudoku-tests && /tmp/sudoku-tests
@main struct SudokuTests {
    static func main() throws {
        try testPlayControls()
        for difficulty in Difficulty.allCases {
            for seed in [UInt64(0), 1, 42, UInt64.max] {
                let puzzle = Puzzle.make(difficulty, seed: seed)
                precondition(puzzle == Puzzle.make(difficulty, seed: seed))
                precondition(puzzle.difficulty == difficulty && puzzle.isValid)
                precondition(puzzle.solution.count == 81 && puzzle.givens.count == 81)
                precondition(puzzle.givens.indices.allSatisfy { puzzle.givens[$0] == 0 || puzzle.givens[$0] == puzzle.solution[$0] })
                var guided = SudokuGame(puzzle: puzzle)
                let techniques = ["Naked single", "Hidden single", "Locked candidates", "Naked pair", "X-wing"]
                var progress = 0
                var hardest = 0
                while !guided.solved {
                    guard let hint = guided.hint(), let rank = techniques.firstIndex(of: hint.technique), progress < 729 else {
                        fatalError("Logical hints stalled for \(difficulty) seed \(seed)")
                    }
                    hardest = max(hardest, rank)
                    guided.applyHint(hint, autoClear: true)
                    for (i, removed) in hint.remove { precondition(guided.possible(i) & removed == 0) }
                    progress += 1
                }
                precondition(hardest == Difficulty.allCases.firstIndex(of: difficulty)!, "Difficulty rating mismatch: \(difficulty) seed \(seed) uses rank \(hardest)")
                var game = SudokuGame(puzzle: puzzle)
                let i = puzzle.givens.firstIndex(of: 0)!
                let n = puzzle.solution[i]
                precondition(game.possible(i) & (1 << n) != 0)
                game.input(n, at: i, pencil: true, autoClear: false)
                precondition(game.notes[i] == (1 << n) && game.canUndo)
                game.input(n, at: i, pencil: false, autoClear: true)
                precondition(game.entries[i] == n && game.notes[i] == 0)
                game.undo(); precondition(game.entries[i] == 0 && game.notes[i] == (1 << n))
                game.redo(); precondition(game.entries[i] == n && game.notes[i] == 0)
                game.reset(); precondition(game.entries == puzzle.givens && game.notes.allSatisfy { $0 == 0 })
                game.fillNotes(); precondition(game.notes[i] == game.possible(i))
                let restored = try JSONDecoder().decode(SudokuGame.self, from: JSONEncoder().encode(game))
                precondition(restored.entries == game.entries && restored.notes == game.notes)
                if let h = game.hint() {
                    if h.digit != 0 { precondition(h.digit == puzzle.solution[h.index]) }
                    for (cell, mask) in h.remove { precondition(mask & (1 << puzzle.solution[cell]) == 0) }
                    game.applyHint(h, autoClear: true)
                }
                let wrong = n == 9 ? 1 : n + 1
                game.input(wrong, at: i, pencil: false, autoClear: false)
                precondition(game.mistakes.contains(i) && game.hint() == nil)
                game.input(9, at: -1, pencil: false, autoClear: false)
                game.input(10, at: i, pencil: false, autoClear: false)
                precondition(game.entries[i] == wrong)
            }
        }
        let p = Puzzle.make(.easy, seed: 2)
        var g = SudokuGame(puzzle: p)
        let cells = p.givens.indices.filter { p.givens[$0] == 0 }
        let i = cells[0], digit = p.solution[i]
        if let peer = cells.first(where: { $0 != i && SudokuGame.peers(i).contains($0) }) {
            g.input(digit, at: peer, pencil: true, autoClear: false)
            g.input(digit, at: i, pencil: false, autoClear: true)
            precondition(g.notes[peer] & (1 << digit) == 0)
            g.undo(); precondition(g.notes[peer] & (1 << digit) != 0)
            g.redo(); precondition(g.notes[peer] & (1 << digit) == 0)
        }
        let invalid = Puzzle(givens: [1], solution: [1], difficulty: .easy)
        var rejected = SudokuGame(puzzle: invalid)
        rejected.input(1, at: 0, pencil: false, autoClear: true)
        precondition(!invalid.isValid && !rejected.solved && rejected.hint() == nil)
        var completed = SudokuGame(puzzle: p)
        for i in p.givens.indices where p.givens[i] == 0 {
            completed.input(p.solution[i], at: i, pencil: false, autoClear: false)
        }
        precondition(completed.solved && completed.mistakes.isEmpty && completed.hint() == nil)
        completed.undo(); precondition(!completed.solved)
        completed.redo(); precondition(completed.solved)
        let badData = try JSONEncoder().encode(invalid)
        precondition((try? JSONDecoder().decode(SudokuGame.self, from: badData)) == nil)
        print("Sudoku tests passed")
    }

    static func testPlayControls() throws {
        let p = Puzzle.make(.easy, seed: 17)
        var game = SudokuGame(puzzle: p)
        let i = p.givens.firstIndex(of: 0)!
        let n = p.solution[i]
        game.input(n, at: i, pencil: true, autoClear: false)
        let manual = game.candidateMask(at: i, automatic: false)
        precondition(manual == (1 << n))
        precondition(game.candidateMask(at: i, automatic: true) == game.possible(i))
        precondition(game.candidateMask(at: i, automatic: false) == manual)
        let before = game.remainingDigits
        precondition(before.count == 9)
        game.input(n, at: i, pencil: false, autoClear: false)
        precondition(game.remainingDigits[n - 1] == before[n - 1] - 1)
        game.undo()
        precondition(game.remainingDigits == before)

        // Equivalent snapshots to the old app's active tap path, without UI rendering or disk IO.
        for _ in 0..<1000 { game.input(n, at: i, pencil: true, autoClear: false) }
        let gameAtStart = game
        var synchronous: [Double] = [], mutation: [Double] = []
        for _ in 0..<50 {
            let started = ProcessInfo.processInfo.systemUptime
            game.input(n, at: i, pencil: true, autoClear: false)
            let updated = ProcessInfo.processInfo.systemUptime
            let data = try JSONEncoder().encode(game)
            precondition(!data.isEmpty)
            synchronous.append((ProcessInfo.processInfo.systemUptime - started) * 1000)
            mutation.append((updated - started) * 1000)
        }
        precondition(game.notes == gameAtStart.notes)
        print(String(format: "Tap-path benchmark (50 edits with long undo history; macOS logic only): median mutation %.3f ms, with inline JSON encoding %.3f ms", mutation.sorted()[25], synchronous.sorted()[25]))
    }
}
