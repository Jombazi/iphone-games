// Stand-in app for testing the add-on in the simulator. Only the names match the real app.
import Observation
import Security
import SwiftUI
import UIKit

let typed = "http://127.0.0.1:8765" // what the user enters; it only redirects
let base = "https://127.0.0.1:8766"
func mode(_ name: String) -> Bool { ProcessInfo.processInfo.arguments.contains(name) }
let usesBearer = mode("-bearer")

/// Keeps the sign-in cookie, like the real app's own session.
let signedIn = URLSession(configuration: .ephemeral)
/// Has no sign-in, like the real app's address and status checks.
let checks = URLSession(configuration: .ephemeral)

func signIn() async {
    _ = try? await checks.data(from: URL(string: typed + "/api/auth/providers")!)
    _ = try? await checks.data(from: URL(string: typed + "/api/sessions")!)
    var login = URLRequest(url: URL(string: base + "/auth/password-login")!)
    login.httpMethod = "POST"
    if !usesBearer { _ = try? await signedIn.data(for: login) }
    Task {
        while true {
            _ = try? await checks.data(from: URL(string: base + "/api/status")!)
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

@Observable final class HermesConnection {
    var activeURL: URL? = URL(string: base)
}

@Observable final class ChatSession {
    var storedSessionID: String? = "chat-1"
    var isResponding = false
    var submissionsInFlight = 0
    var itemsRevision = 0
    @ObservationIgnored var endedTurns = 0
    var connection = HermesConnection()
    var messages = ["Shall I go ahead?"]

    func post(_ path: String, _ text: String) async {
        var parts = URLComponents(string: base + path)!
        parts.queryItems = [URLQueryItem(name: "text", value: text)]
        var request = URLRequest(url: parts.url!)
        request.httpMethod = "POST"
        if usesBearer { request.setValue("Bearer test", forHTTPHeaderField: "Authorization") }
        _ = try? await signedIn.data(for: request)
    }

    func send(_ text: String) {
        messages.append(text)
        isResponding = true
        Task { @MainActor in
            await post("/api/sent", text)
            messages.append("Reply to: \(text)")
            for _ in 0..<80 { // a long streamed answer
                try? await Task.sleep(for: .milliseconds(100))
                withAnimation(mode("-animated") ? .smooth(duration: 0.6) : nil) {
                    messages[messages.count - 1] += " word"
                    itemsRevision += 1
                }
            }
            endedTurns += 1
            isResponding = false
        }
    }
}

struct ChatGoalComposerAccessory: View {
    let session: ChatSession
    let onRequest: (Int) -> Void
    var body: some View { EmptyView() }
}

@objc(_TtC18HermesMobileChatUI22ChatImagePasteTextView) final class PasteTextView: UITextView {
    var onHardwareSubmit: (() -> Void)?
    @objc func submitFromKeyboard() { onHardwareSubmit?() }
}

struct Box: UIViewRepresentable {
    @Binding var text: String
    let submit: () -> Void

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: Box
        init(_ parent: Box) { self.parent = parent }
        func textViewDidChange(_ view: UITextView) { parent.text = view.text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PasteTextView {
        let view = PasteTextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.accessibilityIdentifier = "box"
        return view
    }
    func updateUIView(_ view: PasteTextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.text = text }
        view.onHardwareSubmit = ProcessInfo.processInfo.arguments.contains("-noKeyboardSend") ? nil : submit
    }
}

struct Slots { var accessory: AnyView? }

/// Like the real app's shared message box: drawn by a separate host from a stored copy of the slots.
struct Hosted<Content: View>: UIViewControllerRepresentable {
    let content: Content
    func makeUIViewController(context: Context) -> UIHostingController<Content> {
        let host = UIHostingController(rootView: content)
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        return host
    }
    func updateUIViewController(_ host: UIHostingController<Content>, context: Context) { host.rootView = content }
}

struct ChatView: View {
    @State var session = ChatSession()
    @State var text = ""
    @State var keychain = ""
    @State var submitting = false

    func submit() {
        guard !text.isEmpty, !submitting else { return }
        let message = text
        if mode("-slow") { // still reconnecting: takes the message, sends it seconds later
            submitting = true
            Task {
                try? await Task.sleep(for: .seconds(6))
                text = ""
                submitting = false
                session.send(message)
            }
            return
        }
        withAnimation(mode("-animated") ? .smooth(duration: 0.6) : nil) {
            text = ""
            session.send(message)
        }
    }

    @ViewBuilder func composer(_ slots: Slots) -> some View {
        let stack = VStack(spacing: 8) {
            slots.accessory
            HStack {
                Box(text: $text, submit: submit).frame(height: 40)
                Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .accessibilityLabel("Send")
                    .foregroundStyle(.gray) // only the replies row is blue, so the tests can look for it
            }
            .padding(8)
            .background(.quaternary, in: .rect(cornerRadius: 22))
            .padding(.horizontal, 12)
        }
        if mode("-animated") {
            GlassEffectContainer { stack }.animation(.smooth(duration: 0.6), value: session.itemsRevision)
        } else {
            stack
        }
    }

    var body: some View {
        let slots = Slots(accessory: AnyView(ChatGoalComposerAccessory(session: session, onRequest: { _ in })))
        VStack(spacing: 8) {
            ScrollView {
                ForEach(Array(session.messages.enumerated()), id: \.offset) {
                    Text($1).frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
            Text(keychain).font(.caption)
            if session.isResponding { Text("answering").font(.caption) }
            if mode("-hosted") { Hosted(content: composer(slots)).fixedSize(horizontal: false, vertical: true) } else { composer(slots) }
        }
        .preferredColorScheme(.dark)
        .task {
            await signIn()
            let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "test", kSecAttrAccount: "test",
                                         kSecAttrAccessGroup: "OTHERTEAM.other.app"]
            SecItemDelete(item as CFDictionary)
            var new = item
            new[kSecValueData] = Data("saved".utf8)
            let added = SecItemAdd(new as CFDictionary, nil)
            var query = item
            query[kSecReturnData] = true
            var result: CFTypeRef?
            let read = SecItemCopyMatching(query as CFDictionary, &result)
            keychain = "keychain \(added) \(read) \((result as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "-")"
            await session.post("/api/report", keychain)
            let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.other.app")
            await session.post("/api/report", "folder \(folder == nil ? "missing" : "ok")")
        }
    }
}

@main struct HostApp: App {
    var body: some Scene { WindowGroup { ChatView() } }
}
