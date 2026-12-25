import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private var started = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let progress = UIActivityIndicatorView(style: .medium)
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.accessibilityLabel = "Importing Photo"
        view.addSubview(progress)
        NSLayoutConstraint.activate([
            progress.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            progress.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        progress.startAnimating()
        Task { @MainActor in
            do {
                let id = try await stagePhoto()
                openCutout(SharedPhoto.link(for: id))
            } catch {
                progress.stopAnimating()
                let alert = UIAlertController(title: "Cutout", message: "Couldn’t import this photo.", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .cancel) { [weak self] _ in
                    self?.extensionContext?.cancelRequest(withError: error)
                })
                present(alert, animated: true)
            }
        }
    }

    private func stagePhoto() async throws -> UUID {
        guard let inbox = SharedPhoto.inbox else { throw CocoaError(.fileWriteNoPermission) }
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { continue }
            let types = provider.registeredTypeIdentifiers.filter { UTType($0)?.conforms(to: .image) == true }
            let candidates = types.contains(UTType.image.identifier) ? types : types + [UTType.image.identifier]
            for type in candidates {
                let id: UUID? = await withCheckedContinuation { continuation in
                    provider.loadFileRepresentation(forTypeIdentifier: type) { file, _ in
                        // The provider's temporary file is only valid inside this callback.
                        continuation.resume(returning: file.flatMap { try? SharedPhoto.stage($0, in: inbox) })
                    }
                }
                if let id { return id }
            }
        }
        throw CocoaError(.fileReadUnknown)
    }

    private func openCutout(_ url: URL) {
        let context = extensionContext
        // Best-effort launch, as in LivePin. The photo is already staged for the next foreground launch.
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:]) { _ in context?.completeRequest(returningItems: nil) }
                return
            }
            responder = current.next
        }
        context?.completeRequest(returningItems: nil)
    }
}