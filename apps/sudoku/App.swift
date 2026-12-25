#if os(iOS)
import AVFoundation
import SwiftUI
import UIKit

@main
struct SudokuApp: App {
    var body: some Scene { WindowGroup { SudokuView() } }
}

private enum Appearance: String, CaseIterable, Codable {
    case system, light, dark
    var scheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
}

private struct Preferences: Codable {
    var appearance: Appearance = .system
    var automaticCandidates = false
    var clearCandidates = true
    var liveChecks = false
    var highlights = true
    var tint: Tint?
    var sounds: Bool?
}

private struct Attempt: Codable {
    var game: SudokuGame
}

private enum Tint: String, CaseIterable, Codable {
    case violet, amber, mint, blue, rose

    func color(dark: Bool) -> Color {
        switch self {
        case .violet: return dark ? Color(red: 0.81, green: 0.68, blue: 1) : Color(red: 0.37, green: 0.22, blue: 0.60)
        case .amber: return dark ? Color(red: 1, green: 0.63, blue: 0.17) : Color(red: 0.59, green: 0.30, blue: 0.01)
        case .mint: return dark ? Color(red: 0.38, green: 0.89, blue: 0.72) : Color(red: 0.02, green: 0.39, blue: 0.29)
        case .blue: return dark ? Color(red: 0.48, green: 0.78, blue: 1) : Color(red: 0.09, green: 0.34, blue: 0.64)
        case .rose: return dark ? Color(red: 1, green: 0.54, blue: 0.71) : Color(red: 0.65, green: 0.15, blue: 0.36)
        }
    }
}

private struct Archive: Codable {
    var classic: Attempt?
    var preferences = Preferences()

    static let key = "Sudoku.archive.v1"
    private static let writes = DispatchQueue(label: "com.jombazi.sudoku.save", qos: .utility)
    static func load() -> Self {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-demo") {
            var demo = Self()
            demo.preferences.appearance = args.contains("-light") ? .light : .dark
            demo.preferences.automaticCandidates = args.contains("-candidates")
            if args.contains("-amber") { demo.preferences.tint = .amber }
            if args.contains("-mint") { demo.preferences.tint = .mint }
            demo.classic = Attempt(game: SudokuGame(puzzle: Puzzle.make(.medium, seed: 16)))
            return demo
        }
        guard let data = UserDefaults.standard.data(forKey: key),
              let archive = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return archive
    }
    func save(flush: Bool = false) {
        guard !ProcessInfo.processInfo.arguments.contains("-demo") else { return }
        let write = {
            guard let data = try? JSONEncoder().encode(self) else { return }
            UserDefaults.standard.set(data, forKey: Self.key)
        }
        if flush { Self.writes.sync(execute: write) }
        else { Self.writes.async(execute: DispatchWorkItem(block: write)) }
    }
}

private struct Palette {
    var dark: Bool
    var tint: Tint
    var background: Color { dark ? Color(red: 0.07, green: 0.055, blue: 0.10) : Color(red: 0.965, green: 0.947, blue: 0.975) }
    var surface: Color { dark ? Color(red: 0.125, green: 0.10, blue: 0.17) : .white }
    var alt: Color { dark ? Color(red: 0.155, green: 0.12, blue: 0.215) : Color(red: 0.967, green: 0.942, blue: 0.985) }
    var ink: Color { dark ? Color(red: 0.96, green: 0.91, blue: 1) : Color(red: 0.18, green: 0.11, blue: 0.25) }
    var muted: Color { dark ? Color(red: 0.72, green: 0.65, blue: 0.80) : Color(red: 0.40, green: 0.32, blue: 0.49) }
    var accent: Color { tint.color(dark: dark) }
    var selection: Color { accent.opacity(dark ? 0.32 : 0.23) }
    var peer: Color { accent.opacity(dark ? 0.15 : 0.10) }
    var grid: Color { dark ? Color(red: 0.37, green: 0.30, blue: 0.46) : Color(red: 0.76, green: 0.70, blue: 0.83) }
    var danger: Color { dark ? Color(red: 1, green: 0.59, blue: 0.66) : Color(red: 0.68, green: 0.12, blue: 0.24) }
    var good: Color { dark ? Color(red: 0.53, green: 0.89, blue: 0.73) : Color(red: 0.09, green: 0.42, blue: 0.32) }
}

private struct SudokuView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var archive = Archive.load()
    @State private var selection: Int?
    @State private var notes = false
    @State private var finding: SudokuHint?
    @State private var showHint = false
    @State private var checkCount: Int?
    @State private var sheet: Panel?
    @State private var startChoice: Difficulty?
    @State private var showReplace = false
    @State private var revealConfirmation = false
    @State private var restartConfirmation = false
    private enum Panel: String, Identifiable {
        case difficulty, settings
        var id: String { rawValue }
    }

    private var colors: Palette { Palette(dark: (archive.preferences.appearance.scheme ?? scheme) == .dark, tint: archive.preferences.tint ?? .violet) }
    private var game: SudokuGame? { archive.classic?.game }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let attempt = archive.classic {
                        Button { sheet = .difficulty } label: {
                            gameRow(attempt.game.puzzle.difficulty.rawValue.capitalized, symbol: "square.grid.3x3")
                        }
                        .buttonStyle(.plain).accessibilityLabel("Difficulty, \(attempt.game.puzzle.difficulty.rawValue.capitalized)")
                        SudokuBoard(game: attempt.game, selection: selection, highlighted: finding?.related ?? [],
                                    showMistakes: checkCount != nil || archive.preferences.liveChecks,
                                    highlightPeers: archive.preferences.highlights,
                                    automatic: archive.preferences.automaticCandidates, palette: colors) { i in
                            selection = i
                        }
                        if attempt.game.solved {
                            completion
                        } else {
                            tools(attempt.game)
                            keypad(attempt.game)
                            Toggle("Candidates", isOn: candidates)
                                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                                .padding(.horizontal, 12).frame(minHeight: 44)
                                .accessibilityIdentifier("candidates-toggle")
                            if let checkCount { checkStatus(checkCount) }
                        }
                    } else {
                        launchOptions
                    }
                }
                .frame(maxWidth: 500)
                .padding(.horizontal, geometry.size.width < 375 ? 12 : 20)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
        }
        .background(colors.background.ignoresSafeArea())
        .foregroundStyle(colors.ink)
        .tint(colors.accent)
        .preferredColorScheme(archive.preferences.appearance.scheme)
        .sheet(item: $sheet, onDismiss: { showReplace = startChoice != nil }) { panel in panelView(panel) }
        .alert("Replace current puzzle?", isPresented: $showReplace) {
            Button("Replace", role: .destructive) { if let choice = startChoice { newGame(choice) }; startChoice = nil }
            Button("Cancel", role: .cancel) { startChoice = nil }
        }
        .alert("Restart puzzle?", isPresented: $restartConfirmation) {
            Button("Restart", role: .destructive) { resetGame() }
            Button("Cancel", role: .cancel) { }
        }
        .alert("Reveal digit?", isPresented: $revealConfirmation) {
            Button("Reveal") { reveal() }
            Button("Cancel", role: .cancel) { }
        }
        .alert(hintTitle, isPresented: $showHint) {
            if finding != nil { Button("Show on Board") { } }
            if let hint = finding, hint.digit == 0 { Button("Apply") { apply(hint) } }
            Button("Close", role: .cancel) { finding = nil }
        } message: {
            if let finding { Text(hintExplanation(finding)) }
        }
        .onChange(of: phase) { if $0 == .inactive { archive.save(flush: true) } }
        .onAppear {
            demo()
            if archive.preferences.sounds == true { FeedbackSound.shared.prepare() }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text("Sudoku").font(.system(size: 37, weight: .heavy, design: .rounded))
                .tracking(-1.8).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 10)
            headerButton("Settings", icon: "gearshape") { sheet = .settings }
        }
    }

    private var launchOptions: some View {
        VStack(spacing: 10) {
            ForEach(Difficulty.allCases) { level in
                Button { newGame(level) } label: { gameRow(level.rawValue.capitalized, symbol: "square.grid.3x3") }
            }
        }
        .buttonStyle(.plain)
    }

    private func tools(_ game: SudokuGame) -> some View {
        HStack(spacing: 5) {
            tool("Undo", "arrow.uturn.backward", enabled: game.canUndo) { edit { $0.undo() } }
            tool("Redo", "arrow.uturn.forward", enabled: game.canRedo) { edit { $0.redo() } }
            tool("Erase", "delete.left", enabled: editable) {
                if let selection { edit { $0.input(0, at: selection, pencil: false, autoClear: false) } }
            }
            tool("Notes", "pencil.tip", selected: notes) {
                notes.toggle()
                if notes && archive.preferences.automaticCandidates { candidates.wrappedValue = false }
            }
            tool("Check", "checkmark.circle", selected: checkCount != nil) {
                checkCount = game.mistakes.count; finding = nil
                play(checkCount == 0 ? .check : .mistake)
            }
            Menu {
                Button { requestHint() } label: { Label("Hint", systemImage: "lightbulb") }
                Button { revealConfirmation = true } label: { Label("Reveal", systemImage: "eye") }
                    .disabled(!editable)
                Button(role: .destructive) { restartConfirmation = true } label: { Label("Restart", systemImage: "arrow.counterclockwise") }
            } label: { toolLabel("Hint", "lightbulb", selected: finding != nil) }
            .accessibilityLabel("Hint and puzzle actions")
        }
    }

    private var editable: Bool {
        guard let selection, let game else { return false }
        return game.puzzle.givens[selection] == 0 && !game.solved
    }

    private func keypad(_ game: SudokuGame) -> some View {
        let remaining = game.remainingDigits
        return HStack(spacing: 0) {
            ForEach(1...9, id: \.self) { n in
                let left = remaining[n - 1]
                Button {
                    guard let selection, editable else { return }
                    edit { $0.input(n, at: selection, pencil: notes, autoClear: archive.preferences.clearCandidates) }
                } label: {
                    VStack(spacing: 4) {
                        Canvas { context, size in
                            for dot in 0..<left {
                                let x = (size.width - 19) / 2 + CGFloat(dot % 5) * 4
                                let y = CGFloat(dot / 5) * 4
                                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 3, height: 3)), with: .color(colors.accent))
                            }
                        }
                        .frame(height: 7).accessibilityHidden(true)
                        Text(n.formatted()).font(.system(size: 33, weight: .medium, design: .rounded))
                            .monospacedDigit()
                    }
                    .foregroundStyle(left == 0 ? colors.muted : colors.accent)
                    .frame(maxWidth: .infinity, minHeight: 58)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressFeedback(reduceMotion: reduceMotion))
                .accessibilityLabel(n.formatted())
                .accessibilityValue("\(left) remaining")
                .accessibilityIdentifier("digit-\(n)")
            }
        }
    }

    private func checkStatus(_ count: Int) -> some View {
        Label(count == 0 ? "No mistakes" : count == 1 ? "1 mistake" : "\(count) mistakes", systemImage: count == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .font(.system(.subheadline, design: .rounded, weight: .semibold))
            .foregroundStyle(count == 0 ? colors.good : colors.danger)
            .accessibilityIdentifier("check-result")
    }

    private var completion: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Solved", systemImage: "checkmark.seal.fill")
                .font(.system(.title2, design: .rounded, weight: .bold)).foregroundStyle(colors.good)
            Button { sheet = .difficulty } label: { gameRow("New Puzzle", symbol: "arrow.right", highlight: true) }
                .buttonStyle(.plain)
        }
        .transition(reduceMotion ? .identity : .offset(y: 9).combined(with: .opacity))
    }

    private func headerButton(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44).background(colors.surface, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func toolLabel(_ label: String, _ icon: String, selected: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold))
            Text(label).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 49)
        .foregroundStyle(selected ? colors.ink : colors.accent)
        .background(selected ? colors.selection : colors.surface, in: RoundedRectangle(cornerRadius: 11))
    }

    private func tool(_ label: String, _ icon: String, enabled: Bool = true, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { toolLabel(label, icon, selected: selected) }
            .buttonStyle(PressFeedback(reduceMotion: reduceMotion)).disabled(!enabled).opacity(enabled ? 1 : 0.40)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func gameRow(_ name: String, symbol: String, highlight: Bool = false) -> some View {
        HStack {
            Label(name, systemImage: symbol).font(.system(.body, design: .rounded, weight: .semibold))
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).accessibilityHidden(true)
        }
        .foregroundStyle(highlight ? colors.ink : colors.accent)
        .padding(14).background(highlight ? colors.selection : colors.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func panelView(_ panel: Panel) -> some View {
        NavigationStack {
            Group {
                switch panel {
                case .difficulty: difficultyPanel
                case .settings: settingsPanel
                }
            }
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .tint(colors.accent)
            .navigationTitle(panel.rawValue.capitalized)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil } } }
        }
        .preferredColorScheme(archive.preferences.appearance.scheme)
    }

    private var difficultyPanel: some View {
        List {
            ForEach(Difficulty.allCases) { difficulty in
                Button(difficulty.rawValue.capitalized) {
                    sheet = nil
                    if let classic = archive.classic, !classic.game.solved { startChoice = difficulty }
                    else { newGame(difficulty) }
                }
            }
        }
    }

    private var settingsPanel: some View {
        Form {
            Picker("Appearance", selection: preference(\.appearance)) {
                ForEach(Appearance.allCases, id: \.self) { mode in Text(mode.rawValue.capitalized).tag(mode) }
            }
            Section("Color") {
                HStack {
                    ForEach(Tint.allCases, id: \.self) { tint in
                        let chosen = tint == (archive.preferences.tint ?? .violet)
                        Button {
                            archive.preferences.tint = tint
                            archive.save()
                        } label: {
                            ZStack {
                                Circle().fill(tint.color(dark: colors.dark)).frame(width: 30, height: 30)
                                if chosen {
                                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(colors.dark ? .black : .white)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressFeedback(reduceMotion: reduceMotion))
                        .accessibilityLabel(tint.rawValue.capitalized)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
            }
            Section("Gameplay") {
                Toggle("Sounds", isOn: Binding(get: { archive.preferences.sounds ?? false }, set: { on in
                    archive.preferences.sounds = on
                    archive.save()
                    if on { FeedbackSound.shared.prepare(); play(.entry) }
                }))
                Toggle("Automatic Candidates", isOn: candidates)
                Toggle("Clear Used Notes", isOn: preference(\.clearCandidates))
                Toggle("Live Mistake Check", isOn: preference(\.liveChecks))
                Toggle("Highlight Related Cells", isOn: preference(\.highlights))
            }
        }
    }

    private var candidates: Binding<Bool> {
        Binding(get: { archive.preferences.automaticCandidates }, set: { on in
            archive.preferences.automaticCandidates = on
            if on { notes = false }
            archive.save()
        })
    }

    private func preference<T>(_ key: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { archive.preferences[keyPath: key] }, set: { archive.preferences[keyPath: key] = $0; archive.save() })
    }

    private var hintTitle: String {
        if let finding {
            return finding.technique
        }
        if game?.mistakes.isEmpty == false { return "Check mistakes first" }
        return "No logic hint available"
    }

    private func hintExplanation(_ hint: SudokuHint) -> String {
        let cell = "Row \(hint.index / 9 + 1), column \(hint.index % 9 + 1)"
        switch hint.technique {
        case "Naked single": return "\(cell) has only one possible digit. Check its row, column, and box."
        case "Hidden single": return "\(cell) is the only position in the highlighted group for one of its missing digits."
        case "Locked candidates": return "The highlighted cells put a digit in one line within a box. Remove it from the rest of that line outside the box."
        case "Naked pair": return "The two highlighted cells must use the same two candidates. Remove those candidates from the other cells in their shared group."
        case "X-wing": return "The four highlighted cells lock a digit into two rows and two columns. Remove that digit from the other cells along the crossing lines."
        default: return cell
        }
    }

    private func requestHint() {
        finding = game?.hint()
        if let finding {
            selection = finding.index
        }
        showHint = true
    }

    private func apply(_ hint: SudokuHint) {
        edit { $0.applyHint(hint, autoClear: archive.preferences.clearCandidates) }
    }

    private func play(_ sound: FeedbackSound.Cue) {
        if archive.preferences.sounds == true { FeedbackSound.shared.play(sound) }
    }

    private func reveal() {
        guard let selected = selection, let game, editable else { return }
        edit { $0.input(game.puzzle.solution[selected], at: selected, pencil: false, autoClear: archive.preferences.clearCandidates) }
    }

    private func newGame(_ difficulty: Difficulty, seed: UInt64? = nil) {
        archive.classic = Attempt(game: SudokuGame(puzzle: Puzzle.make(difficulty, seed: seed ?? UInt64.random(in: UInt64.min...UInt64.max))))
        clearSelection()
        archive.save()
    }

    private func edit(_ change: (inout SudokuGame) -> Void) {
        guard var attempt = archive.classic else { return }
        let before = attempt.game
        change(&attempt.game)
        let finished = !before.solved && attempt.game.solved
        if finished && !reduceMotion {
            withAnimation(.easeOut(duration: 0.24)) { archive.classic = attempt }
        } else {
            archive.classic = attempt
        }
        if finished { play(.solved) }
        else if before.entries != attempt.game.entries || before.notes != attempt.game.notes { play(.entry) }
        finding = nil
        checkCount = nil
        archive.save()
    }

    private func resetGame() {
        edit { $0.reset() }
        clearSelection()
    }

    private func clearSelection() {
        selection = nil
        finding = nil
        checkCount = nil
        notes = false
    }

    private func demo() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-demo") else { return }
        selection = game?.entries.firstIndex(of: 0)
        if arguments.contains("-settings") { sheet = .settings }
    }
}

private struct PressFeedback: ButtonStyle {
    let reduceMotion: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.91 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: configuration.isPressed)
    }
}

private final class FeedbackSound {
    enum Cue: CaseIterable {
        case entry, check, mistake, solved

        var notes: [(Double, Double)] {
            switch self {
            case .entry: return [(520, 0.045)]
            case .check: return [(659, 0.06), (880, 0.11)]
            case .mistake: return [(311, 0.08), (233, 0.12)]
            case .solved: return [(523, 0.09), (659, 0.09), (784, 0.09), (1047, 0.23)]
            }
        }
    }

    static let shared = FeedbackSound()
    private let queue = DispatchQueue(label: "com.jombazi.sudoku.audio", qos: .userInitiated)
    private var players: [Cue: AVAudioPlayer] = [:]

    func prepare() { queue.async { self.prepareOnQueue() } }

    func play(_ cue: Cue) {
        queue.async {
            self.prepareOnQueue()
            guard let player = self.players[cue] else { return }
            player.currentTime = 0
            player.play()
        }
    }

    private func prepareOnQueue() {
        guard players.isEmpty else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient)
            for cue in Cue.allCases {
                let player = try AVAudioPlayer(data: Self.wav(cue))
                player.prepareToPlay()
                players[cue] = player
            }
        } catch { players.removeAll() }
    }

    private static func wav(_ cue: Cue) -> Data {
        let rate = 22_050
        var signal = Data()
        func append<T: FixedWidthInteger>(_ n: T, to target: inout Data) {
            var little = n.littleEndian
            withUnsafeBytes(of: &little) { target.append(contentsOf: $0) }
        }
        for (frequency, duration) in cue.notes {
            for i in 0..<Int(Double(rate) * duration) {
                let time = Double(i) / Double(rate)
                let envelope = min(1, time / 0.006) * max(0, 1 - time / duration)
                let wave = sin(2 * Double.pi * time * frequency)
                append(Int16(wave * envelope * 4_300), to: &signal)
            }
        }
        var wav = Data("RIFF".utf8)
        append(UInt32(36 + signal.count), to: &wav)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16), to: &wav); append(UInt16(1), to: &wav); append(UInt16(1), to: &wav)
        append(UInt32(rate), to: &wav); append(UInt32(rate * 2), to: &wav)
        append(UInt16(2), to: &wav); append(UInt16(16), to: &wav)
        wav.append(contentsOf: "data".utf8)
        append(UInt32(signal.count), to: &wav)
        wav.append(signal)
        return wav
    }
}

private struct SudokuBoard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var game: SudokuGame
    var selection: Int?
    var highlighted: [Int]
    var showMistakes: Bool
    var highlightPeers: Bool
    var automatic: Bool
    var palette: Palette
    var choose: (Int) -> Void

    private var errors: Set<Int> { showMistakes ? game.mistakes : [] }
    private var matching: Int? { selection.map { game.entries[$0] } }

    var body: some View {
        GeometryReader { proxy in
            let side = proxy.size.width
            let step = side / 9
            let errors = self.errors
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(0..<9) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<9) { column in
                                cell(row * 9 + column, size: step, errors: errors)
                            }
                        }
                    }
                }
                Canvas { context, size in
                    for i in 1..<9 {
                        let offset = CGFloat(i) * size.width / 9
                        var lines = Path()
                        lines.move(to: CGPoint(x: offset, y: 0)); lines.addLine(to: CGPoint(x: offset, y: size.height))
                        lines.move(to: CGPoint(x: 0, y: offset)); lines.addLine(to: CGPoint(x: size.width, y: offset))
                        context.stroke(lines, with: .color(i.isMultiple(of: 3) ? palette.muted : palette.grid), lineWidth: i.isMultiple(of: 3) ? 1.9 : 0.55)
                    }
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(palette.muted, lineWidth: 1.6).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sudoku board")
    }

    private func cell(_ index: Int, size: CGFloat, errors: Set<Int>) -> some View {
        let number = game.entries[index]
        let given = game.puzzle.givens[index] != 0
        let mask = game.candidateMask(at: index, automatic: automatic)
        let error = errors.contains(index)
        return Button { choose(index) } label: {
            ZStack {
                palette.surface
                background(index, number: number)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selection)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: automatic)
                if number != 0 {
                    Text(number.formatted())
                        .font(.system(size: size * 0.59, weight: given ? .bold : .semibold, design: .rounded))
                        .underline(error)
                        .foregroundColor(error ? palette.danger : given ? palette.ink : palette.accent)
                        .transition(reduceMotion ? .identity : .scale(scale: 0.76).combined(with: .opacity))
                } else if mask != 0 {
                    VStack(spacing: 0) {
                        ForEach(0..<3) { row in
                            HStack(spacing: 0) {
                                ForEach(1...3, id: \.self) { column in
                                    let value = row * 3 + column
                                    Text(mask & (UInt16(1) << value) != 0 ? value.formatted() : "")
                                        .font(.system(size: size * 0.21, weight: .medium, design: .monospaced))
                                        .foregroundStyle(palette.muted)
                                        .frame(width: size / 3, height: size / 3)
                                }
                            }
                        }
                    }
                }
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: number)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Row \(index / 9 + 1), column \(index % 9 + 1)")
        .accessibilityValue(cellValue(number, given: given, mask: mask, error: error))
        .accessibilityAddTraits(selection == index ? .isSelected : [])
        .accessibilityIdentifier("cell-\(index)")
    }

    private func cellValue(_ number: Int, given: Bool, mask: UInt16, error: Bool) -> String {
        if number != 0 { return number.formatted() + (given ? ", given" : error ? ", mistake" : "") }
        let candidates = (1...9).filter { mask & (UInt16(1) << $0) != 0 }.map { $0.formatted() }
        return candidates.isEmpty ? "Empty" : "Candidates: " + candidates.joined(separator: ", ")
    }

    private func background(_ index: Int, number: Int) -> Color {
        if selection == index || (highlightPeers && number != 0 && matching == number) { return palette.selection }
        if highlighted.contains(index) { return palette.peer }
        if highlightPeers, let selection {
            if selection / 9 == index / 9 || selection % 9 == index % 9 { return palette.peer }
            if selection / 27 == index / 27 && selection % 9 / 3 == index % 9 / 3 { return palette.peer }
        }
        return ((index / 27) + (index % 9 / 3)).isMultiple(of: 2) ? palette.surface : palette.alt
    }
}
#endif