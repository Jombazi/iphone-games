import Foundation

enum Disc: Int8 {
    case red = 1
    case yellow = 2

    var other: Disc { self == .red ? .yellow : .red }
}

enum Level: String, CaseIterable {
    case easy = "Easy"
    case medium = "Medium"
    case hard = "Hard"

    var depth: Int {
        switch self {
        case .easy: return 2
        case .medium: return 4
        case .hard: return 9
        }
    }
}

/// A 7 × 6 board. Cell index = row * 7 + column, with row 0 at the bottom.
struct Board {
    static let columns = 7
    static let rows = 6
    static let cellCount = columns * rows
    private static let directions = [(1, 0), (0, 1), (1, 1), (1, -1)]

    private(set) var grid = [Int8](repeating: 0, count: cellCount)
    private(set) var heights = [Int](repeating: 0, count: columns)
    private(set) var placements: [Int] = []
    private(set) var turn: Disc
    private(set) var winningCells: Set<Int> = []

    /// `first` moves first; colours never change between games.
    init(first: Disc = .red) {
        turn = first
    }

    var winner: Disc? { winningCells.first.flatMap { Disc(rawValue: grid[$0]) } }
    var isFull: Bool { placements.count == Self.cellCount }
    var isDraw: Bool { winner == nil && isFull }
    var isOver: Bool { winner != nil || isFull }

    func disc(at index: Int) -> Disc? { Disc(rawValue: grid[index]) }
    func hasRoom(_ column: Int) -> Bool { (0..<Self.columns).contains(column) && heights[column] < Self.rows }
    func canDrop(_ column: Int) -> Bool { !isOver && hasRoom(column) }

    /// Plays a move for the UI and records any winning line. Returns the cell index.
    @discardableResult
    mutating func drop(_ column: Int) -> Int? {
        guard canDrop(column) else { return nil }
        let index = play(column)
        winningCells = lines(through: index)
        return index
    }

    /// Fast move without win bookkeeping (used by the solver).
    @discardableResult
    mutating func play(_ column: Int) -> Int {
        let index = heights[column] * Self.columns + column
        grid[index] = turn.rawValue
        heights[column] += 1
        placements.append(index)
        turn = turn.other
        return index
    }

    mutating func undo() {
        guard let index = placements.popLast() else { return }
        grid[index] = 0
        heights[index % Self.columns] -= 1
        turn = turn.other
        winningCells = []
    }

    /// Whether dropping `disc` in `column` would connect four.
    func wouldWin(_ column: Int, for disc: Disc) -> Bool {
        guard hasRoom(column) else { return false }
        let row = heights[column]
        for (dc, dr) in Self.directions {
            if 1 + run(column, row, dc, dr, disc.rawValue) + run(column, row, -dc, -dr, disc.rawValue) >= 4 {
                return true
            }
        }
        return false
    }

    private func run(_ column: Int, _ row: Int, _ dc: Int, _ dr: Int, _ value: Int8) -> Int {
        var count = 0
        var c = column + dc, r = row + dr
        while (0..<Self.columns).contains(c), (0..<Self.rows).contains(r), grid[r * Self.columns + c] == value {
            count += 1
            c += dc
            r += dr
        }
        return count
    }

    private func lines(through index: Int) -> Set<Int> {
        let value = grid[index]
        let column = index % Self.columns, row = index / Self.columns
        var cells: Set<Int> = []
        for (dc, dr) in Self.directions {
            var line = [index]
            for sign in [1, -1] {
                var c = column + dc * sign, r = row + dr * sign
                while (0..<Self.columns).contains(c), (0..<Self.rows).contains(r), grid[r * Self.columns + c] == value {
                    line.append(r * Self.columns + c)
                    c += dc * sign
                    r += dr * sign
                }
            }
            if line.count >= 4 { cells.formUnion(line) }
        }
        return cells
    }
}

enum Solver {
    static let order = [3, 2, 4, 1, 5, 0, 6]
    private static let win = 100_000

    static let windows: [[Int]] = {
        var result: [[Int]] = []
        for row in 0..<Board.rows {
            for column in 0..<Board.columns {
                for (dc, dr) in [(1, 0), (0, 1), (1, 1), (1, -1)] {
                    let cells = (0..<4).map { (column + dc * $0, row + dr * $0) }
                    if cells.allSatisfy({ (0..<Board.columns).contains($0.0) && (0..<Board.rows).contains($0.1) }) {
                        result.append(cells.map { $0.1 * Board.columns + $0.0 })
                    }
                }
            }
        }
        return result
    }()

    static func bestMove(for board: Board, level: Level) -> Int? {
        guard !board.isOver else { return nil }
        var board = board
        let me = board.turn
        let legal = order.filter { board.hasRoom($0) }
        if let winning = legal.first(where: { board.wouldWin($0, for: me) }) { return winning }
        if level == .easy, Double.random(in: 0..<1) < 0.35 { return legal.randomElement() }
        var best = Int.min
        var choices: [Int] = []
        for column in legal {
            board.play(column)
            let score = -negamax(&board, depth: level.depth - 1, alpha: -win * 2, beta: win * 2)
            board.undo()
            if score > best {
                best = score
                choices = [column]
            } else if score == best {
                choices.append(column)
            }
        }
        return level == .hard ? choices.first : choices.randomElement()
    }

    private static func negamax(_ board: inout Board, depth: Int, alpha: Int, beta: Int) -> Int {
        let me = board.turn
        let legal = order.filter { board.hasRoom($0) }
        if legal.isEmpty { return 0 }
        if legal.contains(where: { board.wouldWin($0, for: me) }) { return win + depth }
        if depth <= 0 { return evaluate(board, for: me) }
        var alpha = alpha
        var best = -win * 2
        for column in legal {
            board.play(column)
            let score = -negamax(&board, depth: depth - 1, alpha: -beta, beta: -alpha)
            board.undo()
            best = max(best, score)
            alpha = max(alpha, score)
            if alpha >= beta { break }
        }
        return best
    }

    static func evaluate(_ board: Board, for disc: Disc) -> Int {
        let me = disc.rawValue, them = disc.other.rawValue
        var score = 0
        for row in 0..<Board.rows {
            let value = board.grid[row * Board.columns + 3]
            if value == me { score += 3 } else if value == them { score -= 3 }
        }
        for window in windows {
            var mine = 0, theirs = 0
            for index in window {
                let value = board.grid[index]
                if value == me { mine += 1 } else if value == them { theirs += 1 }
            }
            if theirs == 0 {
                score += mine == 3 ? 5 : (mine == 2 ? 2 : 0)
            } else if mine == 0 {
                score -= theirs == 3 ? 5 : (theirs == 2 ? 2 : 0)
            }
        }
        return score
    }
}

enum BoardLayout {
    /// Largest whole-point cell size that fits the 7 × 6 board in the space.
    static func cellSize(width: Double, height: Double) -> Double {
        guard width > 0, height > 0 else { return 0 }
        return min(width / Double(Board.columns), height / Double(Board.rows)).rounded(.down)
    }
}

enum Tone {
    case drop(Disc), win, lose, draw

    /// Notes as (frequency Hz, seconds); frequency 0 is a rest.
    var notes: [(Double, Double)] {
        switch self {
        case .drop(let disc): return [(disc == .red ? 196 : 262, 0.09)]
        case .win: return [(523, 0.11), (659, 0.11), (784, 0.11), (1047, 0.3)]
        case .lose: return [(392, 0.16), (330, 0.16), (262, 0.36)]
        case .draw: return [(440, 0.16), (0, 0.05), (440, 0.22)]
        }
    }
}

enum Synth {
    static let sampleRate = 44_100

    /// 16-bit mono PCM samples with a short attack and exponential decay (no clicks).
    static func samples(_ tone: Tone) -> [Int16] {
        var out: [Int16] = []
        for (frequency, seconds) in tone.notes {
            let count = Int(Double(sampleRate) * seconds)
            for i in 0..<count {
                guard frequency > 0 else { out.append(0); continue }
                let t = Double(i) / Double(sampleRate)
                let attack = min(1, t / 0.004)
                let release = min(1, Double(count - i) / (0.01 * Double(sampleRate)))
                let decay = exp(-t * (tone.isDrop ? 38 : 7))
                var value = sin(2 * .pi * frequency * t) + 0.35 * sin(4 * .pi * frequency * t)
                if tone.isDrop { value += 0.5 * sin(2 * .pi * frequency * 0.5 * t) }
                out.append(Int16(max(-1, min(1, value * 0.42 * attack * release * decay)) * Double(Int16.max)))
            }
        }
        return out
    }

    static func wav(_ tone: Tone) -> [UInt8] {
        let pcm = samples(tone)
        var bytes: [UInt8] = []
        func ascii(_ text: String) { bytes += Array(text.utf8) }
        func u32(_ v: Int) { bytes += withUnsafeBytes(of: UInt32(v).littleEndian, Array.init) }
        func u16(_ v: Int) { bytes += withUnsafeBytes(of: UInt16(v).littleEndian, Array.init) }
        ascii("RIFF"); u32(36 + pcm.count * 2); ascii("WAVE")
        ascii("fmt "); u32(16); u16(1); u16(1); u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        ascii("data"); u32(pcm.count * 2)
        for sample in pcm { bytes += withUnsafeBytes(of: sample.littleEndian, Array.init) }
        return bytes
    }
}

extension Tone {
    var isDrop: Bool { if case .drop = self { return true } else { return false } }
}

#if os(iOS)
import AVFoundation
import Foundation
import SwiftUI
import UIKit

final class SoundPlayer {
    static let shared = SoundPlayer()
    private var players: [String: AVAudioPlayer] = [:]
    private var configured = false

    func play(_ tone: Tone) {
        if !configured {
            // Ambient: respects the silent switch and mixes with music.
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
            configured = true
        }
        let key = "\(tone)"
        if players[key] == nil {
            players[key] = try? AVAudioPlayer(data: Data(Synth.wav(tone)))
            players[key]?.prepareToPlay()
        }
        guard let player = players[key] else { return }
        player.currentTime = 0
        player.play()
    }
}

@main
struct FourInARowApp: App {
    var body: some Scene {
        WindowGroup { GameView().preferredColorScheme(.dark) }
    }
}

enum Mode: String, CaseIterable {
    case computer = "Against iPhone"
    case friend = "Two players"
}

enum Starter: String, CaseIterable {
    case you = "You"
    case iphone = "iPhone"
    case alternate = "Take turns"
}

private struct Tally {
    var left = 0
    var right = 0
    var draws = 0
}

private enum Palette {
    static let backgroundTop = Color(red: 0.09, green: 0.12, blue: 0.27)
    static let backgroundBottom = Color(red: 0.03, green: 0.04, blue: 0.11)
    static let boardTop = Color(red: 0.20, green: 0.45, blue: 1.0)
    static let boardBottom = Color(red: 0.10, green: 0.30, blue: 0.86)
    static let boardRim = Color(red: 0.50, green: 0.70, blue: 1.0)
    static let boardBase = Color(red: 0.05, green: 0.15, blue: 0.48)
    static let hole = Color(red: 0.04, green: 0.06, blue: 0.20)
    static let card = Color.white.opacity(0.07)

    static func base(_ disc: Disc) -> Color {
        disc == .red ? Color(red: 1.0, green: 0.19, blue: 0.27) : Color(red: 1.0, green: 0.80, blue: 0.0)
    }
    static func light(_ disc: Disc) -> Color {
        disc == .red ? Color(red: 1.0, green: 0.47, blue: 0.52) : Color(red: 1.0, green: 0.93, blue: 0.45)
    }
    static func dark(_ disc: Disc) -> Color {
        disc == .red ? Color(red: 0.72, green: 0.05, blue: 0.14) : Color(red: 0.85, green: 0.55, blue: 0.0)
    }
}

/// Opaque, glossy checker-style disc.
private struct DiscView: View {
    let disc: Disc

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            ZStack {
                Circle().fill(LinearGradient(colors: [Palette.light(disc), Palette.base(disc), Palette.dark(disc)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle()
                    .inset(by: size * 0.17)
                    .fill(Palette.base(disc))
                Circle()
                    .inset(by: size * 0.17)
                    .strokeBorder(LinearGradient(colors: [Palette.dark(disc), Palette.light(disc)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing),
                                  lineWidth: max(1.5, size * 0.05))
                Ellipse()
                    .fill(Color.white.opacity(0.45))
                    .frame(width: size * 0.34, height: size * 0.18)
                    .rotationEffect(.degrees(-35))
                    .offset(x: -size * 0.18, y: -size * 0.22)
                    .blur(radius: size * 0.03)
                Circle().strokeBorder(Palette.dark(disc), lineWidth: max(1, size * 0.03))
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Gentle repeating pulse, scoped to one winning disc so it can't leak into other animations.
private struct WinPulse: ViewModifier {
    let active: Bool
    @State private var up = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(active && up ? 1.07 : 1)
            .onAppear { if active { start() } }
            .onChange(of: active) { on in if on { start() } else { up = false } }
    }

    private func start() {
        withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { up = true }
    }
}

/// Recessed empty slot.
private struct HoleView: View {
    var body: some View {
        Circle()
            .fill(Palette.hole)
            .overlay(Circle().strokeBorder(LinearGradient(colors: [.black.opacity(0.7), .clear],
                                                          startPoint: .top, endPoint: .bottom), lineWidth: 4))
            .overlay(Circle().strokeBorder(LinearGradient(colors: [.clear, Palette.boardRim.opacity(0.55)],
                                                          startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
    }
}

private struct GameView: View {
    @AppStorage("mode") private var mode = Mode.computer
    @AppStorage("level") private var level = Level.medium
    @AppStorage("starter") private var starter = Starter.alternate
    @AppStorage("sound") private var sound = false

    @State private var board = Board()
    @State private var humanStarts = true
    @State private var thinking = false
    @State private var tally = Tally()
    @State private var game = 0
    @State private var showingSettings = false

    /// You are always Red; only who moves first changes.
    private let humanDisc = Disc.red
    private var humansTurn: Bool { mode == .friend || board.turn == humanDisc }

    var body: some View {
        VStack(spacing: 14) {
            topBar
            players
            status
            boardView
            controls
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(colors: [Palette.backgroundTop, Palette.backgroundBottom], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
        .sheet(isPresented: $showingSettings) { settings }
        .onChange(of: mode) { _ in
            tally = Tally()
            newGame(switchSides: false)
        }
        .onChange(of: starter) { _ in newGame(switchSides: false) }
        .onChange(of: level) { _ in newGame(switchSides: false) }
        .onAppear {
            guard game == 0 else { return }
            newGame(switchSides: false)
            loadDemo()
        }
    }

    /// `-demo 3,3,2` launch argument: preset moves, used only for simulator screenshots.
    private func loadDemo() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demo"), i + 1 < args.count else { return }
        var demo = Board()
        for column in args[i + 1].split(separator: ",").compactMap({ Int($0) }) { demo.drop(column) }
        board = demo
        if args.contains("-demoSettings") { showingSettings = true }
    }

    private var names: (String, String) { mode == .computer ? ("You", "iPhone") : ("Red", "Yellow") }
    private let leftDisc = Disc.red

    private var topBar: some View {
        HStack {
            Text("Four in a Row")
                .font(.system(.title2, design: .rounded).weight(.heavy))
                .foregroundStyle(.white)
            Spacer()
            Button { showingSettings = true } label: {
                Image(systemName: "gearshape.fill")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .background(Palette.card, in: Circle())
            }
            .accessibilityLabel("Settings")
        }
    }

    private var players: some View {
        HStack(spacing: 12) {
            playerCard(names.0, leftDisc, tally.left)
            if tally.draws > 0 {
                VStack(spacing: 2) {
                    Text("\(tally.draws)").font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
                    Text("draws").font(.caption2.weight(.semibold)).textCase(.uppercase)
                }
                .foregroundStyle(.white.opacity(0.6))
            }
            playerCard(names.1, leftDisc.other, tally.right)
        }
    }

    private func playerCard(_ name: String, _ disc: Disc, _ score: Int) -> some View {
        let active = board.isOver ? board.winner == disc : board.turn == disc
        return HStack(spacing: 10) {
            DiscView(disc: disc).frame(width: 34, height: 34)
            Text(name)
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Text("\(score)")
                .font(.system(.title, design: .rounded).weight(.black))
                .monospacedDigit()
                .foregroundStyle(Palette.light(disc))
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 58)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(active ? Palette.base(disc).opacity(0.22) : Palette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(active ? Palette.base(disc) : Color.white.opacity(0.08), lineWidth: active ? 2.5 : 1)
        )
        .shadow(color: active ? Palette.base(disc).opacity(0.5) : .clear, radius: 12)
        .animation(.easeInOut(duration: 0.25), value: active)
        .accessibilityElement(children: .combine)
    }

    private var statusText: String {
        if let winner = board.winner {
            if mode == .computer { return winner == humanDisc ? "You win!" : "iPhone wins" }
            return winner == .red ? "Red wins!" : "Yellow wins!"
        }
        if board.isDraw { return "It's a draw" }
        if thinking { return "iPhone is thinking…" }
        if mode == .computer { return "Your turn" }
        return board.turn == .red ? "Red's turn" : "Yellow's turn"
    }

    private var statusColor: Color {
        if board.isDraw { return .white }
        return Palette.light(board.winner ?? board.turn)
    }

    private var status: some View {
        Text(statusText)
            .font(.system(size: board.isOver ? 34 : 28, weight: .heavy, design: .rounded))
            .foregroundStyle(statusColor)
            .shadow(color: statusColor.opacity(0.3), radius: 4)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentTransition(.opacity)
            .animation(.easeInOut(duration: 0.2), value: statusText)
    }

    private var boardView: some View {
        GeometryReader { proxy in
            let pad: CGFloat = 8, base: CGFloat = 10
            let cell = CGFloat(BoardLayout.cellSize(width: Double(proxy.size.width - pad * 2),
                                                    height: Double(proxy.size.height - pad * 2 - base)))
            let hole = cell * 0.82
            let width = cell * CGFloat(Board.columns), height = cell * CGFloat(Board.rows)
            let radius = cell * 0.32
            ZStack {
                // Stand/base under the board for depth.
                RoundedRectangle(cornerRadius: radius + pad, style: .continuous)
                    .fill(Palette.boardBase)
                    .frame(width: width + pad * 2, height: height + pad * 2)
                    .offset(y: base)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: radius + pad, style: .continuous)
                        .fill(LinearGradient(colors: [Palette.boardTop, Palette.boardBottom], startPoint: .top, endPoint: .bottom))
                        .overlay(
                            RoundedRectangle(cornerRadius: radius + pad, style: .continuous)
                                .strokeBorder(LinearGradient(colors: [Palette.boardRim, Palette.boardRim.opacity(0.1)],
                                                             startPoint: .top, endPoint: .bottom), lineWidth: 2)
                        )
                    ZStack(alignment: .topLeading) {
                        ForEach(0..<Board.cellCount, id: \.self) { index in
                            HoleView()
                                .frame(width: hole, height: hole)
                                .position(center(of: index, cell: cell))
                        }
                        ForEach(board.placements, id: \.self) { index in
                            if let disc = board.disc(at: index) {
                                discView(index, disc, cell: cell, hole: hole)
                            }
                        }
                    }
                    .frame(width: width, height: height)
                    .clipped()
                    .offset(x: pad, y: pad)
                    HStack(spacing: 0) {
                        ForEach(0..<Board.columns, id: \.self) { column in
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { humanPlays(column) }
                                .accessibilityElement()
                                .accessibilityLabel("Column \(column + 1)")
                                .accessibilityAddTraits(.isButton)
                        }
                    }
                    .padding(pad)
                }
                .frame(width: width + pad * 2, height: height + pad * 2)
                .shadow(color: Palette.boardTop.opacity(0.35), radius: 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func center(of index: Int, cell: CGFloat) -> CGPoint {
        let column = index % Board.columns
        let rowFromTop = Board.rows - 1 - index / Board.columns
        return CGPoint(x: (CGFloat(column) + 0.5) * cell, y: (CGFloat(rowFromTop) + 0.5) * cell)
    }

    private func discView(_ index: Int, _ disc: Disc, cell: CGFloat, hole: CGFloat) -> some View {
        let rowFromTop = Board.rows - 1 - index / Board.columns
        let over = board.isOver
        let winning = board.winningCells.contains(index)
        let isLast = index == board.placements.last && !over
        return DiscView(disc: disc)
            .overlay {
                if winning {
                    Circle().strokeBorder(Color.white, lineWidth: max(3, cell * 0.08))
                        .shadow(color: .white.opacity(0.9), radius: 6)
                } else if isLast {
                    Circle().fill(Color.white.opacity(0.85)).frame(width: cell * 0.14, height: cell * 0.14)
                }
            }
            .modifier(WinPulse(active: winning))
            .opacity(over && board.winner != nil && !winning ? 0.45 : 1)
            .frame(width: hole + 1, height: hole + 1)
            .position(center(of: index, cell: cell))
            .transition(.asymmetric(insertion: .offset(y: -CGFloat(rowFromTop + 1) * cell), removal: .opacity))
    }

    private var canUndo: Bool {
        guard !thinking, !board.isOver else { return false }
        return mode == .friend ? !board.placements.isEmpty : board.placements.count >= (humanStarts ? 2 : 3)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button { undo() } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(.white.opacity(canUndo ? 1 : 0.35))
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
            }
            .disabled(!canUndo)
            Button { newGame(switchSides: true) } label: {
                Label("New game", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(.white)
                    .background(LinearGradient(colors: [Palette.boardTop, Palette.boardBottom], startPoint: .top, endPoint: .bottom),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: Palette.boardTop.opacity(0.5), radius: 10, y: 4)
            }
        }
        .font(.system(.headline, design: .rounded))
        .buttonStyle(.plain)
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Opponent", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                if mode == .computer {
                    Section("iPhone") {
                        Picker("Difficulty", selection: $level) {
                            ForEach(Level.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        Picker("Who starts", selection: $starter) {
                            ForEach(Starter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    }
                }
                Section {
                    Toggle("Sound", isOn: $sound)
                }
                Section("How to play") {
                    Text("Tap a column to drop a disc. Connect four of your discs in a row — across, up and down, or diagonally — to win. Against the iPhone you are always Red.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Reset score", role: .destructive) { tally = Tally() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingSettings = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func humanPlays(_ column: Int) {
        guard !thinking, humansTurn, board.canDrop(column) else { return }
        place(column)
        if mode == .computer, !board.isOver { computerPlays() }
    }

    private func place(_ column: Int) {
        withAnimation(.interpolatingSpring(stiffness: 240, damping: 20)) { _ = board.drop(column) }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if sound, let index = board.placements.last, let disc = board.disc(at: index) {
            SoundPlayer.shared.play(.drop(disc))
        }
        guard board.isOver else { return }
        if let winner = board.winner {
            let leftWon = winner == leftDisc
            if leftWon { tally.left += 1 } else { tally.right += 1 }
            UINotificationFeedbackGenerator().notificationOccurred(mode == .computer && !leftWon ? .error : .success)
            if sound { playLater(mode == .computer && !leftWon ? .lose : .win) }
        } else {
            tally.draws += 1
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            if sound { playLater(.draw) }
        }
    }

    private func playLater(_ tone: Tone) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { SoundPlayer.shared.play(tone) }
    }

    private func computerPlays() {
        thinking = true
        let snapshot = board, level = level, current = game
        Task {
            let start = Date()
            let column = await Task.detached(priority: .userInitiated) {
                Solver.bestMove(for: snapshot, level: level)
            }.value
            let wait = 0.45 - Date().timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard current == game else { return }
            thinking = false
            if let column { place(column) }
        }
    }

    private func undo() {
        guard canUndo else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            board.undo()
            if mode == .computer && board.turn != humanDisc { board.undo() }
        }
    }

    private func newGame(switchSides: Bool) {
        game += 1
        thinking = false
        switch starter {
        case .you: humanStarts = true
        case .iphone: humanStarts = false
        case .alternate: if switchSides { humanStarts.toggle() }
        }
        let first: Disc = mode == .computer && !humanStarts ? humanDisc.other : .red
        withAnimation(.easeOut(duration: 0.25)) { board = Board(first: first) }
        if mode == .computer && !humanStarts { computerPlays() }
    }
}
#endif
