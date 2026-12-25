import Foundation

@main
struct GameTests {
    static func playing(_ moves: [Int]) -> Board {
        var board = Board()
        for move in moves { precondition(board.drop(move) != nil, "Move \(move) was rejected") }
        return board
    }

    static func scannedWinner(_ board: Board) -> Disc? {
        for window in Solver.windows {
            if let disc = board.disc(at: window[0]), window.allSatisfy({ board.disc(at: $0) == disc }) { return disc }
        }
        return nil
    }

    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        let fresh = Board()
        precondition(fresh.turn == .red && !fresh.isOver && (0..<7).allSatisfy { fresh.canDrop($0) })
        precondition(!fresh.canDrop(-1) && !fresh.canDrop(7))

        let vertical = playing([0, 1, 0, 1, 0, 1, 0])
        precondition(vertical.winner == .red && vertical.winningCells == [0, 7, 14, 21])
        let horizontal = playing([0, 0, 1, 1, 2, 2, 3])
        precondition(horizontal.winner == .red && horizontal.winningCells == [0, 1, 2, 3])
        let rising = playing([0, 1, 1, 2, 2, 3, 2, 3, 3, 5, 3])
        precondition(rising.winner == .red && rising.winningCells == [0, 8, 16, 24])
        let falling = playing([6, 5, 5, 4, 4, 3, 4, 3, 3, 1, 3])
        precondition(falling.winner == .red && falling.winningCells == [6, 12, 18, 24])
        let yellow = playing([0, 1, 0, 1, 0, 1, 6, 1])
        precondition(yellow.winner == .yellow && !yellow.canDrop(2))
        print("Wins detected across, up, and on both diagonals; play stops after a win")

        var column = playing([0, 0, 0, 0, 0, 0])
        precondition(!column.canDrop(0) && column.drop(0) == nil && column.winner == nil && column.turn == .red)
        var undone = horizontal
        undone.undo()
        precondition(undone.winner == nil && undone.turn == .red && undone.disc(at: 3) == nil && undone.canDrop(3))
        column.undo()
        precondition(column.canDrop(0) && column.turn == .yellow)
        print("Full columns are refused and undo restores the previous position")

        var yellowFirst = Board(first: .yellow)
        precondition(yellowFirst.turn == .yellow)
        let firstCell = yellowFirst.drop(3)!
        precondition(yellowFirst.disc(at: firstCell) == .yellow && yellowFirst.turn == .red)
        yellowFirst.undo()
        precondition(yellowFirst.turn == .yellow && yellowFirst.placements.isEmpty)
        var iphoneOpens = Board(first: .yellow)
        iphoneOpens.drop(Solver.bestMove(for: iphoneOpens, level: .hard)!)
        precondition(iphoneOpens.placements.count == 1 && iphoneOpens.turn == .red)
        let iphoneWins = { () -> Board in var b = Board(first: .yellow); for m in [0, 6, 1, 6, 2, 5] { b.drop(m) }; return b }()
        precondition(iphoneWins.turn == .yellow && Solver.bestMove(for: iphoneWins, level: .medium) == 3)
        print("Colours stay fixed when the iPhone moves first: it plays Yellow and still finds wins")

        for tone in [Tone.drop(.red), .drop(.yellow), .win, .lose, .draw] {
            let wav = Synth.wav(tone)
            let samples = Synth.samples(tone)
            precondition(Array(wav[0..<4]) == Array("RIFF".utf8) && Array(wav[8..<16]) == Array("WAVEfmt ".utf8))
            precondition(wav.count == 44 + samples.count * 2)
            let seconds = Double(samples.count) / Double(Synth.sampleRate)
            precondition(seconds > 0.05 && seconds < 0.8, "\(tone) lasts \(seconds) s")
            precondition(samples.contains { abs(Int($0)) > 3000 }, "\(tone) is silent")
            precondition(abs(Int(samples.first!)) < 200 && abs(Int(samples.last!)) < 400, "\(tone) clicks")
        }
        precondition(Synth.samples(.drop(.red)) != Synth.samples(.drop(.yellow)))
        print("All five sounds are valid, audible, short WAVs without clicks")

        var draws = 0, wins = 0
        for _ in 0..<3000 {
            var board = Board()
            while !board.isOver {
                let legal = (0..<7).filter { board.canDrop($0) }
                let move = legal.randomElement()!
                let mover = board.turn
                let expectWin = board.wouldWin(move, for: mover)
                board.drop(move)
                precondition(board.winner == scannedWinner(board), "Winner mismatch")
                precondition(expectWin == (board.winner == mover), "wouldWin mismatch")
            }
            if board.isDraw { draws += 1 } else { wins += 1 }
        }
        precondition(draws + wins == 3000)
        print("3000 random games: winner always matches a full-board scan (\(wins) wins, \(draws) draws)")

        for level in Level.allCases {
            // Red has three across the bottom and can win in column 3.
            let threat = playing([0, 0, 1, 1, 2, 2])
            for _ in 0..<20 { precondition(Solver.bestMove(for: threat, level: level) == 3, "\(level) missed a win") }
        }
        for level in [Level.medium, .hard] {
            // Yellow to move must block red in column 3.
            let block = playing([0, 6, 1, 6, 2])
            for _ in 0..<10 { precondition(Solver.bestMove(for: block, level: level) == 3, "\(level) did not block") }
        }
        precondition(Solver.bestMove(for: horizontal, level: .hard) == nil)
        print("The iPhone always takes a win; Medium and Hard always block")

        for _ in 0..<300 {
            var board = Board()
            for _ in 0..<Int.random(in: 0..<30) {
                guard !board.isOver, let move = (0..<7).filter({ board.canDrop($0) }).randomElement() else { break }
                board.drop(move)
            }
            if board.isOver { continue }
            let move = Solver.bestMove(for: board, level: .medium)!
            precondition(board.canDrop(move), "Solver chose a full column")
        }
        print("Solver only picks open columns")

        var hardWins = 0, hardLosses = 0
        for game in 0..<24 {
            var board = Board()
            let hardIsRed = game % 2 == 0
            while !board.isOver {
                let level: Level = (board.turn == .red) == hardIsRed ? .hard : .easy
                board.drop(Solver.bestMove(for: board, level: level)!)
            }
            if let winner = board.winner {
                if (winner == .red) == hardIsRed { hardWins += 1 } else { hardLosses += 1 }
            }
        }
        // Measured 196 wins / 2 losses / 2 draws in 200 games, so allow rare upsets.
        precondition(hardWins >= 20 && hardLosses <= 2, "Hard won \(hardWins), lost \(hardLosses)")
        print("Hard beat Easy in \(hardWins) of 24 games (\(hardLosses) losses)")

        let start = Date()
        _ = Solver.bestMove(for: Board(), level: .hard)
        _ = Solver.bestMove(for: playing([3, 3, 2, 4]), level: .hard)
        let seconds = Date().timeIntervalSince(start)
        precondition(seconds < 3)
        print(String(format: "Two Hard moves took %.2f s on the test machine", seconds))

        for (width, height): (Double, Double) in [(358, 420), (343, 300), (390, 520), (700, 300)] {
            let cell = BoardLayout.cellSize(width: width, height: height)
            precondition(cell > 0 && cell * 7 <= width && cell * 6 <= height)
            precondition(width - cell * 7 < 7 || height - cell * 6 < 6)
        }
        precondition(BoardLayout.cellSize(width: 358, height: 0) == 0)
        print("The 7 × 6 board fits the available space")
    }
}
