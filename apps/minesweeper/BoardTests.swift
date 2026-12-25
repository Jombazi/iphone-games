@main
struct BoardTests {
    static func main() {
        testNoGuessing()
        guard Minefield.cellCount == 96 else { fatalError("Expected an 8-column × 12-row board") }
        for (width, height): (Double, Double) in [(352, 528), (304, 403), (452, 310), (480, 628)] {
            let size = BoardLayout.tileSize(width: width, height: height)
            precondition(size > 0 && size * 8 <= width && size * 12 <= height)
            precondition(width - size * 8 < 8 || height - size * 12 < 12)
        }
        precondition(BoardLayout.tileSize(width: 352, height: 528) == 44)
        precondition(BoardLayout.tileSize(width: 352, height: 0) == 0)
        print("All 96 tiles fit the available board space in portrait and landscape")
        for first in 0..<Minefield.cellCount {
            var board = Minefield()
            board.reveal(first)
            precondition(board.mineLocations.count == Difficulty.classic.mineCount)
            precondition(!board.mineLocations.contains(first))
            precondition(board.revealed.contains(first))
            precondition(board.adjacentMines(to: first) == 0)
            for cell in 0..<Minefield.cellCount {
                let adjacent = board.mineLocations.filter { mine in
                    mine != cell && abs(mine / 8 - cell / 8) <= 1 && abs(mine % 8 - cell % 8) <= 1
                }.count
                precondition(board.adjacentMines(to: cell) == adjacent)
            }
            precondition(board.revealed.count >= 4)
        }
        print("All 96 opening positions: safe start, correct counts, and area reveal")

        var flagged = Minefield()
        flagged.toggleFlag(1)
        precondition(flagged.flags == [1] && flagged.minesRemaining == 14)
        flagged.reveal(1)
        precondition(flagged.phase == .ready && flagged.revealed.isEmpty)
        flagged.reveal(0)
        precondition(!flagged.revealed.contains(1))
        flagged.toggleFlag(1)
        flagged.reveal(1)
        precondition(flagged.revealed.contains(1))
        flagged.toggleFlag(1)
        precondition(flagged.flags.isEmpty && flagged.minesRemaining == 15)
        print("Flags block direct and automatic reveals; revealed cells cannot be flagged")

        var lost = Minefield()
        lost.reveal(0)
        precondition(lost.phase == .playing)
        let mine = lost.mineLocations.min()!
        lost.reveal(mine)
        precondition(lost.phase == .lost && lost.hitMine == mine)
        let before = lost.revealed
        let covered = (0..<Minefield.cellCount).first { !before.contains($0) && $0 != mine }!
        lost.reveal(covered)
        lost.toggleFlag(covered)
        precondition(lost.revealed == before && lost.flags.isEmpty)
        print("Hitting a mine ends the game and freezes the board")

        var won = Minefield()
        won.reveal(0)
        for cell in 0..<Minefield.cellCount where !won.mineLocations.contains(cell) {
            won.reveal(cell)
        }
        precondition(won.phase == .won && won.revealed.count == 81 && won.hitMine == nil)
        won.reveal(won.mineLocations.min()!)
        precondition(won.phase == .won)
        print("Revealing every safe square wins without requiring flags")

        won = Minefield()
        precondition(won.phase == .ready && won.revealed.isEmpty && won.mineLocations.isEmpty && won.flags.isEmpty)
        print("New game clears the board")

        for (difficulty, mineCount): (Difficulty, Int) in [(.easy, 9), (.classic, 15), (.hard, 24)] {
            for index in 0..<Minefield.cellCount {
                var round = Minefield(difficulty: difficulty)
                precondition(round.minesRemaining == mineCount)
                round.reveal(index)
                precondition(round.mineLocations.count == mineCount)
                precondition(round.adjacentMines(to: index) == 0)
                for cell in 0..<Minefield.cellCount where !round.mineLocations.contains(cell) {
                    round.reveal(cell)
                }
                precondition(round.phase == .won && round.minesRemaining == 0)
            }
        }
        print("Every difficulty uses its own mine count and preserves a safe start and correct win condition")

        guard Minefield.flagHoldDuration == 0.25 else { fatalError("Flagging must use a quarter-second hold") }
        var input = Minefield()
        input.interact(at: 0, held: true, flagMode: false)
        precondition(input.flags == [0] && input.revealed.isEmpty && input.phase == .ready)
        input.interact(at: 0, held: true, flagMode: false)
        precondition(input.flags.isEmpty && input.revealed.isEmpty && input.phase == .ready)
        input.interact(at: 0, held: false, flagMode: true)
        precondition(input.flags == [0] && input.phase == .ready)
        input.interact(at: 0, held: false, flagMode: false)
        precondition(input.flags == [0] && input.phase == .ready)
        input.interact(at: 0, held: true, flagMode: true)
        input.interact(at: 0, held: false, flagMode: false)
        precondition(input.revealed.contains(0) && input.flags.isEmpty)
        print("Holding toggles a flag without revealing; taps respect the selected mode")

        var sample: (Minefield, Int, Int, [Int])?
        for _ in 0..<64 {
            var board = Minefield()
            board.reveal(0)
            for index in board.revealed.sorted() where board.adjacentMines(to: index) == 1 {
                let covered = (0..<Minefield.cellCount).filter { cell in
                    !board.revealed.contains(cell) && abs(cell / 8 - index / 8) <= 1 && abs(cell % 8 - index % 8) <= 1
                }
                let safe = covered.filter { !board.mineLocations.contains($0) }
                if safe.count >= 2, let mine = covered.first(where: { board.mineLocations.contains($0) }) {
                    sample = (board, index, mine, safe)
                    break
                }
            }
            if sample != nil { break }
        }
        guard let (board, number, mine, safe) = sample else { fatalError("No partly covered 1 found") }
        let expectedHighlight = Set(safe + [mine])
        var tooFew = board
        let peek = tooFew.interact(at: number, held: false, flagMode: false)
        guard Set(peek) == expectedHighlight else { fatalError("A numbered tap must highlight all covered neighbors, including diagonals") }
        precondition(tooFew.revealed == board.revealed && tooFew.phase == .playing)

        var tooMany = board
        tooMany.toggleFlag(mine)
        tooMany.toggleFlag(safe[0])
        precondition(Set(tooMany.interact(at: number, held: false, flagMode: true)) == expectedHighlight)
        precondition(tooMany.revealed == board.revealed && tooMany.phase == .playing)

        var correct = board
        correct.toggleFlag(mine)
        precondition(correct.interact(at: number, held: true, flagMode: false).isEmpty)
        precondition(correct.revealed == board.revealed)
        precondition(correct.interact(at: number, held: false, flagMode: false).isEmpty)
        guard safe.allSatisfy({ correct.revealed.contains($0) }) else { fatalError("Tapping a 1 beside its flagged mine should reveal every other neighbour") }
        precondition(correct.flags == [mine] && !correct.revealed.contains(mine))
        precondition(correct.phase == .playing || correct.phase == .won)
        let afterChord = correct.interact(at: number, held: false, flagMode: false)
        guard afterChord.isEmpty else { fatalError("A matching flag count with nothing left to reveal is a no-op") }

        var alternateMode = board
        alternateMode.toggleFlag(mine)
        alternateMode.interact(at: number, held: false, flagMode: true)
        precondition(alternateMode.revealed == correct.revealed && alternateMode.flags == correct.flags)

        var incorrect = board
        incorrect.toggleFlag(safe[0])
        incorrect.interact(at: number, held: false, flagMode: false)
        precondition(incorrect.phase == .lost && incorrect.hitMine == mine && incorrect.flags == [safe[0]])
        print("Number taps preview covered neighbors unless the flag count matches, then they reveal unflagged neighbors; a wrong flag can lose")
    }

    private static func testNoGuessing() {
        precondition(!Minefield().noGuessing, "Existing settings must still start in Classic mode")
        for difficulty in Difficulty.allCases {
            for first in 0..<Minefield.cellCount {
                var board = Minefield(difficulty: difficulty, noGuessing: true)
                precondition(board.safeHint() == nil)
                board.reveal(first)
                precondition(board.mineLocations.count == difficulty.mineCount && board.adjacentMines(to: first) == 0)
                while board.phase == .playing {
                    let before = board.revealed
                    guard let safe = board.safeHint() else { fatalError("No logical move at \(difficulty), first: \(first)") }
                    precondition(!before.contains(safe) && !board.mineLocations.contains(safe))
                    precondition(board.revealed == before && board.flags.isEmpty)
                    board.reveal(safe)
                    precondition(board.revealed.count > before.count)
                }
                precondition(board.phase == .won && board.safeHint() == nil)
            }
        }

        var flagged = Minefield(difficulty: .hard, noGuessing: true)
        flagged.reveal(41)
        guard let safe = flagged.safeHint() else { fatalError("Missing safe move") }
        flagged.toggleFlag(safe)
        let mine = flagged.mineLocations.min()!
        precondition(!flagged.mineLocations.contains(flagged.safeHint()!), "An incorrect flag must not make a mine look safe")
        flagged.reveal(mine)
        precondition(flagged.phase == .lost && flagged.safeHint() == nil)
        print("No Guessing is solvable from every start at every difficulty; hints never guess or trust player flags")
    }
}
