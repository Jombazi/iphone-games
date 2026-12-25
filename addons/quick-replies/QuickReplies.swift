// Three likely next messages in a row above the message box.
// Tap sends. Hold adds the text to the message box to edit.
import SwiftUI
import UIKit
import ObjectiveC

// MARK: Hook

/// The view the app always places above its message box.
private let accessoryType: Any.Type? = _typeByName("12HermesMobile25ChatGoalComposerAccessoryV")

/// Stands in for the app's calls to `AnyView.init(_:)` (see patch_ipa.py).
/// Every view passes through unchanged except the one above the message box.
@_silgen_name("hqr_anyview")
public func hqrAnyView<V: View>(_ view: __owned V) -> AnyView {
    guard let accessoryType, accessoryType == V.self,
          let session = Mirror(reflecting: view).children.first(where: { $0.label == "session" })?.value
    else { return AnyView(view) }
    let object = session as AnyObject
    return AnyView(VStack(spacing: 0) {
        view
        RepliesRow(session: object).id(ObjectIdentifier(object))
    })
}

// MARK: Reading the open chat

/// Reads stored properties of one of the app's objects by name.
private struct Fields {
    let object: AnyObject

    func read<T>(_ name: String, as type: T.Type) -> T? {
        guard let variable = class_getInstanceVariable(Swift.type(of: object), name) else { return nil }
        let start = UnsafeRawPointer(Unmanaged.passUnretained(object).toOpaque())
        return start.advanced(by: ivar_getOffset(variable)).load(as: T.self)
    }
}

private struct ChatState: Equatable {
    var id: String?
    var busy: Bool
    var ended: Int
    var revision: Int

    init(_ session: AnyObject) {
        let fields = Fields(object: session)
        id = fields.read("_storedSessionID", as: String?.self) ?? nil
        busy = (fields.read("_isResponding", as: Bool.self) ?? false)
            || (fields.read("_submissionsInFlight", as: Int.self) ?? 0) > 0
        ended = fields.read("endedTurns", as: Int.self) ?? 0
        revision = fields.read("_itemsRevision", as: Int.self) ?? 0
    }
}

private func serverHost(_ session: AnyObject) -> String? {
    guard let connection = Fields(object: session).read("_connection", as: AnyObject.self) else { return nil }
    return (Fields(object: connection).read("_activeURL", as: URL?.self) ?? nil)?.host()
}

// MARK: Server

private struct Answer: Decodable {
    var state: String
    var replies: [String]
    var turn_at: Int?
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

@MainActor private func call(_ path: String, _ method: String, chat: String, host: String?) async throws -> Answer? {
    guard let server = HQRServerForHost(host),
          var parts = URLComponents(string: server.base + "/api/plugins/quick-replies/" + path) else { return nil }
    parts.queryItems = [URLQueryItem(name: "session_id", value: chat)]
    guard let url = parts.url else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 60)
    request.httpMethod = method
    for (name, value) in server.headers { request.setValue(value, forHTTPHeaderField: name) }
    let session = URLSession(configuration: server.configuration ?? .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: request)
    switch (response as? HTTPURLResponse)?.statusCode {
    case 200: return path == "dismiss" ? nil : try JSONDecoder().decode(Answer.self, from: data)
    case 401, 403:
        HQRForgetServer(server)
        return nil
    default: return nil
    }
}

// MARK: Model

@MainActor private final class RepliesModel: ObservableObject {
    @Published var replies: [String] = []

    private let session: AnyObject
    private var last: ChatState?
    private var latestTurn: Int?
    private var priorTurn: Int?
    private var awaitingSave = false
    private var handledTurn: Int?
    private var watching: Task<Void, Never>?
    private var loading: Task<Void, Never>?

    init(session: AnyObject) {
        self.session = session
        watching = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.check()
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
    }

    deinit {
        watching?.cancel()
        loading?.cancel()
    }

    private func check() {
        let now = ChatState(session)
        guard now != last else { return }
        let before = last
        last = now
        if now.id != before?.id, before?.id != nil {
            latestTurn = nil
            priorTurn = nil
            awaitingSave = false
            show([])
        }
        if now.busy {
            if before?.busy != true {
                priorTurn = latestTurn
                awaitingSave = true
            }
            loading?.cancel()
            show([])
            return
        }
        guard let id = now.id else { return }
        let settled = before != nil && before?.busy == false && before?.id == now.id && before?.ended == now.ended
        loading?.cancel()
        loading = Task { [weak self] in
            // Only the visible messages moved: wait until they stop moving.
            if settled { try? await Task.sleep(for: .milliseconds(800)) }
            guard !Task.isCancelled else { return }
            await self?.load(id)
        }
    }

    private func show(_ list: [String]) {
        guard list != replies else { return }
        // Never animated: a fade-out could be left on screen while the app streams its answer.
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { replies = list }
    }

    private func ask(_ path: String, _ method: String, _ id: String) async -> Answer? {
        // Right after launch the app may not have signed in yet.
        for delay in [0.5, 1, 2, 4, 8, 15] {
            if Task.isCancelled { return nil }
            if let answer = try? await call(path, method, chat: id, host: serverHost(session)) { return answer }
            try? await Task.sleep(for: .seconds(delay))
        }
        return nil
    }

    private func load(_ id: String) async {
        guard var answer = await ask("replies", "GET", id) else { return }
        if awaitingSave {
            for delay in [0.1, 0.25, 0.5, 1, 2, 4] {
                if Task.isCancelled { return }
                if let turn = answer.turn_at, turn != priorTurn { break }
                try? await Task.sleep(for: .seconds(delay))
                guard let next = await ask("replies", "GET", id) else { return }
                answer = next
            }
            guard let turn = answer.turn_at, turn != priorTurn else { return }
        }
        if Task.isCancelled { return }
        awaitingSave = false
        latestTurn = answer.turn_at
        if answer.state == "context" {
            guard let made = await ask("generate", "POST", id) else { return }
            answer = made
        }
        for delay in [0.5, 1, 2, 3, 6, 12, 25] where answer.state == "generating" {
            try? await Task.sleep(for: .seconds(delay))
            if Task.isCancelled { return }
            guard let next = await ask("replies", "GET", id) else { return }
            answer = next
        }
        if Task.isCancelled { return }
        latestTurn = answer.turn_at
        show(answer.state == "ready" && answer.turn_at != handledTurn ? Array(answer.replies.prefix(3)) : [])
    }

    func send(_ text: String) {
        guard !replies.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let turn = latestTurn, id = last?.id, shown = replies
        handledTurn = turn
        show([])
        Task {
            let sent = await Composer.send(text) { [session, last] in
                let now = ChatState(session)
                return now.busy || now.ended != last?.ended
            }
            guard sent else {
                handledTurn = nil
                let now = ChatState(session)
                if now.id == id, !now.busy, latestTurn == turn { show(shown) }
                return
            }
            if let id { _ = try? await call("dismiss", "POST", chat: id, host: serverHost(session)) }
        }
    }

    func edit(_ text: String) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guard let box = Composer.box() else { return }
        let draft = box.text ?? ""
        Composer.fill(box, draft.isEmpty || draft.hasSuffix("\n") ? draft + text : draft + "\n" + text)
        box.becomeFirstResponder()
    }
}

// MARK: The app's own message box

@MainActor private enum Composer {
    private static func all<T>(in view: UIView, _ pick: (UIView) -> T?) -> [T] {
        (pick(view).map { [$0] } ?? []) + view.subviews.flatMap { all(in: $0, pick) }
    }

    private static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
    }

    static func box() -> UITextView? {
        let boxes = windows.flatMap { window in
            all(in: window) { view -> UITextView? in
                guard NSStringFromClass(type(of: view)).contains("ChatImagePasteTextView") else { return nil }
                return view as? UITextView
            }
        }
        return boxes.first(where: \.isFirstResponder)
            ?? boxes.last { box in box.window.map { $0.bounds.intersects(box.convert(box.bounds, to: $0)) } ?? false }
            ?? boxes.last
    }

    static func fill(_ box: UITextView, _ text: String) {
        box.selectedRange = NSRange(location: 0, length: (box.text as NSString).length)
        if text.isEmpty { box.deleteBackward() } else { box.insertText(text) }
        if box.text != text { box.text = text }
        box.delegate?.textViewDidChange?(box)
    }

    /// Sends through the app's own message box. If the app does not take it, the text stays in the box.
    static func send(_ text: String, accepted: () -> Bool) async -> Bool {
        guard let box = box() else { return false }
        let draft = box.text ?? ""
        fill(box, text)
        let submit = NSSelectorFromString("submitFromKeyboard")
        let presses: [@MainActor () -> Void] = [
            { if box.responds(to: submit) { _ = box.perform(submit) } },
            { pressSend() },
        ]
        for press in presses {
            try? await Task.sleep(for: .milliseconds(150))
            press()
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(100))
                if accepted() || (box.text ?? "").isEmpty {
                    if !draft.isEmpty { fill(Composer.box() ?? box, draft) }
                    return true
                }
            }
        }
        if !draft.isEmpty { fill(box, draft + "\n" + text) }
        box.becomeFirstResponder()
        return false
    }

    /// The on-screen Send button, found the way VoiceOver finds it.
    private static func pressSend() {
        for window in windows {
            for view in all(in: window, { $0 }) {
                for case let element as NSObject in view.accessibilityElements ?? [] {
                    guard let label = element.accessibilityLabel?.lowercased(),
                          label == "send" || label == "send message" else { continue }
                    if element.accessibilityActivate() { return }
                }
            }
        }
    }
}

// MARK: Row

private struct RepliesRow: View {
    @StateObject private var model: RepliesModel

    init(session: AnyObject) {
        _model = StateObject(wrappedValue: RepliesModel(session: session))
    }

    var body: some View {
        // The empty frame keeps the row alive while there is nothing to show.
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if !model.replies.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(model.replies.enumerated()), id: \.offset) { index, text in
                            Chip(text: text, best: index == 0, send: { model.send(text) }, edit: { model.edit(text) })
                        }
                    }
                    .fixedSize()
                }
                .contentMargins(.horizontal, 12, for: .scrollContent)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollClipDisabled()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
                .id(model.replies)
                .transition(.identity)
            }
        }
    }
}

/// As wide as its text, up to a limit; longer text continues on the next line.
private struct CappedWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let width = min(text.sizeThatFits(.unspecified).width.rounded(.up), limit)
        return CGSize(width: width, height: text.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private struct Chip: View {
    let text: String
    let best: Bool
    let send: () -> Void
    let edit: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        CappedWidth(limit: 280) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(best ? .primary : .secondary)
                .multilineTextAlignment(.leading)
        }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minWidth: 44, minHeight: 44, maxHeight: .infinity)
            .background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(best ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: 1))
            .contentShape(shape)
            // In this order a swipe that starts on a reply still scrolls the row.
            .onTapGesture(perform: send)
            .onLongPressGesture(minimumDuration: 0.45, perform: edit)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, send)
            .accessibilityAction(named: "Edit", edit)
    }
}
