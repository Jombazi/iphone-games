enum Difficulty: String, CaseIterable {
    case easy = "Easy"
    case classic = "Classic"
    case hard = "Hard"

    var mineCount: Int {
        switch self {
        case .easy: return 9
        case .classic: return 15
        case .hard: return 24
        }
    }
}

struct Minefield {
    static let columns = 8
    static let rows = 12
    static let cellCount = columns * rows
    static let flagHoldDuration = 0.25
    let difficulty: Difficulty
    let noGuessing: Bool

    init(difficulty: Difficulty = .classic, noGuessing: Bool = false) {
        self.difficulty = difficulty
        self.noGuessing = noGuessing
    }

    enum Phase { case ready, playing, won, lost }

    private(set) var mineLocations: Set<Int> = []
    private(set) var revealed: Set<Int> = []
    private(set) var flags: Set<Int> = []
    private(set) var phase = Phase.ready
    private(set) var hitMine: Int?

    var finished: Bool { phase == .won || phase == .lost }
    var minesRemaining: Int { phase == .won ? 0 : difficulty.mineCount - flags.count }

    func adjacentMines(to index: Int) -> Int {
        neighbours(of: index).filter { mineLocations.contains($0) }.count
    }

    func safeHint() -> Int? {
        guard noGuessing && phase == .playing else { return nil }
        var knownMines: Set<Int> = []
        let safe = deduceSafeCells(knownMines: &knownMines)
        return safe.subtracting(flags).min() ?? safe.min()
    }

    private func deduceSafeCells(knownMines: inout Set<Int>) -> Set<Int> {
        while true {
            let constraints: [(cells: Set<Int>, mines: Int)] = revealed.compactMap { index in
                let touching = neighbours(of: index)
                let unknown = Set(touching.filter { !revealed.contains($0) && !knownMines.contains($0) })
                guard !unknown.isEmpty else { return nil }
                return (unknown, adjacentMines(to: index) - touching.filter { knownMines.contains($0) }.count)
            }
            var safe: Set<Int> = []
            var mines: Set<Int> = []
            func deduce(_ cells: Set<Int>, _ count: Int) {
                if count == 0 { safe.formUnion(cells) }
                else if count == cells.count { mines.formUnion(cells) }
            }
            for clue in constraints { deduce(clue.cells, clue.mines) }
            if safe.isEmpty && mines.isEmpty {
                // When one clue covers a subset of another, subtract their counts.
                for small in constraints {
                    for large in constraints where small.cells.count < large.cells.count && small.cells.isSubset(of: large.cells) {
                        deduce(large.cells.subtracting(small.cells), large.mines - small.mines)
                    }
                }
            }
            knownMines.formUnion(mines)
            if !safe.isEmpty || mines.isEmpty { return safe }
        }
    }

    @discardableResult
    mutating func interact(at index: Int, held: Bool, flagMode: Bool) -> [Int] {
        if revealed.contains(index) {
            guard !held else { return [] }
            let covered = coveredNeighbours(of: index)
            if canOpenNeighbours(of: index) {
                open(covered.filter { !flags.contains($0) })
            } else {
                return previewNeighbours(of: index)
            }
        } else if held || flagMode {
            toggleFlag(index)
        } else {
            reveal(index)
        }
        return []
    }

    func coveredNeighbours(of index: Int) -> [Int] {
        guard phase == .playing, revealed.contains(index), adjacentMines(to: index) > 0 else { return [] }
        return neighbours(of: index).filter { !revealed.contains($0) }
    }

    func canOpenNeighbours(of index: Int) -> Bool {
        let covered = coveredNeighbours(of: index)
        return covered.contains { !flags.contains($0) }
            && covered.filter { flags.contains($0) }.count == adjacentMines(to: index)
    }

    func previewNeighbours(of index: Int) -> [Int] {
        let covered = coveredNeighbours(of: index)
        guard !covered.isEmpty, covered.filter({ flags.contains($0) }).count != adjacentMines(to: index) else { return [] }
        return covered
    }

    mutating func toggleFlag(_ index: Int) {
        guard !finished, (0..<Self.cellCount).contains(index), !revealed.contains(index) else { return }
        if !flags.insert(index).inserted { flags.remove(index) }
    }

    mutating func reveal(_ index: Int) {
        guard !finished, (0..<Self.cellCount).contains(index),
              !revealed.contains(index), !flags.contains(index) else { return }
        if phase == .ready {
            let safe = Set(neighbours(of: index) + [index])
            let candidates = (0..<Self.cellCount).filter { !safe.contains($0) }
            repeat {
                mineLocations = Set(candidates.shuffled().prefix(difficulty.mineCount))
            } while noGuessing && !canSolve(from: index)
            phase = .playing
        }
        open([index])
    }

    private func canSolve(from first: Int) -> Bool {
        // Prove the layout without relying on the player's flags or revealing a guess.
        var trial = self
        trial.flags.removeAll()
        trial.phase = .playing
        trial.open([first])
        var knownMines: Set<Int> = []
        while trial.phase == .playing {
            let safe = trial.deduceSafeCells(knownMines: &knownMines)
            guard !safe.isEmpty else { return false }
            trial.open(Array(safe))
        }
        return trial.phase == .won
    }

    private mutating func open(_ cells: [Int]) {
        if let mine = cells.first(where: { mineLocations.contains($0) }) {
            hitMine = mine
            phase = .lost
            return
        }

        var pending = cells
        while let cell = pending.popLast() {
            guard !flags.contains(cell), !mineLocations.contains(cell),
                  revealed.insert(cell).inserted else { continue }
            if adjacentMines(to: cell) == 0 {
                pending.append(contentsOf: neighbours(of: cell))
            }
        }
        if revealed.count == Self.cellCount - difficulty.mineCount { phase = .won }
    }

    private func neighbours(of index: Int) -> [Int] {
        let row = index / Self.columns
        let column = index % Self.columns
        var result: [Int] = []
        for y in max(0, row - 1)...min(Self.rows - 1, row + 1) {
            for x in max(0, column - 1)...min(Self.columns - 1, column + 1) {
                if y != row || x != column { result.append(y * Self.columns + x) }
            }
        }
        return result
    }
}

enum BoardLayout {
    static func tileSize(width: Double, height: Double) -> Double {
        max(0, min(width / Double(Minefield.columns), height / Double(Minefield.rows)).rounded(.down))
    }
}

#if os(iOS)
import Foundation
import SwiftUI
import UIKit

@main
struct MinesweeperApp: App {
    var body: some Scene {
        WindowGroup { MinesweeperView() }
    }
}

private struct MinesweeperView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("difficulty") private var difficulty = Difficulty.classic
    @AppStorage("noGuessing") private var noGuessing = false
    @AppStorage("showTimer") private var showTimer = true
    @AppStorage("flagHaptics") private var flagHaptics = true
    @State private var showingSettings = false
    @State private var game = Minefield()
    @State private var flagMode = false
    @State private var highlighted: Set<Int> = []
    @State private var hinted: Int?
    @State private var highlightTask: Task<Void, Never>?
    @State private var started: ContinuousClock.Instant?
    @State private var stopped: ContinuousClock.Instant?
    private var controls: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    }

    var body: some View {
        GeometryReader { screen in
            if screen.size.width > screen.size.height {
                HStack(spacing: 12) {
                    VStack(spacing: 8) {
                        counters
                        footer
                    }
                    .frame(width: min(260, screen.size.width * 0.42))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    fittedBoard
                }
                .padding(8)
            } else {
                VStack(spacing: 8) {
                    counters.fixedSize(horizontal: false, vertical: true)
                    fittedBoard
                    footer.fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .sheet(isPresented: $showingSettings) { settings }
        .onAppear {
            applySettingsIfIdle()
            #if targetEnvironment(simulator)
            loadDemo()
            #endif
        }
        .onChange(of: difficulty) { _ in applySettingsIfIdle() }
        .onChange(of: noGuessing) { _ in applySettingsIfIdle() }
        #if targetEnvironment(simulator)
        .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("-demoDark") ? .dark : nil)
        #endif
    }

    private var counters: some View {
        controls {
            counter("Mines remaining", icon: "flag.fill", value: game.minesRemaining)
                .frame(maxWidth: .infinity)
            Button(action: reset) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.headline)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(PressFeedback())
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("New game")
            if showTimer {
                Group {
                    if game.phase == .playing {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in timer }
                    } else {
                        timer
                    }
                }
                .frame(maxWidth: .infinity)
            }
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(PressFeedback())
            .accessibilityLabel("Settings")
        }
    }

    @ViewBuilder private var footer: some View {
        if game.finished {
            Text(game.phase == .won ? "You won!" : "Mine hit")
                .font(.headline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
        } else {
            HStack(spacing: 8) {
                controls {
                    modeButton("Reveal", icon: "square", flags: false)
                    modeButton("Flag", icon: "flag.fill", flags: true)
                }
                if game.noGuessing {
                    Button(action: showHint) {
                        Image(systemName: "lightbulb")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(PressFeedback())
                    .accessibilityLabel("Hint")
                    .disabled(game.phase != .playing)
                }
            }
        }
    }

    private var fittedBoard: some View {
        GeometryReader { space in
            let size = CGFloat(BoardLayout.tileSize(width: Double(space.size.width), height: Double(space.size.height)))
            board(tileSize: size)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Difficulty", selection: $difficulty) {
                        ForEach(Difficulty.allCases, id: \.self) { level in
                            Text("\(level.rawValue) · \(level.mineCount) mines").tag(level)
                        }
                    }
                    Toggle("No Guessing", isOn: $noGuessing)
                } footer: {
                    Text("Changing difficulty applies to your next new game if a board is already underway.")
                }
                Section("Preferences") {
                    Toggle("Show timer", isOn: $showTimer)
                    Toggle("Flag vibration", isOn: $flagHaptics)
                }
                Section("Controls") {
                    Text("Tap to reveal. Hold a covered square for a quarter of a second to flag it, or use Flag mode. Tap a revealed number to open its unflagged neighbors when the flag count matches. A misplaced flag can still cost the game.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingSettings = false }
                }
            }
        }
    }

    private func board(tileSize: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<Minefield.rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<Minefield.columns, id: \.self) { column in
                        tile(row * Minefield.columns + column, size: tileSize)
                    }
                }
            }
        }
    }

    private var timer: some View {
        let seconds = started.map { Int($0.duration(to: stopped ?? .now).components.seconds) } ?? 0
        return counter("Seconds elapsed", icon: "timer", value: min(seconds, 999))
    }

    private func counter(_ label: String, icon: String, value: Int) -> some View {
        Label {
            Text(String(format: "%03d", value)).monospacedDigit()
        } icon: {
            Image(systemName: icon)
        }
        .font(.system(.headline, design: .monospaced))
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("\(value)"))
    }

    private func modeButton(_ title: String, icon: String, flags: Bool) -> some View {
        let selected = flagMode == flags
        return Button {
            flagMode = flags
        } label: {
            Label(title, systemImage: icon)
                .font(.headline)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Color.primary : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(selected ? Color(uiColor: .systemBackground) : .primary)
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary, lineWidth: selected ? 0 : 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(game.finished)
        .opacity(game.finished ? 0.55 : 1)
    }

    private func tile(_ index: Int, size: CGFloat) -> some View {
        let isMine = game.finished && game.mineLocations.contains(index)
        let flagged = game.flags.contains(index) || (game.phase == .won && isMine)
        let open = game.revealed.contains(index)
        let wrongFlag = game.phase == .lost && flagged && !isMine
        let hit = game.hitMine == index
        let number = open ? game.adjacentMines(to: index) : 0
        let raised = !open && !game.finished
        let palette = TilePalette(dark: scheme == .dark)
        let description = hit ? "Mine hit" : wrongFlag ? "Incorrect flag" : flagged ? "Flagged" :
            isMine ? "Mine" : open ? (number == 0 ? "Clear" : "Adjacent mines: \(number)") : "Covered"

        let canFlag = !game.finished && !open
        let canOpenNeighbours = game.canOpenNeighbours(of: index)
        let canHighlightNeighbours = !canOpenNeighbours && !game.previewNeighbours(of: index).isEmpty
        let active = canFlag || canOpenNeighbours || canHighlightNeighbours
        let touch = LongPressGesture(minimumDuration: Minefield.flagHoldDuration, maximumDistance: 10)
            .exclusively(before: TapGesture())
            .onEnded { result in
                switch result {
                case .first: interact(at: index, held: true)
                case .second: interact(at: index, held: false)
                }
            }

        return ZStack {
            Rectangle().fill(hit ? palette.hit : raised ? palette.covered : palette.open)
            Rectangle().strokeBorder(palette.edge, lineWidth: 0.5)
            if raised {
                bevel(top: true, size: size).stroke(palette.lightEdge, lineWidth: 2)
                bevel(top: false, size: size).stroke(palette.edge, lineWidth: 2)
            }
            if hinted == index {
                Rectangle().inset(by: 2).strokeBorder(palette.hint, lineWidth: 2.5)
            } else if highlighted.contains(index) {
                Rectangle().inset(by: 2).strokeBorder(palette.neighbor, style: StrokeStyle(lineWidth: 2, dash: [4, 2]))
            }
            if wrongFlag || flagged || isMine {
                Image(systemName: wrongFlag ? "xmark" : flagged ? "flag.fill" : "burst.fill")
                    .font(.system(size: min(18, size * 0.41), weight: .bold))
                    .foregroundStyle(hit ? Color.white : palette.ink)
            } else if number > 0 {
                Text("\(number)")
                    .font(.system(size: min(22, size * 0.5), weight: .heavy, design: .monospaced))
                    .foregroundStyle(palette.numbers[number - 1])
            }
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .gesture(touch, including: active ? .all : .none)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(coordinates(of: index)))
        .accessibilityValue(Text(hinted == index ? "\(description), safe to reveal" : description))
        .accessibilityAddTraits(active ? .isButton : [])
        .accessibilityActions {
            if canOpenNeighbours {
                Button("Reveal neighbors") { interact(at: index, held: false) }
            } else if canHighlightNeighbours {
                Button("Highlight neighbors") { interact(at: index, held: false) }
            } else if canFlag {
                if !flagMode && !flagged {
                    Button("Reveal") { interact(at: index, held: false) }
                }
                Button(flagged ? "Remove flag" : "Place flag") { interact(at: index, held: true) }
            }
        }
        .accessibilityAction {
            if active { interact(at: index, held: false) }
        }
    }

    private func interact(at index: Int, held: Bool) {
        guard !game.finished else { return }
        clearHighlights()
        let now = ContinuousClock.now
        let wasFlagged = game.flags.contains(index)
        let neighbors = game.interact(at: index, held: held, flagMode: flagMode)
        if !neighbors.isEmpty {
            highlighted = Set(neighbors)
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: "\(neighbors.count) covered neighbors")
            }
            highlightTask = Task {
                do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
                highlighted = []
            }
        }
        if flagHaptics && wasFlagged != game.flags.contains(index) {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        if started == nil && game.phase != .ready { started = now }
        if game.finished { stopped = now }
    }

    private func showHint() {
        clearHighlights()
        guard let cell = game.safeHint() else { return }
        hinted = cell
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: "\(coordinates(of: cell)), safe to reveal")
        }
    }

    private func clearHighlights() {
        highlightTask?.cancel()
        highlightTask = nil
        highlighted = []
        hinted = nil
    }

    private func coordinates(of index: Int) -> String {
        "Row \(index / Minefield.columns + 1), column \(index % Minefield.columns + 1)"
    }

    private func bevel(top: Bool, size: CGFloat) -> Path {
        let near = min(1, size / 2)
        let far = size - near
        return Path { path in
            path.move(to: CGPoint(x: near, y: far))
            path.addLine(to: CGPoint(x: top ? near : far, y: top ? near : far))
            path.addLine(to: CGPoint(x: far, y: near))
        }
    }

    private func applySettingsIfIdle() {
        if game.phase == .ready && game.flags.isEmpty && (game.difficulty != difficulty || game.noGuessing != noGuessing) {
            reset()
        }
    }

    private func reset() {
        clearHighlights()
        game = Minefield(difficulty: difficulty, noGuessing: noGuessing)
        flagMode = false
        started = nil
        stopped = nil
    }

    #if targetEnvironment(simulator)
    private func loadDemo() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-demoSettings") { showingSettings = true }
        let demoNeighbors = args.contains("-demoNeighbors")
        guard demoNeighbors || args.contains("-demoHint") else { return }
        repeat {
            game = Minefield(difficulty: .hard, noGuessing: !demoNeighbors)
            game.reveal(42)
        } while game.phase != .playing
        if demoNeighbors {
            if let clue = game.revealed.sorted().first(where: { game.coveredNeighbours(of: $0).count >= 3 })
                ?? game.revealed.sorted().first(where: { !game.coveredNeighbours(of: $0).isEmpty }) {
                highlighted = Set(game.interact(at: clue, held: false, flagMode: false))
            }
        } else {
            showHint()
        }
    }
    #endif
}

private struct PressFeedback: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private struct TilePalette {
    let dark: Bool
    var covered: Color { color(dark ? 0x424B5D : 0xC5CCD7) }
    var open: Color { color(dark ? 0x2B303D : 0xD7DBE4) }
    var lightEdge: Color { color(dark ? 0x7D8BA6 : 0xFFFFFF) }
    var edge: Color { color(dark ? 0x171B25 : 0x727E90) }
    var ink: Color { color(dark ? 0xF5F5F5 : 0x21242B) }
    var hit: Color { color(0xA32436) }
    var neighbor: Color { color(dark ? 0xFFD28D : 0x79420B) }
    var hint: Color { color(dark ? 0x8FE6DE : 0x055C55) }
    var numbers: [Color] {
        let values: [UInt32] = dark
            ? [0x94B7FF, 0x9EE0AD, 0xFFA5A2, 0xD9B7FF, 0xF5C58D, 0x93E0E0, 0xF5F5F5, 0xDCE0E3]
            : [0x173D9C, 0x206238, 0x9A2529, 0x5F307A, 0x843409, 0x005D61, 0x30323A, 0x424749]
        return values.map(color)
    }

    private func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
}
#endif
