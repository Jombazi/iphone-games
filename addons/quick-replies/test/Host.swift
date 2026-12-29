// Stand-in app for testing the add-on in the simulator. Only the names match the real app.
import Observation
import Security
import SwiftUI
import UIKit
import UniformTypeIdentifiers

let typed = "http://127.0.0.1:8765" // what the user enters; it only redirects
let base = "https://127.0.0.1:8766"
let usesBearer = ProcessInfo.processInfo.arguments.contains("-bearer")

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
                messages[messages.count - 1] += " word"
                itemsRevision += 1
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

extension UIViewController {
    /// The Files picker that SwiftUI is showing.
    var picker: UIDocumentPickerViewController? {
        if let found = self as? UIDocumentPickerViewController { return found }
        return (children + [presentedViewController].compactMap { $0 }).lazy.compactMap(\.picker).first
    }
}

struct ChatView: View {
    @State var session = ChatSession()
    @State var text = ""
    @State var keychain = ""
    @State var picking = false

    /// Reports whether the open picker asks for a copy, then with -deliver hands it a file as iOS does after Open.
    func checkPicker() async {
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(300))
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            guard let picker = windows.compactMap({ $0.rootViewController?.picker }).first else { continue }
            await session.post("/api/report", "mode \(picker.documentPickerMode == .import ? "copy" : "original")")
            guard ProcessInfo.processInfo.arguments.contains("-deliver") else { return }
            let file = URL.temporaryDirectory.appending(path: "delivered.txt")
            try? Data("hello".utf8).write(to: file)
            picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [file])
            return
        }
        await session.post("/api/report", "mode missing")
    }

    func submit() {
        guard !text.isEmpty else { return }
        let message = text
        text = ""
        session.send(message)
    }

    var body: some View {
        let slots = Slots(accessory: AnyView(ChatGoalComposerAccessory(session: session, onRequest: { _ in })))
        VStack(spacing: 8) {
            ScrollView {
                ForEach(Array(session.messages.enumerated()), id: \.offset) {
                    Text($1).frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
            HStack {
                Text(keychain).font(.caption)
                Button("Files") {
                    picking = true
                    Task { await checkPicker() }
                }
            }
            if session.isResponding { Text("answering").font(.caption) }
            slots.accessory
            HStack {
                Box(text: $text, submit: submit).frame(height: 40)
                Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .accessibilityLabel("Send")
            }
            .padding(8)
            .background(.quaternary, in: .rect(cornerRadius: 22))
            .padding(.horizontal, 12)
        }
        .preferredColorScheme(.dark)
        // The same picker as in the real app's message box.
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            Task {
                do {
                    let file = try result.get()[0]
                    let access = file.startAccessingSecurityScopedResource()
                    defer { if access { file.stopAccessingSecurityScopedResource() } }
                    let place = file.path.contains("/Documents/") ? "original" : "copy"
                    let text = try String(contentsOf: file, encoding: .utf8)
                    await session.post("/api/report", "picked \(place) \(file.lastPathComponent) \(text)")
                } catch {
                    await session.post("/api/report", "picker error \(error)")
                }
            }
        }
        .fileDialogDefaultDirectory(.documentsDirectory)
        .task {
            try? Data("hello".utf8).write(to: .documentsDirectory.appending(path: "sample.txt"))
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
