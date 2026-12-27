#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Undo state belongs to the open note, not to a particular UITextView instance.
final class NottsEditingSession: ObservableObject {
    struct Snapshot: Equatable { let text: String; let selection: NSRange }
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    fileprivate var selection = NSRange(location: 0, length: 0)
    fileprivate var current: (() -> Snapshot)?
    fileprivate var restore: ((Snapshot) -> Void)?
    fileprivate var insertText: ((String) -> Void)?
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    fileprivate func record(_ snapshot: Snapshot) {
        if undoStack.last != snapshot { undoStack.append(snapshot) }
        redoStack.removeAll()
        updateFlags()
    }
    private func updateFlags() { canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty }
    func undo() {
        guard let before = undoStack.popLast(), let now = current?() else { updateFlags(); return }
        redoStack.append(now); selection = before.selection; restore?(before); updateFlags()
    }
    func redo() {
        guard let after = redoStack.popLast(), let now = current?() else { updateFlags(); return }
        undoStack.append(now); selection = after.selection; restore?(after); updateFlags()
    }
    func reset() {
        undoStack.removeAll(); redoStack.removeAll()
        selection = NSRange(location: 0, length: 0); updateFlags()
    }
    func insert(_ markdown: String) { insertText?(markdown) }
}

struct NottsEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    /// A sheet is on top: give up the keyboard, but keep `focused` so it returns when the sheet closes.
    let covered: Bool
    @ObservedObject var session: NottsEditingSession
    let sourceMode: Bool
    let onPasteImage: (Data) -> Void
    let onAttach: (NottsAttachmentAction) -> Void
    let inlineImages: [String: UIImage]

    final class EditorView: UITextView {
        var onPasteImage: ((Data) -> Void)?
        var onLayout: (() -> Void)?
        override func layoutSubviews() { super.layoutSubviews(); onLayout?() }
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }
        override func paste(_ sender: Any?) {
            let board = UIPasteboard.general
            if board.hasImages, let data = board.data(forPasteboardType: UTType.image.identifier) ?? board.image?.pngData() {
                onPasteImage?(data)
            }
            if board.hasStrings { super.paste(sender) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> EditorView {
        let view = EditorView()
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.autocapitalizationType = .sentences
        view.alwaysBounceVertical = false
        view.accessibilityLabel = "Note"
        view.accessibilityIdentifier = "notts.editor"
        view.onPasteImage = onPasteImage
        context.coordinator.view = view
        view.text = text
        view.selectedRange = Markdown.clamp(session.selection, length: (text as NSString).length)
        view.delegate = context.coordinator
        context.coordinator.connectSession()
        context.coordinator.render(view)
        view.onLayout = { [weak coordinator = context.coordinator] in coordinator?.layoutOverlays() }
        view.inputAccessoryView = context.coordinator.makeBar()
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator; tap.cancelsTouchesInView = false; view.addGestureRecognizer(tap)
        return view
    }
    func updateUIView(_ view: EditorView, context: Context) {
        let coordinator = context.coordinator
        let changedMode = coordinator.parent.sourceMode != sourceMode
        coordinator.parent = self
        view.onPasteImage = onPasteImage
        if view.markedTextRange == nil, view.text != text {
            let selection = Markdown.clamp(session.selection, length: (text as NSString).length)
            view.text = text; view.selectedRange = selection
            coordinator.render(view)
        } else if changedMode || coordinator.imagesChanged(inlineImages) {
            coordinator.render(view)
        }
        if (!focused || covered) && view.isFirstResponder { view.resignFirstResponder() }
        if focused && !covered && !view.isFirstResponder {
            DispatchQueue.main.async { [weak view] in
                guard let view, !view.isFirstResponder, coordinator.parent.focused, !coordinator.parent.covered else { return }
                view.becomeFirstResponder()
                view.selectedRange = Markdown.clamp(session.selection, length: (view.text as NSString).length)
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

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: NottsEditor
        weak var view: EditorView?
        var imageKeys = Set<String>()
        private var overlays: [UIView] = []
        private var tasks: [NSRange] = []
        private var imageRanges: [(range: NSRange, image: UIImageView)] = []
        private var imageVersions: [String: ObjectIdentifier] = [:]
        private var rendering = false
        private let font = UIFont.systemFont(ofSize: 17)
        init(_ parent: NottsEditor) { self.parent = parent }

        func connectSession() {
            parent.session.current = { [weak self] in
                guard let self, let view = self.view else { return .init(text: "", selection: .init(location: 0, length: 0)) }
                return .init(text: view.text, selection: view.selectedRange)
            }
            parent.session.restore = { [weak self] snapshot in self?.replace(snapshot) }
            parent.session.insertText = { [weak self] value in self?.insert(value) }
        }
        func snapshot(_ view: UITextView) -> NottsEditingSession.Snapshot {
            .init(text: view.text, selection: view.selectedRange)
        }
        func replace(_ snapshot: NottsEditingSession.Snapshot) {
            guard let view else { return }
            view.text = snapshot.text
            view.selectedRange = Markdown.clamp(snapshot.selection, length: (snapshot.text as NSString).length)
            parent.session.selection = view.selectedRange
            render(view); parent.text = snapshot.text
        }
        func insert(_ value: String) {
            guard let view else { return }
            let range = Markdown.clamp(view.selectedRange, length: (view.text as NSString).length)
            let next = (view.text as NSString).replacingCharacters(in: range, with: value)
            parent.session.record(snapshot(view))
            replace(.init(text: next, selection: NSRange(location: range.location + (value as NSString).length, length: 0)))
        }
        func perform(_ action: MarkdownAction) {
            guard let view else { return }
            let edit = Markdown.apply(action, to: view.text, selection: view.selectedRange)
            guard edit.text != view.text else { return }
            parent.session.record(snapshot(view)); replace(.init(text: edit.text, selection: edit.selection))
            view.becomeFirstResponder()
        }
        func makeBar() -> UIToolbar {
            let toolbar = UIToolbar()
            toolbar.sizeToFit()
            let paste = UIBarButtonItem(image: UIImage(systemName: "doc.on.clipboard"), style: .plain, target: self, action: #selector(pasteTapped))
            paste.accessibilityLabel = "Paste"; paste.accessibilityIdentifier = "notts.editor.paste"
            func action(_ title: String, _ icon: String, _ value: MarkdownAction) -> UIAction {
                UIAction(title: title, image: UIImage(systemName: icon)) { [weak self] _ in self?.perform(value) }
            }
            let headings = UIMenu(title: "Heading", children: (1...6).map { level in
                UIAction(title: "Heading \(level)") { [weak self] _ in self?.perform(.heading(level)) }
            })
            let formatting = UIMenu(children: [action("Italic", "italic", .italic),
                action("Strikethrough", "strikethrough", .strike), action("Code", "chevron.left.forwardslash.chevron.right", .code),
                action("Quote", "text.quote", .quote), action("Link", "link", .link),
                action("Internal link", "link", .internalLink), action("Bulleted list", "list.bullet", .bullet),
                action("Numbered list", "list.number", .numbered)])
            func button(_ title: String, _ icon: String, _ value: MarkdownAction) -> UIBarButtonItem {
                let item = UIBarButtonItem(primaryAction: UIAction(image: UIImage(systemName: icon)) { [weak self] _ in self?.perform(value) })
                item.accessibilityLabel = title
                return item
            }
            let heading = UIBarButtonItem(image: UIImage(systemName: "number"), menu: headings)
            heading.accessibilityLabel = "Heading"
            let format = UIBarButtonItem(image: UIImage(systemName: "textformat"), menu: formatting)
            format.accessibilityLabel = "Format"; format.accessibilityIdentifier = "notts.editor.format"
            let attachment = UIMenu(children: [
                UIAction(title: "Scan Document", image: UIImage(systemName: "doc.viewfinder")) { [weak self] _ in self?.parent.onAttach(.scan) },
                UIAction(title: "Attach File", image: UIImage(systemName: "doc")) { [weak self] _ in self?.parent.onAttach(.file) },
                UIAction(title: "Photos", image: UIImage(systemName: "photo")) { [weak self] _ in self?.parent.onAttach(.photos) },
                UIAction(title: "Camera", image: UIImage(systemName: "camera")) { [weak self] _ in self?.parent.onAttach(.camera) }
            ])
            let paperclip = UIBarButtonItem(image: UIImage(systemName: "paperclip"), menu: attachment)
            paperclip.accessibilityLabel = "Attach"; paperclip.accessibilityIdentifier = "notts.editor.attach"
            let items = [paste, button("Checklist", "checklist", .checklist), heading, button("Bold", "bold", .bold), format, paperclip]
            toolbar.items = Array(items.map { [$0] }.joined(separator: [UIBarButtonItem(systemItem: .flexibleSpace)]))
            return toolbar
        }
        @objc func pasteTapped() { view?.paste(nil) }
        func textViewDidBeginEditing(_ textView: UITextView) { parent.focused = true }
        func textViewDidEndEditing(_ textView: UITextView) { parent.session.selection = textView.selectedRange; if !parent.covered { parent.focused = false } }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !rendering else { return }
            parent.session.selection = textView.selectedRange
        }
        func textViewDidChange(_ textView: UITextView) {
            parent.session.selection = textView.selectedRange
            parent.text = textView.text
            if textView.markedTextRange == nil { render(textView) }
        }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText value: String) -> Bool {
            if !parent.sourceMode, textView.markedTextRange == nil, value == "\n", range.length == 0,
               let edit = Markdown.continueList(textView.text, at: range.location) {
                parent.session.record(snapshot(textView)); replace(.init(text: edit.text, selection: edit.selection)); return false
            }
            parent.session.record(snapshot(textView))
            return true
        }
        func imagesChanged(_ images: [String: UIImage]) -> Bool {
            images.mapValues { ObjectIdentifier($0) } != imageVersions
        }
        func render(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            rendering = true
            defer { rendering = false }
            overlays.forEach { $0.removeFromSuperview() }; overlays.removeAll()
            tasks.removeAll(); imageRanges.removeAll()
            imageKeys = Set(parent.inlineImages.keys)
            imageVersions = parent.inlineImages.mapValues { ObjectIdentifier($0) }
            let text = textView.text ?? ""
            let source = text as NSString
            let full = NSRange(location: 0, length: source.length)
            let saved = Markdown.clamp(textView.selectedRange, length: source.length)
            let paragraph = NSMutableParagraphStyle(); paragraph.paragraphSpacing = 3.7
            let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph])
            func matches(_ pattern: String) -> [NSTextCheckingResult] {
                let regex = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
                return regex.matches(in: text, range: full)
            }
            if !parent.sourceMode {
                // Adds to the font already there, so bold inside a quote stays italic too.
                func add(_ traits: UIFontDescriptor.SymbolicTraits, _ range: NSRange) {
                    result.enumerateAttribute(.font, in: range) { value, part, _ in
                        let old = value as? UIFont ?? font
                        guard let descriptor = old.fontDescriptor.withSymbolicTraits(old.fontDescriptor.symbolicTraits.union(traits)) else { return }
                        result.addAttribute(.font, value: UIFont(descriptor: descriptor, size: old.pointSize), range: part)
                    }
                }
                func color(_ value: UIColor, _ range: NSRange) { result.addAttribute(.foregroundColor, value: value, range: range) }
                for span in Markdown.spans(text) {
                    switch span.style {
                    case .markup: color(.secondaryLabel, span.range)
                    case .heading: add(.traitBold, span.range); color(.systemOrange, span.range)
                    case .bold: add(.traitBold, span.range)
                    case .italic: add(.traitItalic, span.range)
                    case .strike:
                        result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.range)
                        color(.secondaryLabel, span.range)
                    case .link: color(.link, span.range)
                    case .code: result.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular), range: span.range)
                    case .shaded: result.addAttribute(.backgroundColor, value: UIColor.secondarySystemBackground, range: span.range)
                    case .task:
                        result.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: 20, weight: .bold), range: span.range)
                        color(.link, span.range)
                        tasks.append(span.range)
                    case .indent:
                        let style = NSMutableParagraphStyle(); style.setParagraphStyle(paragraph)
                        style.headIndent = (source.substring(with: span.range) as NSString).size(withAttributes: [.font: font]).width
                        result.addAttribute(.paragraphStyle, value: style, range: source.lineRange(for: span.range))
                    }
                }
                for pattern in ["!\\[\\[([^\\]\\n]+)\\]\\]", "!\\[[^\\]\\n]*\\]\\(([^)\\n]+)\\)"] {
                    for match in matches(pattern) {
                        let reference = source.substring(with: match.range(at: 1))
                        guard let image = parent.inlineImages[reference] else { continue }
                        let imageView = UIImageView(image: image)
                        imageView.contentMode = .scaleAspectFit; imageView.isUserInteractionEnabled = false
                        textView.addSubview(imageView); overlays.append(imageView); imageRanges.append((match.range, imageView))
                        let line = source.lineRange(for: match.range)
                        let imageParagraph = NSMutableParagraphStyle(); imageParagraph.paragraphSpacing = 148
                        result.addAttribute(.paragraphStyle, value: imageParagraph, range: line)
                    }
                }
            }
            // Restyle in place. Replacing the characters on every key press breaks autocorrect and dictation.
            let storage = textView.textStorage
            storage.beginEditing()
            result.enumerateAttributes(in: full) { attributes, range, _ in storage.setAttributes(attributes, range: range) }
            storage.endEditing()
            textView.selectedRange = saved
            textView.typingAttributes = [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
            layoutOverlays()
        }
        private func rect(_ range: NSRange, in view: UITextView) -> CGRect {
            let glyphs = view.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            return view.layoutManager.boundingRect(forGlyphRange: glyphs, in: view.textContainer)
                .offsetBy(dx: view.textContainerInset.left, dy: view.textContainerInset.top)
        }
        func layoutOverlays() {
            guard let view, !imageRanges.isEmpty else { return }
            view.layoutManager.ensureLayout(for: view.textContainer)
            for item in imageRanges {
                let bounds = rect(item.range, in: view)
                let width = max(0, view.bounds.width - view.textContainerInset.left - view.textContainerInset.right - 10)
                item.image.frame = CGRect(x: view.textContainerInset.left + 5, y: bounds.maxY + 4, width: width, height: 136)
            }
        }
        /// The checkbox under a touch. Touch areas of neighbouring lines overlap, so the nearest one wins.
        private func task(at point: CGPoint) -> NSRange? {
            guard let view else { return nil }
            return tasks.map { ($0, rect($0, in: view)) }
                .filter { $0.1.insetBy(dx: -4, dy: -10).contains(point) }
                .min { abs($0.1.midY - point.y) < abs($1.1.midY - point.y) }?.0
        }
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view, let box = task(at: gesture.location(in: view)),
                  let edit = Markdown.checklistEdit(view.text, at: box.location) else { return }
            let selection = view.selectedRange
            parent.session.record(snapshot(view))
            replace(.init(text: edit.text, selection: selection))
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            task(at: gestureRecognizer.location(in: view)) != nil
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }
}
#endif
