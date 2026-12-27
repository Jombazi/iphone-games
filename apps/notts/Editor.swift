#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Undo state belongs to the open note, not to a particular UITextView instance.
final class NottsEditingSession: ObservableObject {
    struct Snapshot: Equatable { let text: NSAttributedString, markdown: String, sourceMode: Bool, selection: NSRange }
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    fileprivate var selection = NSRange(location: 0, length: 0)
    fileprivate var current: (() -> Snapshot?)?
    fileprivate var restore: ((Snapshot) -> Void)?
    fileprivate var insertText: ((String) -> Void)?
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    fileprivate func record(_ snapshot: Snapshot) {
        if undoStack.last != snapshot { undoStack.append(snapshot) }
        // Every step holds the whole note, so long notes keep fewer of them.
        let most = max(30, min(300, 3_000_000 / max(1, snapshot.text.length)))
        if undoStack.count > most { undoStack.removeFirst(undoStack.count - most) }
        redoStack.removeAll()
        updateFlags()
    }
    private func updateFlags() { canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty }
    func undo() {
        guard let now = current?(), let before = undoStack.popLast() else { updateFlags(); return }
        redoStack.append(now); selection = before.selection; restore?(before); updateFlags()
    }
    func redo() {
        guard let now = current?(), let after = redoStack.popLast() else { updateFlags(); return }
        undoStack.append(now); selection = after.selection; restore?(after); updateFlags()
    }
    func reset() {
        undoStack.removeAll(); redoStack.removeAll()
        selection = NSRange(location: 0, length: 0); updateFlags()
    }
    func insert(_ markdown: String) { insertText?(markdown) }
}

/// Shows a note as formatted text. `text` is always Markdown; RichText translates.
struct NottsEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    /// A sheet is on top: give up the keyboard, but keep `focused` so it returns when the sheet closes.
    let covered: Bool
    @ObservedObject var session: NottsEditingSession
    let sourceMode: Bool
    let style: EditorStyle
    let onPasteImage: (Data) -> Void
    let onAttach: (NottsAttachmentAction) -> Void
    let onOpen: (String) -> Void
    let inlineImages: [String: UIImage]

    final class EditorView: UITextView {
        weak var coordinator: Coordinator?
        var onPasteImage: ((Data) -> Void)?
        var onLayout: (() -> Void)?
        override func layoutSubviews() { super.layoutSubviews(); onLayout?() }
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }
        override func copy(_ sender: Any?) {
            guard let item = coordinator?.pasteboardItem() else { super.copy(sender); return }
            UIPasteboard.general.setItems([item])
        }
        override func cut(_ sender: Any?) {
            let item = coordinator?.pasteboardItem()
            super.cut(sender)
            if let item { UIPasteboard.general.setItems([item]) }
        }
        override func paste(_ sender: Any?) {
            let board = UIPasteboard.general
            if board.hasImages, let data = board.data(forPasteboardType: UTType.image.identifier) ?? board.image?.pngData() {
                onPasteImage?(data)
            }
            guard board.hasStrings, let coordinator else { return }
            let own = board.data(forPasteboardType: Coordinator.pasteboardType).flatMap { String(data: $0, encoding: .utf8) }
            if let value = own ?? board.string { coordinator.insert(value) }
        }
    }

    /// Lies over the text at the end of a line with code. The note itself doesn't contain it.
    final class CopyButton: UIButton {
        var codes: [NSRange] = []
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> EditorView {
        let coordinator = context.coordinator
        // Built by hand so that drawing and touches use the same, classic text layout.
        let layout = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        coordinator.storage.addLayoutManager(layout)
        let view = EditorView(frame: .zero, textContainer: container)
        view.backgroundColor = Theme.textBackground
        view.tintColor = Theme.textCaret
        coordinator.configureInput(view)
        view.alwaysBounceVertical = false
        view.accessibilityLabel = "Note"
        view.accessibilityIdentifier = "notts.editor"
        view.onPasteImage = onPasteImage
        view.coordinator = coordinator
        coordinator.view = view
        coordinator.load(text, selection: session.selection)
        view.delegate = coordinator
        coordinator.storage.delegate = coordinator
        coordinator.connectSession()
        view.onLayout = { [weak coordinator] in coordinator?.layoutChanged(); coordinator?.placeCopyButtons() }
        view.inputAccessoryView = coordinator.makeBar()
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = coordinator; tap.cancelsTouchesInView = true; view.addGestureRecognizer(tap)
        return view
    }
    func updateUIView(_ view: EditorView, context: Context) {
        let coordinator = context.coordinator
        let changedMode = coordinator.parent.sourceMode != sourceMode
        coordinator.parent = self
        view.onPasteImage = onPasteImage
        coordinator.configureInput(view)
        if coordinator.shownBar != style.bar {
            view.inputAccessoryView = coordinator.makeBar()
            view.reloadInputViews()
        }
        if changedMode || (view.markedTextRange == nil && coordinator.markdown != text) {
            coordinator.load(text, selection: session.selection)
        } else if view.markedTextRange == nil, coordinator.appliedStyle != style || coordinator.imagesChanged(inlineImages) {
            coordinator.restyle()
        }
        if (!focused || covered) && view.isFirstResponder { view.resignFirstResponder() }
        if focused && !covered && !view.isFirstResponder {
            DispatchQueue.main.async { [weak view] in
                guard let view, !view.isFirstResponder, coordinator.parent.focused, !coordinator.parent.covered else { return }
                view.becomeFirstResponder()
                view.selectedRange = Markdown.clamp(session.selection, length: view.textStorage.length)
            }
        }
    }
    static func dismantleUIView(_ view: EditorView, coordinator: Coordinator) {
        coordinator.parent.session.selection = view.selectedRange
        coordinator.parent.session.current = nil
        coordinator.parent.session.restore = nil
        coordinator.parent.session.insertText = nil
        view.onLayout = nil
    }

    final class Coordinator: NSObject, UITextViewDelegate, NSTextStorageDelegate, UIGestureRecognizerDelegate {
        typealias Cell = RichText.Cell
        static let pasteboardType = "com.jombazi.notts.markdown"
        private struct Change { let range: NSRange, text: String, marks: [String], block: RichText.CodeBlock? }
        private enum Target { case box(Int), open(String), copy(NSRange) }

        var parent: NottsEditor
        weak var view: EditorView?
        let storage = NSTextStorage()
        /// The note as it was last loaded or written.
        private(set) var markdown = ""
        private(set) var appliedStyle: EditorStyle?
        private var imageVersions: [String: ObjectIdentifier] = [:]
        private var drawn: [String: NSTextAttachment] = [:]
        private var styledWidth: CGFloat = 0
        /// Set while the text is changed from here, so those changes are not taken for typing.
        private var working = false
        private var pending: Change?
        private var edited: NSRange?
        private var typingMarks: [String] = []
        private(set) var shownBar: [BarButton] = []
        /// Letters typed one after the other are undone together.
        private var lastTyped: (end: Int, at: Date)?
        private var lastCaret = 0
        private var copyButtons: [CopyButton] = []
        private var copyNames: [String] = []
        /// Kept free of text at the end of a line with a copy button.
        private static let copyRoom: CGFloat = 34
        init(_ parent: NottsEditor) { self.parent = parent }

        func configureInput(_ view: UITextView) {
            let style = parent.style
            view.autocorrectionType = style.autocorrect ? .yes : .no
            view.spellCheckingType = style.spelling ? .yes : .no
            view.autocapitalizationType = style.capitals ? .sentences : .none
            view.smartQuotesType = style.smartPunctuation ? .yes : .no
            view.smartDashesType = style.smartPunctuation ? .yes : .no
            view.inlinePredictionType = style.predictions ? .yes : .no
            view.keyboardDismissMode = style.scrollHidesKeyboard ? .interactive : .none
            let inset = UIEdgeInsets(top: 12, left: style.sideMargin, bottom: 12, right: style.sideMargin)
            if view.textContainerInset != inset { view.textContainerInset = inset }
        }

        // MARK: Session

        func connectSession() {
            parent.session.current = { [weak self] in self?.snapshot() }
            parent.session.restore = { [weak self] snapshot in self?.restore(snapshot) }
            parent.session.insertText = { [weak self] value in self?.insert(value) }
        }
        private func snapshot() -> NottsEditingSession.Snapshot {
            .init(text: NSAttributedString(attributedString: storage), markdown: markdown, sourceMode: parent.sourceMode,
                  selection: view?.selectedRange ?? NSRange(location: 0, length: 0))
        }
        private func record() { lastTyped = nil; parent.session.record(snapshot()) }
        private func restore(_ snapshot: NottsEditingSession.Snapshot) {
            lastTyped = nil
            if snapshot.sourceMode == parent.sourceMode {
                working = true
                storage.setAttributedString(snapshot.text)
                working = false
                markdown = snapshot.markdown
                restyle()
                select(snapshot.selection)
            } else {
                load(snapshot.markdown, selection: NSRange(location: 0, length: 0))
            }
            parent.session.selection = view?.selectedRange ?? snapshot.selection
            parent.text = markdown
        }
        func load(_ value: String, selection: NSRange) {
            working = true
            storage.setAttributedString(parent.sourceMode ? NSAttributedString(string: value) : RichText.attributed(RichText.document(value)))
            working = false
            markdown = value; pending = nil; edited = nil; lastTyped = nil
            // Laying out only what is visible keeps very long notes quick to open.
            view?.layoutManager.allowsNonContiguousLayout = storage.length > 30_000
            restyle()
            select(selection)
        }
        /// Hands the note back as Markdown.
        private func publish() {
            markdown = parent.sourceMode ? storage.string : RichText.markdown(read(NSRange(location: 0, length: storage.length)))
            parent.session.selection = view?.selectedRange ?? parent.session.selection
            parent.text = markdown
            view?.setNeedsLayout()
        }
        private func select(_ range: NSRange) {
            guard let view else { return }
            working = true
            view.selectedRange = Markdown.clamp(range, length: storage.length)
            working = false
            lastCaret = view.selectedRange.location
            updateTyping()
        }

        // MARK: Reading the text

        private func read(_ range: NSRange) -> [Cell] { RichText.cells(storage, in: range) }
        /// The line around a position, without its line break. Only "\n" ends a line here.
        private func lineRange(at position: Int) -> NSRange {
            let text = storage.mutableString, length = text.length, position = min(max(0, position), length)
            let before = text.range(of: "\n", options: [.backwards, .literal], range: NSRange(location: 0, length: position))
            let start = before.location == NSNotFound ? 0 : NSMaxRange(before)
            let after = text.range(of: "\n", options: .literal, range: NSRange(location: position, length: length - position))
            return NSRange(location: start, length: (after.location == NSNotFound ? length : after.location) - start)
        }
        /// The start of a line is enough to know its markers.
        private func lead(of line: NSRange) -> (kinds: [RichText.Kind], caret: Int, indent: Int) {
            RichText.lead(read(NSRange(location: line.location, length: min(line.length, 80))))
        }
        private func block(at position: Int) -> RichText.CodeBlock? {
            position >= 0 && position < storage.length ? storage.attribute(.nottsBlock, at: position, effectiveRange: nil) as? RichText.CodeBlock : nil
        }
        private func marks(at position: Int) -> [String] {
            position >= 0 && position < storage.length ? storage.attribute(.nottsMarks, at: position, effectiveRange: nil) as? [String] ?? [] : []
        }
        private func raw(at position: Int) -> String? {
            guard position >= 0, position < storage.length, storage.mutableString.character(at: position) == RichText.atom else { return nil }
            return storage.attribute(.nottsRaw, at: position, effectiveRange: nil) as? String
        }

        // MARK: Changing the text

        /// Formatting alone never replaces characters: that would interrupt autocorrection and dictation.
        private func write(_ cells: [Cell], over range: NSRange) {
            let new = RichText.attributed(cells)
            if range.length == new.length, (storage.mutableString.substring(with: range) as NSString).isEqual(to: new.string) {
                new.enumerateAttributes(in: NSRange(location: 0, length: new.length)) { attributes, part, _ in
                    storage.setAttributes(attributes, range: NSRange(location: range.location + part.location, length: part.length))
                }
            } else {
                storage.replaceCharacters(in: range, with: new)
            }
        }
        private func replace(_ range: NSRange, with cells: [Cell], selection: NSRange) {
            working = true
            write(cells, over: range)
            style(NSRange(location: range.location, length: cells.count))
            working = false
            select(selection)
            publish()
        }
        /// Reads every line in a range again. True when the caret's own line changed.
        private func settle(_ range: NSRange, caret: inout Int, reading: Bool) -> Bool {
            var at = min(range.location, storage.length), end = min(NSMaxRange(range), storage.length), converted = false
            while true {
                let line = lineRange(at: at)
                let holdsCaret = caret >= line.location && caret <= NSMaxRange(line)
                let result = RichText.settle(read(line), caret: holdsCaret ? caret - line.location : 0, reading: reading)
                if result.changed {
                    write(result.cells, over: line)
                    let growth = result.cells.count - line.length
                    if holdsCaret { caret = line.location + result.caret; converted = true } else if caret > NSMaxRange(line) { caret += growth }
                    end += growth
                }
                let stop = line.location + result.cells.count
                if stop < storage.length {
                    let point = NSRange(location: stop, length: 1)
                    storage.removeAttribute(.nottsMarks, range: point)
                    if let first = result.cells.first {
                        if let block = first.block { storage.addAttribute(.nottsBlock, value: block, range: point) }
                        else { storage.removeAttribute(.nottsBlock, range: point) }
                    }
                }
                style(NSRange(location: line.location, length: result.cells.count))
                at = stop + 1
                if at > end || at > storage.length { return converted }
            }
        }
        func insert(_ value: String) {
            guard let view else { return }
            let range = Markdown.clamp(view.selectedRange, length: storage.length)
            record()
            let start = lineRange(at: range.location).location
            var cells: [Cell]
            if parent.sourceMode {
                cells = value.utf16.map { Cell(unit: $0) }
            } else if let block = block(at: start) {
                cells = value.replacingOccurrences(of: "\r\n", with: "\n").utf16.map { Cell(unit: $0, block: block) }
            } else if start == range.location {
                cells = RichText.document(value)
            } else {
                // The first piece joins a line that is already there, so it is read together with that line.
                let units = Array(value.replacingOccurrences(of: "\r\n", with: "\n").utf16)
                let stop = units.firstIndex(of: RichText.newline) ?? units.count
                cells = units[..<stop].map { Cell(unit: $0, marks: typingMarks) }
                if stop < units.count { cells += [Cell(unit: RichText.newline)] + RichText.document(RichText.text(units[(stop + 1)...])) }
            }
            var caret = range.location + cells.count
            working = true
            storage.replaceCharacters(in: range, with: RichText.attributed(cells))
            let changed = NSRange(location: range.location, length: cells.count)
            if parent.sourceMode { style(changed) } else { _ = settle(changed, caret: &caret, reading: true) }
            working = false
            edited = nil
            select(NSRange(location: caret, length: 0))
            view.scrollRangeToVisible(view.selectedRange)
            publish()
        }
        /// Return continues a list, or ends it on an empty item. False means an ordinary new line.
        private func newLine(at position: Int) -> Bool {
            let range = lineRange(at: position), cells = read(range)
            if let block = block(at: range.location) {
                // Return on an empty last line leaves the code.
                guard cells.isEmpty, self.block(at: range.location + 1) !== block else { return false }
                working = true
                storage.removeAttribute(.nottsBlock, range: NSRange(location: range.location, length: 1))
                style(range)
                working = false
                select(NSRange(location: position, length: 0))
                publish()
                return true
            }
            guard !cells.contains(where: { RichText.kind($0) == .rule }) else { return false }
            // Both halves are written out separately, so formatting around the caret stays whole.
            let caret = position - range.location
            let left = RichText.source(Array(cells[..<caret])).units, right = RichText.source(Array(cells[caret...])).units
            guard let edit = Markdown.continueList(RichText.text(left + right), at: left.count) else { return false }
            let new = RichText.document(edit.text), place = RichText.caret(edit.selection.location, starts: RichText.map(new).starts)
            replace(range, with: new, selection: NSRange(location: range.location + place, length: 0))
            return true
        }

        // MARK: Buttons

        func perform(_ action: MarkdownAction) {
            guard let view else { return }
            if parent.sourceMode {
                let edit = Markdown.apply(action, to: storage.string, selection: view.selectedRange)
                guard edit.text != storage.string else { return }
                record()
                load(edit.text, selection: edit.selection)
                publish()
            } else {
                switch action {
                case .bold: format(.bold)
                case .italic: format(.italic)
                case .strike: format(.strike)
                case .code: format(.code)
                case .link: askForLink(toNote: false)
                case .internalLink: askForLink(toNote: true)
                case .bullet, .numbered, .checklist, .quote: changeLines(action)
                }
            }
            view.becomeFirstResponder()
        }
        private func format(_ style: RichText.Style) {
            guard let view else { return }
            let range = view.selectedRange
            guard range.length == 0 else { format(style, on: nil, in: range); return }
            // Nothing is selected: what is typed next gets the formatting, or loses it.
            guard block(at: lineRange(at: range.location).location) == nil else { return }
            if typingMarks.contains(where: style.matches) { typingMarks.removeAll(where: style.matches) } else { typingMarks.append(style.mark) }
            applyTyping()
        }
        private func format(_ style: RichText.Style, on wanted: Bool?, in range: NSRange) {
            var parts: [(line: NSRange, local: Range<Int>, cells: [Cell])] = [], at = range.location
            while at < NSMaxRange(range) {
                let line = lineRange(at: at)
                let from = max(range.location, line.location) - line.location, to = min(NSMaxRange(range), NSMaxRange(line)) - line.location
                if from < to, block(at: line.location) == nil { parts.append((line, from..<to, read(line))) }
                at = NSMaxRange(line) + 1
            }
            let covered = parts.compactMap { RichText.covers($0.cells[$0.local], style) }
            guard !covered.isEmpty else { return }
            let on = wanted ?? covered.contains(false)
            var changes: [(line: NSRange, cells: [Cell])] = []
            for part in parts {
                if let cells = RichText.apply(style, on: on, to: part.cells, in: part.local) { changes.append((part.line, cells)) }
            }
            guard !changes.isEmpty else { return }
            record()
            working = true
            for change in changes { write(change.cells, over: change.line); self.style(change.line) }
            working = false
            select(range)
            publish()
        }
        private func changeLines(_ action: MarkdownAction) {
            guard let view else { return }
            let selection = view.selectedRange
            let first = lineRange(at: selection.location)
            let last = lineRange(at: selection.length == 0 ? selection.location : NSMaxRange(selection) - 1)
            let range = NSUnionRange(first, last), cells = read(range)
            guard block(at: range.location) == nil, !cells.contains(where: { $0.block != nil }) else { return }
            let before = RichText.map(cells)
            let from = RichText.offset(selection.location - range.location, in: cells, starts: before.starts)
            let to = RichText.offset(NSMaxRange(selection) - range.location, in: cells, starts: before.starts)
            let edit = Markdown.apply(action, to: RichText.text(before.units), selection: NSRange(location: from, length: to - from))
            record()
            let new = RichText.document(edit.text), starts = RichText.map(new).starts
            let start = RichText.caret(edit.selection.location, starts: starts), end = RichText.caret(NSMaxRange(edit.selection), starts: starts)
            replace(range, with: new, selection: NSRange(location: range.location + start, length: end - start))
        }
        /// The whole link around the selection, if there is one.
        private func linkRange(_ selection: NSRange) -> (range: NSRange, mark: String)? { markedRange(selection, RichText.isLink) }
        private func markedRange(_ selection: NSRange, _ wanted: (String) -> Bool) -> (range: NSRange, mark: String)? {
            let line = lineRange(at: selection.location), cells = read(line)
            let at = min(selection.location - line.location, cells.count - 1)
            guard at >= 0, let mark = cells[at].marks.last(where: wanted) else { return nil }
            var from = at, to = at + 1
            while from > 0, cells[from - 1].marks.contains(mark) { from -= 1 }
            while to < cells.count, cells[to].marks.contains(mark) { to += 1 }
            return (NSRange(location: line.location + from, length: to - from), mark)
        }
        private func askForLink(toNote: Bool) {
            guard let view, let host = sequence(first: view as UIResponder, next: { $0.next }).compactMap({ $0 as? UIViewController }).first else { return }
            let selection = view.selectedRange, old = linkRange(selection), range = old?.range ?? selection
            let alert = UIAlertController(title: toNote ? "Internal link" : "Link", message: nil, preferredStyle: .alert)
            if range.length == 0, !toNote { alert.addTextField { $0.placeholder = "Text" } }
            alert.addTextField { field in
                field.placeholder = toNote ? "Note" : "Address"
                field.autocapitalizationType = toNote ? .sentences : .none
                field.autocorrectionType = .no
                field.keyboardType = toNote ? .default : .URL
                if let old, old.mark.hasPrefix("[[") == toNote { field.text = old.mark == "<" ? self.storage.mutableString.substring(with: old.range) : RichText.address(old.mark) }
                else if toNote, range.length > 0 { field.text = RichText.plain(self.read(range)) }
            }
            func back(_ work: @escaping () -> Void) -> (UIAlertAction) -> Void {
                { _ in DispatchQueue.main.async { work(); self.view?.becomeFirstResponder() } }
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel, handler: back { self.select(selection) }))
            if let old { alert.addAction(UIAlertAction(title: "Remove", style: .destructive, handler: back { self.format(.link(""), on: false, in: old.range) })) }
            alert.addAction(UIAlertAction(title: "Save", style: .default, handler: back { [weak alert] in
                let fields = alert?.textFields ?? [], value = (fields.last?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { return }
                let style: RichText.Style
                if toNote {
                    style = .note(value.components(separatedBy: CharacterSet(charactersIn: "[]|\n")).joined(separator: " "))
                } else {
                    var address = value
                    for (character, code) in [(" ", "%20"), ("(", "%28"), (")", "%29"), ("<", "%3C"), (">", "%3E")] { address = address.replacingOccurrences(of: character, with: code) }
                    if !address.contains(":"), !address.hasPrefix("/"), !address.hasPrefix("#"), address.contains(".") { address = "https://" + address }
                    style = .link(address)
                }
                guard range.length == 0 else { self.format(style, on: true, in: range); return }
                let typed = fields.count > 1 ? fields[0].text ?? "" : value
                self.add(typed.isEmpty ? value : typed, as: style, at: range.location)
            }))
            host.present(alert, animated: true)
        }
        private func add(_ text: String, as style: RichText.Style, at position: Int) {
            guard position <= storage.length, block(at: lineRange(at: position).location) == nil else { return }
            let line = lineRange(at: position), new = text.replacingOccurrences(of: "\n", with: " ").utf16.map { Cell(unit: $0) }
            var cells = read(line)
            let from = position - line.location, range = from..<(from + new.count)
            cells.insert(contentsOf: new, at: from)
            guard let linked = RichText.apply(style, on: true, to: cells, in: range) else { return }
            record()
            replace(line, with: linked, selection: NSRange(location: line.location + range.upperBound, length: 0))
        }

        // MARK: Copying

        /// Other apps get the words. Notts gets the formatting too.
        func pasteboardItem() -> [String: Any]? {
            guard let view, !parent.sourceMode, view.selectedRange.length > 0 else { return nil }
            let cells = read(view.selectedRange)
            let inCode = cells[0].block != nil && cells.allSatisfy { $0.block === cells[0].block }
            let text = RichText.plain(cells), own = inCode ? text : RichText.markdown(cells)
            return [UTType.utf8PlainText.identifier: text, Self.pasteboardType: Data(own.utf8)]
        }

        /// Spread over the width, or scrolling when there are more buttons than fit.
        func makeBar() -> UIView? {
            shownBar = parent.style.bar
            guard !shownBar.isEmpty else { return nil }
            let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 0, height: 44), inputViewStyle: .keyboard)
            bar.backgroundColor = Theme.actionBarBackground
            let scroll = UIScrollView(), row = UIStackView()
            scroll.showsHorizontalScrollIndicator = false
            row.distribution = .fillEqually
            for item in shownBar { row.addArrangedSubview(button(item)) }
            for view in [scroll, row] { view.translatesAutoresizingMaskIntoConstraints = false }
            let fits = row.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
            fits.priority = .defaultHigh
            bar.addSubview(scroll); scroll.addSubview(row)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: bar.topAnchor), scroll.heightAnchor.constraint(equalToConstant: 44),
                row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor), row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
                row.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor), fits
            ])
            return bar
        }
        private func button(_ item: BarButton) -> UIButton {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: item.icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18)), for: .normal)
            button.tintColor = Theme.actionBarKeyForeground
            button.accessibilityLabel = item.title
            button.accessibilityIdentifier = "notts.editor." + item.rawValue
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            switch item {
            case .format: button.menu = formatMenu(); button.showsMenuAsPrimaryAction = true
            case .attach: button.menu = attachMenu(); button.showsMenuAsPrimaryAction = true
            default: button.addAction(UIAction { [weak self] _ in self?.press(item) }, for: .touchUpInside)
            }
            return button
        }
        private func press(_ item: BarButton) {
            if let action = item.action { perform(action) }
            else if item == .paste { view?.paste(nil) }
            else if item == .hide { view?.resignFirstResponder() }
        }
        private func formatMenu() -> UIMenu {
            let items: [BarButton] = [.bold, .italic, .strike, .code, .quote, .link, .note, .bullet, .numbered]
            return UIMenu(children: items.map { item in
                UIAction(title: item.title, image: UIImage(systemName: item.icon)) { [weak self] _ in self?.press(item) }
            })
        }
        private func attachMenu() -> UIMenu {
            let items: [(String, String, NottsAttachmentAction)] = [
                ("Scan Document", "doc.viewfinder", .scan), ("Attach File", "doc", .file), ("Photos", "photo", .photos), ("Camera", "camera", .camera)
            ]
            return UIMenu(children: items.map { title, icon, action in
                UIAction(title: title, image: UIImage(systemName: icon)) { [weak self] _ in self?.parent.onAttach(action) }
            })
        }

        // MARK: Typing

        func textViewDidBeginEditing(_ textView: UITextView) { parent.focused = true }
        func textViewDidEndEditing(_ textView: UITextView) { parent.session.selection = textView.selectedRange; if !parent.covered { parent.focused = false } }
        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions, range editedRange: NSRange, changeInLength delta: Int) {
            guard !working, editedMask.contains(.editedCharacters) else { return }
            edited = edited.map { NSUnionRange($0, editedRange) } ?? editedRange
        }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText value: String) -> Bool {
            let letter = range.length == 0 && value.count == 1 && value.first?.isWhitespace == false
            let continues = lastTyped.map { $0.end == range.location && Date().timeIntervalSince($0.at) < 2 } ?? false
            if !(letter && continues) { record() }
            lastTyped = letter ? (range.location + (value as NSString).length, Date()) : nil
            pending = nil
            guard !parent.sourceMode, textView.markedTextRange == nil else { return true }
            if value == "\n", range.length == 0, parent.style.continueLists || block(at: lineRange(at: range.location).location) != nil,
               newLine(at: range.location) { return false }
            // A corrected word keeps the formatting of the word it replaces.
            let marks = range.length > 0 && raw(at: range.location) == nil ? self.marks(at: range.location) : typingMarks
            pending = Change(range: range, text: value, marks: value == "\n" ? [] : marks, block: block(at: lineRange(at: range.location).location))
            return true
        }
        func textViewDidChange(_ textView: UITextView) {
            guard !working else { return }
            let change = pending, touched = edited
            guard !parent.sourceMode, textView.markedTextRange == nil else {
                if textView.markedTextRange == nil, let touched {
                    // A first Arabic letter turns the line here too.
                    edited = nil; working = true; style(touched); working = false
                    applyTyping()
                }
                publish(); return
            }
            pending = nil; edited = nil
            var caret = textView.selectedRange.location
            working = true
            if let change {
                let new = NSRange(location: change.range.location, length: (change.text as NSString).length)
                if new.length > 0, NSMaxRange(new) <= storage.length, storage.mutableString.substring(with: new) == change.text {
                    storage.setAttributes(RichText.attributes(marks: change.marks, block: change.block), range: new)
                }
            }
            let symbols = change?.text.unicodeScalars.contains { !CharacterSet.alphanumerics.contains($0) } ?? true
            let here = NSRange(location: caret, length: 0)
            let converted = settle(touched.map { NSUnionRange($0, here) } ?? here, caret: &caret, reading: symbols)
            working = false
            if converted || caret != textView.selectedRange.location {
                select(NSRange(location: caret, length: 0))
                // The symbol just typed closed the formatting, so what follows is outside it.
                let next = marks(at: caret)
                typingMarks = caret > lineRange(at: caret).location ? marks(at: caret - 1).filter { next.contains($0) } : []
                applyTyping()
                textView.scrollRangeToVisible(textView.selectedRange)
            } else if let change, !change.text.isEmpty {
                lastCaret = caret
                typingMarks = change.marks
                applyTyping()
            } else {
                lastCaret = caret
                updateTyping()
            }
            publish()
        }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !working else { return }
            parent.session.selection = textView.selectedRange
            guard !parent.sourceMode, pending == nil, textView.markedTextRange == nil else { return }
            keepOutOfMarkers(textView)
            updateTyping()
        }
        /// The caret never stands in front of a box or bullet, where typing makes no sense.
        private func keepOutOfMarkers(_ textView: UITextView) {
            let selection = textView.selectedRange, before = lastCaret
            lastCaret = selection.location
            guard selection.length == 0 else { return }
            let line = lineRange(at: selection.location), start = line.location + lead(of: line).caret
            guard selection.location < start else { return }
            // Moving left from the first letter goes on to the line above.
            let caret = before == start && line.location > 0 ? line.location - 1 : start
            working = true
            textView.selectedRange = NSRange(location: caret, length: 0)
            working = false
            lastCaret = caret
            parent.session.selection = textView.selectedRange
        }
        private func updateTyping() {
            guard let view, !parent.sourceMode else { typingMarks = []; applyTyping(); return }
            let caret = min(view.selectedRange.location, storage.length), line = lineRange(at: caret)
            let left = caret > line.location ? marks(at: caret - 1) : nil, right = caret < NSMaxRange(line) ? marks(at: caret) : nil
            // Text typed at the edge of a link or code stays outside it.
            typingMarks = (left ?? right ?? []).filter { mark in
                guard RichText.isLink(mark) || RichText.isCode(mark) else { return true }
                return left?.contains(mark) == true && right?.contains(mark) == true
            }
            applyTyping()
        }
        private func applyTyping() {
            guard let view else { return }
            let line = lineRange(at: view.selectedRange.location), code = parent.sourceMode ? nil : block(at: line.location)
            var attributes = look(marks: typingMarks, code: code != nil, kinds: parent.sourceMode ? [] : lead(of: line).kinds, title: isTitle(line))
            // An empty note starts on the side of the keyboard's language.
            let keyboard = storage.length > 0 ? nil : view.textInputMode?.primaryLanguage.map { NSLocale.characterDirection(forLanguage: $0) == .rightToLeft }
            attributes[.paragraphStyle] = paragraph(indent: 0, fromRight: keyboard ?? fromRight(line))
            attributes.merge(RichText.attributes(marks: typingMarks, block: code)) { _, new in new }
            view.typingAttributes = attributes
        }

        // MARK: Drawing

        func imagesChanged(_ images: [String: UIImage]) -> Bool { images.mapValues { ObjectIdentifier($0) } != imageVersions }
        private var width: CGFloat {
            guard let view else { return 0 }
            return view.bounds.width - view.textContainerInset.left - view.textContainerInset.right - 2 * view.textContainer.lineFragmentPadding
        }
        func restyle() {
            appliedStyle = parent.style
            imageVersions = parent.inlineImages.mapValues { ObjectIdentifier($0) }
            styledWidth = width
            drawn = [:]
            working = true
            style(NSRange(location: 0, length: storage.length))
            working = false
            applyTyping()
            view?.setNeedsLayout()
        }
        /// The first line is the title, as in Apple's Notes and in Drafts.
        private func isTitle(_ line: NSRange) -> Bool { line.location == 0 && !parent.sourceMode && block(at: 0) == nil }
        /// Arabic and Hebrew lines read from the right. A line without letters follows the one above; code never turns.
        private func fromRight(_ line: NSRange) -> Bool {
            guard parent.sourceMode || block(at: line.location) == nil else { return false }
            if let right = Pin.readsFromRight(storage.mutableString.substring(with: line)) { return right }
            guard line.location > 0 else { return false }
            return (storage.attribute(.paragraphStyle, at: line.location - 1, effectiveRange: nil) as? NSParagraphStyle)?.baseWritingDirection == .rightToLeft
        }
        private func paragraph(indent: CGFloat, fromRight: Bool, copies: Bool = false) -> NSParagraphStyle {
            let paragraph = NSMutableParagraphStyle()
            paragraph.baseWritingDirection = fromRight ? .rightToLeft : .leftToRight
            paragraph.alignment = fromRight ? .right : .left
            paragraph.lineSpacing = parent.style.lineSpacing
            paragraph.headIndent = indent
            if copies { paragraph.tailIndent = -Self.copyRoom }
            return paragraph
        }
        private func look(marks: [String], code: Bool, kinds: [RichText.Kind], title: Bool) -> [NSAttributedString.Key: Any] {
            var bold = false, italic = false, strike = false, mono = code, scale: CGFloat = 1
            var color = Theme.foreground, fill: UIColor? = code ? Theme.codeBackground : nil
            for kind in kinds {
                if case .heading(let level) = kind { bold = true; color = Theme.heading; scale = level == 1 ? 1.4 : level == 2 ? 1.2 : 1.08 }
                if kind == .check(true), parent.style.strikeDone { strike = true; color = Theme.strikethrough }
            }
            if title { bold = true; scale = max(scale, parent.style.titleScale) }
            for mark in marks {
                switch mark {
                case "**", "__": bold = true
                case "*", "_": italic = true
                case "~~": strike = true; color = Theme.strikethrough
                case "==": fill = Theme.tintYellow.withAlphaComponent(0.3)
                default:
                    if RichText.isCode(mark) { mono = true; fill = Theme.codeBackground } else { color = Theme.link }
                }
            }
            if mono { color = Theme.code }
            var font = parent.style.font(scale: scale, bold: bold, italic: italic)
            if mono { font = UIFont.monospacedSystemFont(ofSize: font.pointSize * 0.94, weight: bold ? .bold : .regular) }
            var out: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if strike { out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue; out[.strikethroughColor] = color }
            if let fill { out[.backgroundColor] = fill }
            return out
        }
        private static let webAddress = try! NSRegularExpression(pattern: "https?://[^\\s<>]+")
        /// Styles every line a range touches.
        private func style(_ range: NSRange) {
            storage.beginEditing()
            defer { storage.endEditing() }
            var at = lineRange(at: range.location).location
            while at < storage.length {
                let line = lineRange(at: at)
                styleLine(line, whole: NSRange(location: line.location, length: min(line.length + 1, storage.length - line.location)))
                at = NSMaxRange(line) + 1
                if at > NSMaxRange(range) { return }
            }
        }
        private func styleLine(_ line: NSRange, whole: NSRange) {
            let start: (kinds: [RichText.Kind], caret: Int, indent: Int) = parent.sourceMode ? ([], 0, 0) : lead(of: line)
            let title = isTitle(line), fromRight = self.fromRight(line)
            var parts: [(range: NSRange, old: [NSAttributedString.Key: Any])] = []
            storage.enumerateAttributes(in: whole) { attributes, part, _ in parts.append((part, attributes)) }
            for (range, old) in parts {
                let marks = old[.nottsMarks] as? [String] ?? [], raw = old[.nottsRaw] as? String, block = old[.nottsBlock] as? RichText.CodeBlock
                var new = look(marks: marks, code: block != nil, kinds: start.kinds, title: title)
                new.merge(RichText.attributes(marks: marks, raw: raw, block: block)) { _, own in own }
                storage.setAttributes(new, range: range)
                guard let raw else { continue }
                for i in range.location..<NSMaxRange(range) where storage.mutableString.character(at: i) == RichText.atom {
                    storage.addAttribute(.attachment, value: attachment(raw, title: title, fromRight: fromRight), range: NSRange(location: i, length: 1))
                    storage.removeAttribute(.strikethroughStyle, range: NSRange(location: i, length: 1))
                }
            }
            if !parent.sourceMode, line.length > 8, block(at: line.location) == nil {
                let text = storage.mutableString.substring(with: line)
                for match in Self.webAddress.matches(in: text, range: NSRange(location: 0, length: line.length)) {
                    storage.addAttribute(.foregroundColor, value: Theme.link, range: NSRange(location: line.location + match.range.location, length: match.range.length))
                }
            }
            // Wrapped lines start under the text, not under the box or number.
            let indent = start.indent > 0 ? storage.attributedSubstring(from: NSRange(location: line.location, length: start.indent)).size().width : 0
            let copies = !parent.sourceMode && (block(at: line.location) != nil || !inlineCodes(in: line).isEmpty)
            storage.addAttribute(.paragraphStyle, value: paragraph(indent: ceil(indent), fromRight: fromRight, copies: copies), range: whole)
        }
        private func attachment(_ raw: String, title: Bool, fromRight: Bool) -> NSTextAttachment {
            let key = (title ? "1" : "0") + (fromRight ? "1" : "0") + raw
            if let old = drawn[key] { return old }
            let font = parent.style.font(scale: title ? parent.style.titleScale : 1), limit = max(120, width), new = NSTextAttachment()
            func use(_ image: UIImage, _ label: String?, below: CGFloat? = nil) {
                new.image = image
                // Centred on the capitals next to it, unless told otherwise.
                new.bounds = CGRect(origin: CGPoint(x: 0, y: below ?? (font.capHeight - image.size.height) / 2), size: image.size)
                new.accessibilityLabel = label
            }
            switch RichText.kind(of: raw) {
            case .check(let done): use(Drawing.box(done: done, font: font, fromRight: fromRight), done ? "Checked" : "Not checked")
            case .bullet: use(Drawing.bullet(font: font, fromRight: fromRight), nil)
            case .quote: use(Drawing.bar(font: font, fromRight: fromRight), "Quote", below: font.descender)
            case .rule: use(Drawing.rule(width: limit, font: font), nil)
            case .embed:
                let embed = RichText.embed(raw)
                if let picture = parent.inlineImages[embed.reference] {
                    use(Drawing.picture(picture, limit: limit * parent.style.pictureScale, width: embed.width.map { CGFloat($0) }), embed.name, below: font.descender)
                } else {
                    use(Drawing.chip(embed.name, font: font, limit: limit), embed.name)
                }
            case .heading, nil:
                // Nothing to see, but it has to be there: deleting it turns the heading into plain text.
                new.image = Drawing.nothing
                new.bounds = CGRect(x: 0, y: 0, width: 0.01, height: 1)
            }
            drawn[key] = new
            return new
        }
        func layoutChanged() {
            guard width > 0, abs(width - styledWidth) > 0.5 else { return }
            // Pictures and lines fit the new width. Not during layout itself.
            styledWidth = width
            DispatchQueue.main.async { [weak self] in
                guard let self, self.view?.markedTextRange == nil else { return }
                self.restyle()
            }
        }

        // MARK: Copy buttons

        private func inlineCodes(in line: NSRange) -> [NSRange] {
            var found: [NSRange] = []
            storage.enumerateAttribute(.nottsMarks, in: line) { value, part, _ in
                guard let marks = value as? [String], marks.contains(where: RichText.isCode) else { return }
                // Code that is partly bold comes in pieces.
                if let last = found.last, NSMaxRange(last) == part.location { found[found.count - 1] = NSUnionRange(last, part) } else { found.append(part) }
            }
            return found
        }
        /// The code in the lines a range touches, and the character each button stands next to.
        private func copyPlaces(in range: NSRange) -> [(codes: [NSRange], beside: Int)] {
            var found: [(codes: [NSRange], beside: Int)] = [], at = lineRange(at: range.location).location
            while at < storage.length, at <= NSMaxRange(range) {
                if block(at: at) != nil {
                    var whole = NSRange()
                    _ = storage.attribute(.nottsBlock, at: at, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
                    found.append(([whole], whole.location))
                    at = NSMaxRange(whole)
                } else {
                    let line = lineRange(at: at), codes = inlineCodes(in: line)
                    if !codes.isEmpty { found.append((codes, NSMaxRange(line) - 1)) }
                    at = NSMaxRange(line) + 1
                }
            }
            return found
        }
        /// Runs with every layout, so also while scrolling. Only lines on screen get a button.
        func placeCopyButtons() {
            guard let view, !working else { return }
            let layout = view.layoutManager, inset = view.textContainerInset
            var places: [(codes: [NSRange], beside: Int)] = []
            if !parent.sourceMode, storage.length > 0, width > 0 {
                let seen = layout.glyphRange(forBoundingRect: view.bounds.offsetBy(dx: -inset.left, dy: -inset.top), in: view.textContainer)
                places = copyPlaces(in: layout.characterRange(forGlyphRange: seen, actualGlyphRange: nil))
            }
            while copyButtons.count < places.count {
                let button = makeCopyButton()
                copyButtons.append(button)
                view.addSubview(button)
            }
            for (button, place) in zip(copyButtons, places) {
                button.codes = place.codes
                button.showsMenuAsPrimaryAction = place.codes.count > 1
                let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: place.beside), effectiveRange: nil)
                let style = storage.attribute(.paragraphStyle, at: place.beside, effectiveRange: nil) as? NSParagraphStyle
                let edge = view.textContainer.lineFragmentPadding, height = max(30, line.height)
                let left = style?.baseWritingDirection == .rightToLeft ? inset.left + edge - 10 : view.bounds.width - inset.right - edge - Self.copyRoom
                let frame = CGRect(x: left, y: inset.top + line.midY - parent.style.lineSpacing / 2 - height / 2, width: Self.copyRoom + 10, height: height)
                if button.frame != frame { button.frame = frame }
            }
            for (index, button) in copyButtons.enumerated() where button.isHidden != (index >= places.count) { button.isHidden = index >= places.count }
            nameCopyButtons(places.flatMap(\.codes))
        }
        private func makeCopyButton() -> CopyButton {
            let button = CopyButton(type: .system)
            button.setImage(UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14)), for: .normal)
            button.tintColor = Theme.markup
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button, button.codes.count == 1 else { return }
                self.copy(button.codes[0], above: button.frame)
            }, for: .touchUpInside)
            // A line with several pieces of code asks which one.
            button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self, weak button] done in
                guard let self, let button else { done([]); return }
                done(button.codes.map { code in
                    UIAction(title: self.words(of: code)) { [weak self, weak button] _ in
                        if let self, let button { self.copy(code, above: button.frame) }
                    }
                })
            }])
            return button
        }
        /// VoiceOver sees the note as one element, without the buttons in it. It offers them as actions.
        private func nameCopyButtons(_ codes: [NSRange]) {
            // The start of the code is enough for a name; long blocks are not read again with every scroll step.
            let starts = codes.map { words(of: NSRange(location: $0.location, length: min($0.length, 60))) }
            let names = zip(codes, starts).map { "\($0.location) \($0.length) \($1)" }
            guard names != copyNames else { return }
            copyNames = names
            view?.accessibilityCustomActions = zip(codes, starts).map { code, start in
                UIAccessibilityCustomAction(name: "Copy " + start) { [weak self] _ in
                    guard let self else { return false }
                    self.copy(code, above: self.rect(code.location))
                    return true
                }
            }
        }
        private func words(of code: NSRange) -> String {
            guard NSMaxRange(code) <= storage.length else { return "" }
            let text = RichText.plain(read(code))
            return text.hasSuffix("\n") ? String(text.dropLast()) : text
        }
        private func copy(_ code: NSRange, above place: CGRect) {
            let text = words(of: code)
            guard !text.isEmpty else { return }
            UIPasteboard.general.string = text
            showCopied(above: place)
        }

        // MARK: Touches

        private func rect(_ index: Int) -> CGRect {
            guard let view else { return .null }
            let glyphs = view.layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
            return view.layoutManager.boundingRect(forGlyphRange: glyphs, in: view.textContainer)
                .offsetBy(dx: view.textContainerInset.left, dy: view.textContainerInset.top)
        }
        private func target(at point: CGPoint) -> Target? {
            guard let view, !parent.sourceMode, storage.length > 0 else { return nil }
            let inside = CGPoint(x: point.x - view.textContainerInset.left, y: point.y - view.textContainerInset.top)
            let index = view.layoutManager.characterIndex(for: inside, in: view.textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
            guard index < storage.length else { return nil }
            let line = lineRange(at: index)
            for i in line.location..<(line.location + min(line.length, 40)) {
                guard let raw = raw(at: i), case .check = RichText.kind(of: raw) else { continue }
                if rect(i).insetBy(dx: -10, dy: -8).contains(point) { return .box(i) }
            }
            guard rect(index).insetBy(dx: -2, dy: -4).contains(point) else { return nil }
            if let raw = raw(at: index), RichText.kind(of: raw) == .embed { return .open(RichText.embed(raw).reference) }
            // While typing, a tap in a link or code places the caret. While reading, it opens the link or copies the code.
            guard !view.isFirstResponder else { return nil }
            if let found = linkRange(NSRange(location: index, length: 0)) {
                return .open(found.mark == "<" ? storage.mutableString.substring(with: found.range) : RichText.address(found.mark))
            }
            if let code = markedRange(NSRange(location: index, length: 0), RichText.isCode) { return .copy(code.range) }
            let text = storage.mutableString.substring(with: line), local = index - line.location
            let match = Self.webAddress.matches(in: text, range: NSRange(location: 0, length: line.length)).first { NSLocationInRange(local, $0.range) }
            return match.map { .open((text as NSString).substring(with: $0.range)) }
        }
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            switch target(at: gesture.location(in: view)) {
            case .box(let index):
                guard let raw = raw(at: index), let selection = view?.selectedRange else { return }
                if parent.style.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                record()
                working = true
                storage.addAttribute(.nottsRaw, value: RichText.ticked(raw), range: NSRange(location: index, length: 1))
                style(NSRange(location: index, length: 0))
                working = false
                select(selection)
                publish()
            case .open(let reference):
                let isAddress = reference.contains("://") || reference.hasPrefix("mailto:") || reference.hasPrefix("tel:")
                if isAddress, let url = URL(string: reference) { UIApplication.shared.open(url) } else { parent.onOpen(reference) }
            case .copy(let range):
                copy(range, above: rect(range.location))
            case nil: break
            }
        }
        private func showCopied(above place: CGRect) {
            guard let view, let window = view.window else { return }
            let label = UILabel(), place = view.convert(place, to: window)
            label.text = "Copied"
            label.font = .preferredFont(forTextStyle: .footnote)
            label.textColor = Theme.foreground
            label.textAlignment = .center
            label.backgroundColor = Theme.border
            label.layer.cornerRadius = 8
            label.clipsToBounds = true
            let size = CGSize(width: ceil(label.intrinsicContentSize.width) + 20, height: ceil(label.intrinsicContentSize.height) + 10)
            label.frame = CGRect(origin: CGPoint(x: max(8, min(place.minX, window.bounds.width - size.width - 8)), y: place.minY - size.height - 4), size: size)
            window.addSubview(label)
            // A delayed animation would make it transparent to VoiceOver at once.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                UIView.animate(withDuration: 0.3) { label.alpha = 0 } completion: { _ in label.removeFromSuperview() }
            }
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            target(at: gestureRecognizer.location(in: view)) != nil
        }
        /// A tap on a box or picture is only that: the text's own tap would also place the caret and bring up the keyboard.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UITapGestureRecognizer
        }
    }
}

/// Everything in a note that is drawn instead of written.
private enum Drawing {
    static let nothing = image(CGSize(width: 1, height: 1)) { }
    private static func image(_ size: CGSize, _ draw: () -> Void) -> UIImage { UIGraphicsImageRenderer(size: size).image { _ in draw() } }

    // The wide gap of a box, bullet or bar is on the side of the text.
    static func box(done: Bool, font: UIFont, fromRight: Bool) -> UIImage {
        let symbol = icon(done ? "checkmark.square.fill" : "square", font.pointSize * 1.2, done ? Theme.link : Theme.markup)
        return image(CGSize(width: ceil(symbol.size.width) + 10, height: ceil(symbol.size.height))) { symbol.draw(at: CGPoint(x: fromRight ? 8 : 2, y: 0)) }
    }
    static func bullet(font: UIFont, fromRight: Bool) -> UIImage {
        let dot = (font.pointSize * 0.34).rounded(), width = ceil(font.pointSize * 1.1)
        return image(CGSize(width: width, height: dot)) {
            Theme.markup.setFill()
            UIBezierPath(ovalIn: CGRect(x: fromRight ? width - dot - 4 : 4, y: 0, width: dot, height: dot)).fill()
        }
    }
    static func bar(font: UIFont, fromRight: Bool) -> UIImage {
        image(CGSize(width: 14, height: ceil(font.lineHeight))) {
            Theme.markup.setFill()
            UIBezierPath(roundedRect: CGRect(x: fromRight ? 10 : 1, y: 0, width: 3, height: ceil(font.lineHeight)), cornerRadius: 1.5).fill()
        }
    }
    static func rule(width: CGFloat, font: UIFont) -> UIImage {
        image(CGSize(width: width, height: 2)) {
            Theme.markup.withAlphaComponent(0.5).setFill()
            UIBezierPath(rect: CGRect(x: 0, y: 0.5, width: width, height: 1)).fill()
        }
    }
    static func picture(_ picture: UIImage, limit: CGFloat, width: CGFloat?) -> UIImage {
        guard picture.size.width > 0, picture.size.height > 0 else { return nothing }
        let wide = max(24, min(limit, width ?? picture.size.width)), scale = min(wide / picture.size.width, 480 / picture.size.height)
        let size = CGSize(width: max(1, picture.size.width * scale), height: max(1, picture.size.height * scale))
        return image(size) {
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8).addClip()
            picture.draw(in: CGRect(origin: .zero, size: size))
        }
    }
    static func chip(_ name: String, font: UIFont, limit: CGFloat) -> UIImage {
        let type = UTType(filenameExtension: (name as NSString).pathExtension)
        let symbol = icon(type?.conforms(to: .image) == true ? "photo" : "doc", font.pointSize, Theme.markup)
        let cut = NSMutableParagraphStyle(); cut.lineBreakMode = .byTruncatingMiddle
        let text = NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: Theme.foreground, .paragraphStyle: cut])
        let room = max(40, limit - symbol.size.width - 32), wide = min(ceil(text.size().width) + 1, room), height = ceil(font.lineHeight) + 12
        let size = CGSize(width: symbol.size.width + wide + 28, height: height)
        return image(size) {
            Theme.tagBackground.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8).fill()
            symbol.draw(at: CGPoint(x: 10, y: (height - symbol.size.height) / 2))
            text.draw(in: CGRect(x: symbol.size.width + 18, y: 6, width: wide, height: ceil(font.lineHeight)))
        }
    }
    private static func icon(_ name: String, _ size: CGFloat, _ color: UIColor) -> UIImage {
        (UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size)) ?? UIImage()).withTintColor(color, renderingMode: .alwaysOriginal)
    }
}
#endif
