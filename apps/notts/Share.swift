import UIKit
import UniformTypeIdentifiers

/// Share sheet → "Notts": saves the shared text, link or picture as a note and opens it. It does not pin.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { @MainActor in
            let (text, imageData) = await shared()
            let image: String? = imageData.flatMap { data in
                guard PinImage.thumbnail(data) != nil else { return nil }
                let name = UUID().uuidString + ".jpg"
                guard let file = PinImage.url(name), (try? data.write(to: file, options: .atomic)) != nil else { return nil }
                return name
            }
            if !text.isEmpty || image != nil, let url = ShareViewController.noteURL(text, image: image) { openApp(url) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    static func noteURL(_ text: String, image: String?) -> URL? {
        var parts = URLComponents()
        parts.scheme = Pin.scheme
        parts.host = "save"
        parts.queryItems = [URLQueryItem(name: "text", value: text)]
        if let image { parts.queryItems?.append(URLQueryItem(name: "image", value: image)) }
        return parts.url
    }

    /// Text first; a shared link is added below it (Safari shares a link plus the page title).
    func shared() async -> (text: String, image: Data?) {
        var texts: [String] = []
        var links: [String] = []
        var image: Data?
        for item in extensionContext?.inputItems as? [NSExtensionItem] ?? [] {
            for provider in item.attachments ?? [] {
                if image == nil, provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                   let value = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier) {
                    if let url = value as? URL { image = try? Data(contentsOf: url) }
                    else if let data = value as? Data { image = data }
                    else if let picture = value as? UIImage { image = picture.jpegData(compressionQuality: 0.9) }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let value = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier),
                   let url = value as? URL ?? (value as? Data).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }),
                   !url.isFileURL {
                    links.append(url.absoluteString)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let value = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) {
                    if let string = value as? String { texts.append(string) }
                    else if let data = value as? Data, let string = String(data: data, encoding: .utf8) { texts.append(string) }
                }
            }
            if texts.isEmpty, let content = item.attributedContentText?.string, !content.isEmpty { texts.append(content) }
        }
        let text = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let link = links.filter { !text.contains($0) }.joined(separator: "\n")
        return ([text, link].filter { !$0.isEmpty }.joined(separator: "\n"), image)
    }

    /// Extensions can't open apps directly; the responder chain reaches the host UIApplication.
    func openApp(_ url: URL) {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
    }
}
