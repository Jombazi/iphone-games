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
    @ObservedObject var session: NottsEditingSession
    let sourceMode: Bool
    let onPasteImage: (Data) -> Void
    let onOpenLibrary: () -> Void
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
        let swipe = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swiped(_:)))
        swipe.direction = .right; swipe.delegate = context.coordinator; swipe.cancelsTouchesInView = false
        view.addGestureRecognizer(swipe)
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
        if !focused && view.isFirstResponder { view.resignFirstResponder() }
        if focused && !view.isFirstResponder {
            DispatchQueue.main.async { [weak view] in
                guard let view, !view.isFirstResponder else { return }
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
        private var boxes: [(range: NSRange, image: UIImageView)] = []
        private var imageRanges: [(range: NSRange, image: UIImageView)] = []
        private var imageVersions: [String: ObjectIdentifier] = [:]
        private var rendering = false
        private var activeLine = NSNotFound
        private let font = UIFont.systemFont(ofSize: 17, weight: .semibold)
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
            let formatting = UIMenu(children: [headings,
                action("Bold", "bold", .bold), action("Italic", "italic", .italic),
                action("Strikethrough", "strikethrough", .strike), action("Code", "chevron.left.forwardslash.chevron.right", .code),
                action("Quote", "text.quote", .quote), action("Link", "link", .link),
                action("Internal link", "link", .internalLink), action("Bulleted list", "list.bullet", .bullet),
                action("Numbered list", "list.number", .numbered), action("Checklist", "checklist", .checklist)])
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
            toolbar.items = [paste, .init(systemItem: .flexibleSpace), format, .init(systemItem: .flexibleSpace), paperclip]
            return toolbar
        }
        @objc func pasteTapped() { view?.paste(nil) }
        @objc func swiped(_ recognizer: UISwipeGestureRecognizer) {
            guard recognizer.state == .ended, let view else { return }
            parent.session.selection = view.selectedRange
            parent.onOpenLibrary()
        }
        func textViewDidBeginEditing(_ textView: UITextView) { parent.focused = true }
        func textViewDidEndEditing(_ textView: UITextView) { parent.session.selection = textView.selectedRange; parent.focused = false }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !rendering else { return }
            parent.session.selection = textView.selectedRange
            let text = textView.text as NSString
            let position = min(text.length, textView.selectedRange.location)
            let line = text.lineRange(for: NSRange(location: position, length: 0)).location
            if !parent.sourceMode, textView.markedTextRange == nil, line != activeLine { render(textView) }
        }
        func textViewDidChange(_ textView: UITextView) {
            parent.session.selection = textView.selectedRange
            parent.text = textView.text
            if textView.markedTextRange == nil { render(textView) }
        }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText value: String) -> Bool {
            if !parent.sourceMode, textView.markedTextRange == nil, value.isEmpty, range.length == 1,
               let replacement = checklistBackspace(textView.text, range: range) {
                parent.session.record(snapshot(textView)); replace(replacement); return false
            }
            if !parent.sourceMode, textView.markedTextRange == nil, value == "\n", range.length == 0,
               let replacement = checklistReturn(textView.text, location: range.location) {
                parent.session.record(snapshot(textView)); replace(replacement); return false
            }
            parent.session.record(snapshot(textView))
            return true
        }
        private func checklistBackspace(_ text: String, range: NSRange) -> NottsEditingSession.Snapshot? {
            let s = text as NSString
            guard range.location < s.length else { return nil }
            let line = s.lineRange(for: NSRange(location: range.location, length: 0))
            let re = try! NSRegularExpression(pattern: "^[ \\t]*(?:[-*+] +)?\\[[ xX]\\] ?")
            if s.character(at: range.location) == 10, range.location + 1 < s.length {
                let nextLine = s.lineRange(for: NSRange(location: range.location + 1, length: 0))
                let next = s.substring(with: nextLine)
                if let match = re.firstMatch(in: next, range: NSRange(location: 0, length: (next as NSString).length)) {
                    let cut = NSRange(location: range.location, length: 1 + match.range.length)
                    return .init(text: s.replacingCharacters(in: cut, with: ""), selection: NSRange(location: cut.location, length: 0))
                }
            }
            let part = s.substring(with: line)
            guard let match = re.firstMatch(in: part, range: NSRange(location: 0, length: (part as NSString).length)) else { return nil }
            let marker = NSRange(location: line.location + match.range.location, length: match.range.length)
            guard range.location >= marker.location && range.location < NSMaxRange(marker) else { return nil }
            return .init(text: s.replacingCharacters(in: marker, with: ""), selection: NSRange(location: marker.location, length: 0))
        }
        private func checklistReturn(_ text: String, location: Int) -> NottsEditingSession.Snapshot? {
            let s = text as NSString
            let line = s.lineRange(for: NSRange(location: location, length: 0))
            let part = s.substring(with: line)
            let re = try! NSRegularExpression(pattern: "^[ \\t]*(?:[-*+] +)?\\[[ xX]\\] ?")
            guard let match = re.firstMatch(in: part, range: NSRange(location: 0, length: (part as NSString).length)), location >= line.location + match.range.length else { return nil }
            let rest = (part as NSString).substring(from: match.range.length).trimmingCharacters(in: .whitespacesAndNewlines)
            if rest.isEmpty {
                let marker = NSRange(location: line.location, length: match.range.length)
                return .init(text: s.replacingCharacters(in: marker, with: ""), selection: NSRange(location: line.location, length: 0))
            }
            let insertion = "\n- [ ] "
            return .init(text: s.replacingCharacters(in: NSRange(location: location, length: 0), with: insertion), selection: NSRange(location: location + (insertion as NSString).length, length: 0))
        }

        func imagesChanged(_ images: [String: UIImage]) -> Bool {
            images.mapValues { ObjectIdentifier($0) } != imageVersions
        }
        func render(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            rendering = true
            defer { rendering = false }
            overlays.forEach { $0.removeFromSuperview() }; overlays.removeAll()
            boxes.removeAll(); imageRanges.removeAll()
            imageKeys = Set(parent.inlineImages.keys)
            imageVersions = parent.inlineImages.mapValues { ObjectIdentifier($0) }
            let text = textView.text ?? ""
            let source = text as NSString
            let full = NSRange(location: 0, length: source.length)
            let saved = Markdown.clamp(textView.selectedRange, length: source.length)
            activeLine = source.lineRange(for: NSRange(location: saved.location, length: 0)).location
            let paragraph = NSMutableParagraphStyle(); paragraph.paragraphSpacing = 3.7
            let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph])
            func matches(_ pattern: String) -> [NSTextCheckingResult] {
                let regex = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
                return regex.matches(in: text, range: full)
            }
            if !parent.sourceMode {
                for match in matches("^(#{1,6})[ \\t]+[^\\r\\n]*") {
                    let level = match.range(at: 1).length
                    let size = max(18, 27 - CGFloat(level - 1) * 1.7)
                    result.addAttribute(.font, value: UIFont.systemFont(ofSize: size, weight: .bold), range: match.range)
                }
                for match in matches("\\*\\*([^*\\n]+)\\*\\*") {
                    result.addAttribute(.font, value: UIFont.boldSystemFont(ofSize: font.pointSize), range: match.range(at: 1))
                }
                for match in matches("(?<!\\*)\\*([^*\\n]+)\\*(?!\\*)|_([^_\\n]+)_") {
                    let range = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
                    result.addAttribute(.font, value: UIFont.italicSystemFont(ofSize: font.pointSize), range: range)
                }
                for match in matches("~~([^~\\n]+)~~") {
                    result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: match.range(at: 1))
                }
                for match in matches("`([^`\\n]+)`") {
                    result.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular), range: match.range(at: 1))
                    result.addAttribute(.backgroundColor, value: UIColor.secondarySystemBackground, range: match.range(at: 1))
                }
                for match in matches("!?\\[\\[([^\\]\\n]+)\\]\\]|!?\\[([^\\]\\n]+)\\]\\(([^)\\n]+)\\)") {
                    result.addAttribute(.foregroundColor, value: UIColor.link, range: match.range)
                }
                func conceal(_ range: NSRange) {
                    guard range.length > 0 else { return }
                    let line = source.lineRange(for: range)
                    guard line.location != activeLine,
                          saved.length == 0 || NSIntersectionRange(line, saved).length == 0 else { return }
                    result.addAttribute(.foregroundColor, value: UIColor.clear, range: range)
                    result.addAttribute(.font, value: UIFont.systemFont(ofSize: 1), range: range)
                }
                for match in matches("^(#{1,6}[ \\t]+)") { conceal(match.range(at: 1)) }
                for pattern in ["(\\*\\*)([^*\\n]+)(\\*\\*)", "(?<!\\*)(\\*)([^*\\n]+)(\\*)(?!\\*)", "(_)([^_\\n]+)(_)", "(~~)([^~\\n]+)(~~)", "(`)([^`\\n]+)(`)"] {
                    for match in matches(pattern) { conceal(match.range(at: 1)); conceal(match.range(at: 3)) }
                }
                for match in matches("(?<!!)\\[\\[([^\\]\\n]+)\\]\\]") {
                    conceal(NSRange(location: match.range.location, length: 2))
                    conceal(NSRange(location: NSMaxRange(match.range) - 2, length: 2))
                }
                for match in matches("(?<!!)\\[([^\\]\\n]+)\\]\\(([^)\\n]+)\\)") {
                    conceal(NSRange(location: match.range.location, length: 1))
                    let start = NSMaxRange(match.range(at: 1))
                    conceal(NSRange(location: start, length: NSMaxRange(match.range) - start))
                }
                for match in matches("^[ \\t]*(?:[-*+] +)?\\[([ xX])\\] ?") {
                    let checked = source.substring(with: match.range(at: 1)) != " "
                    let item = UIImageView(image: UIImage(systemName: checked ? "checkmark.square.fill" : "square"))
                    item.tintColor = checked ? UIColor.systemOrange : UIColor.label
                    item.contentMode = .scaleAspectFit; item.isUserInteractionEnabled = false
                    textView.addSubview(item); overlays.append(item); boxes.append((match.range, item))
                    result.addAttribute(.foregroundColor, value: UIColor.clear, range: match.range)
                    if checked {
                        let line = source.lineRange(for: match.range)
                        let start = NSMaxRange(match.range)
                        if NSMaxRange(line) > start {
                            result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: start, length: NSMaxRange(line) - start))
                        }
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
            textView.textStorage.setAttributedString(result)
            textView.selectedRange = saved
            textView.typingAttributes = [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
            layoutOverlays()
        }
        func layoutOverlays() {
            guard let view else { return }
            let manager = view.layoutManager, container = view.textContainer
            manager.ensureLayout(for: container)
            func rect(_ range: NSRange) -> CGRect {
                let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                return manager.boundingRect(forGlyphRange: glyphs, in: container)
                    .offsetBy(dx: view.textContainerInset.left, dy: view.textContainerInset.top)
            }
            for box in boxes {
                let bounds = rect(box.range)
                box.image.frame = CGRect(x: bounds.minX, y: bounds.midY - 9, width: 18, height: 18)
            }
            for item in imageRanges {
                let bounds = rect(item.range)
                let width = max(0, view.bounds.width - view.textContainerInset.left - view.textContainerInset.right - 10)
                item.image.frame = CGRect(x: view.textContainerInset.left + 5, y: bounds.maxY + 4, width: width, height: 136)
            }
        }
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view, !parent.sourceMode,
                  let box = boxes.first(where: { $0.image.frame.insetBy(dx: -12, dy: -10).contains(gesture.location(in: view)) }),
                  let edit = Markdown.checklistEdit(view.text, at: box.range.location) else { return }
            let selection = view.selectedRange
            parent.session.record(snapshot(view))
            replace(.init(text: edit.text, selection: selection))
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let view else { return false }
            if gestureRecognizer is UISwipeGestureRecognizer { return true }
            return boxes.contains { $0.image.frame.insetBy(dx: -12, dy: -10).contains(gestureRecognizer.location(in: view)) }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }
}
#endif
