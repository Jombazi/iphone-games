#if os(iOS)
import SwiftUI
import UIKit
import VisionKit
import Photos
import PhotosUI
import UniformTypeIdentifiers
import QuickLook
import ImageIO

struct NottsAttachment {
    let name: String
    let data: Data
    let isImage: Bool
}

enum NottsAttachmentAction: String, Identifiable {
    case scan, file, photos, camera
    var id: String { rawValue }
}

private enum NottsAttachmentError: LocalizedError {
    case unavailable, emptyScan, invalidImage, invalidPreview
    var errorDescription: String? {
        switch self {
        case .unavailable: return "This option is unavailable on this device."
        case .emptyScan: return "The scan contains no pages."
        case .invalidImage: return "The image could not be read."
        case .invalidPreview: return "The file could not be previewed."
        }
    }
}

enum NottsAttachmentImport {
    static func readFile(_ url: URL) throws -> NottsAttachment {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            result = Result { try Data(contentsOf: source) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        let data = try result.get()
        return NottsAttachment(name: url.lastPathComponent, data: data, isImage: UIImage(data: data) != nil)
    }

    static func photo(data: Data, suggestedName: String?, typeIdentifier: String) -> NottsAttachment {
        let type = UTType(typeIdentifier)
        var name = URL(fileURLWithPath: suggestedName ?? "photo-\(UUID().uuidString)").lastPathComponent
        if name.isEmpty || name == "." || name == "/" { name = "photo-\(UUID().uuidString)" }
        if (name as NSString).pathExtension.isEmpty, let ext = type?.preferredFilenameExtension {
            name += ".\(ext)"
        }
        return NottsAttachment(name: name, data: data, isImage: true)
    }

    private static func scanPageSize(_ image: UIImage) -> CGSize {
        guard let pixels = image.cgImage else { return image.size }
        let width = CGFloat(pixels.width) / image.scale
        let height = CGFloat(pixels.height) / image.scale
        switch image.imageOrientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            return CGSize(width: height, height: width)
        default:
            return CGSize(width: width, height: height)
        }
    }

    static func scanPDF(_ pages: [UIImage]) throws -> NottsAttachment {
        guard let first = pages.first else { throw NottsAttachmentError.emptyScan }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: scanPageSize(first)))
        let data = renderer.pdfData { context in
            for page in pages {
                let bounds = CGRect(origin: .zero, size: scanPageSize(page))
                context.beginPage(withBounds: bounds, pageInfo: [:])
                page.draw(in: bounds)
            }
        }
        return NottsAttachment(name: "scan-\(UUID().uuidString).pdf", data: data, isImage: false)
    }

    static func cameraPhoto(_ image: UIImage) throws -> NottsAttachment {
        guard let data = image.jpegData(compressionQuality: 0.95) else { throw NottsAttachmentError.invalidImage }
        return NottsAttachment(name: "photo-\(UUID().uuidString).jpg", data: data, isImage: true)
    }
}

enum NottsPicture {
    /// A whole camera photo takes about 50 MB in memory; the editor needs no more than the screen shows.
    static func load(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { thumbnail(data, pixels: 1400).map { UIImage(cgImage: $0) } }.value
    }
    private static func thumbnail(_ data: Data, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
    /// A smaller JPEG of a photo with a side over `pixels`. Nil keeps the original, and so does anything that isn't a photo.
    static func resized(_ item: NottsAttachment, to pixels: Int?) -> NottsAttachment {
        guard let pixels, item.isImage, let source = CGImageSourceCreateWithData(item.data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int, max(width, height) > pixels,
              let small = thumbnail(item.data, pixels: pixels), let data = UIImage(cgImage: small).jpegData(compressionQuality: 0.85) else { return item }
        return NottsAttachment(name: (item.name as NSString).deletingPathExtension + ".jpg", data: data, isImage: true)
    }
}

struct NottsAttachmentSheet: View {
    let action: NottsAttachmentAction
    let completion: (Result<[NottsAttachment], Error>) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AttachmentPicker(action: action) { result in
            dismiss()
            if let result { completion(result) }
        }.ignoresSafeArea()
    }
}

struct AttachmentPicker: UIViewControllerRepresentable {
    let action: NottsAttachmentAction
    let finished: (Result<[NottsAttachment], Error>?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }
    func makeUIViewController(context: Context) -> UIViewController {
        switch action {
        case .scan:
            guard VNDocumentCameraViewController.isSupported else { return unavailable(context) }
            let controller = VNDocumentCameraViewController()
            controller.delegate = context.coordinator
            return controller
        case .file:
            let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
            controller.allowsMultipleSelection = true
            controller.delegate = context.coordinator
            return controller
        case .photos:
            var config = PHPickerConfiguration(photoLibrary: .shared())
            config.filter = .images
            config.selectionLimit = 0
            config.preferredAssetRepresentationMode = .current
            let controller = PHPickerViewController(configuration: config)
            controller.delegate = context.coordinator
            return controller
        case .camera:
            guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return unavailable(context) }
            let controller = UIImagePickerController()
            controller.sourceType = .camera
            controller.mediaTypes = [UTType.image.identifier]
            controller.delegate = context.coordinator
            return controller
        }
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
    private func unavailable(_ context: Context) -> UIViewController {
        DispatchQueue.main.async { context.coordinator.finish(.failure(NottsAttachmentError.unavailable)) }
        return UIViewController()
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate, VNDocumentCameraViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let finished: (Result<[NottsAttachment], Error>?) -> Void
        private var didFinish = false
        init(finished: @escaping (Result<[NottsAttachment], Error>?) -> Void) { self.finished = finished }
        func finish(_ result: Result<[NottsAttachment], Error>?) {
            guard !didFinish else { return }
            didFinish = true
            finished(result)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !urls.isEmpty else { finish(nil); return }
            DispatchQueue.global(qos: .userInitiated).async {
                // asCopy gives these URLs temporary picker-owned copies, not originals.
                let result = Result { try urls.map(NottsAttachmentImport.readFile) }
                for url in urls { try? FileManager.default.removeItem(at: url) }
                DispatchQueue.main.async { self.finish(result) }
            }
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { finish(nil) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { finish(.failure(error)) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let pages = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            finish(Result { [try NottsAttachmentImport.scanPDF(pages)] })
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard let image = info[.originalImage] as? UIImage else { finish(.failure(NottsAttachmentError.invalidImage)); return }
            finish(Result { [try NottsAttachmentImport.cameraPhoto(image)] })
        }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !results.isEmpty else { finish(nil); return }
            let group = DispatchGroup()
            let lock = NSLock()
            var loaded = [Result<NottsAttachment, Error>?](repeating: nil, count: results.count)
            for (index, item) in results.enumerated() {
                let provider = item.itemProvider
                let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    let result: Result<NottsAttachment, Error> = Result {
                        if let error { throw error }
                        guard let url else { throw NottsAttachmentError.invalidImage }
                        let data = try Data(contentsOf: url)
                        guard UIImage(data: data) != nil else { throw NottsAttachmentError.invalidImage }
                        return NottsAttachmentImport.photo(data: data, suggestedName: provider.suggestedName ?? url.lastPathComponent, typeIdentifier: type)
                    }
                    lock.lock(); loaded[index] = result; lock.unlock()
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                self.finish(Result { try loaded.map { try $0!.get() } })
            }
        }
    }
}

struct NottsFilePreview: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var temporaryDirectory: URL?
    @State private var previewURL: URL?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let previewURL { QuickLookFile(url: previewURL).ignoresSafeArea(edges: .bottom) }
                else if let error { Text(error) }
                else { Color.clear }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let previewURL {
                        ShareLink(item: previewURL) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share")
                    }
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear {
            guard previewURL == nil, error == nil else { return }
            do {
                guard url.isFileURL else { throw NottsAttachmentError.invalidPreview }
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("notts-preview-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                temporaryDirectory = directory
                let copy = directory.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: copy)
                previewURL = copy
            } catch { self.error = error.localizedDescription }
        }
        .onDisappear {
            if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
            temporaryDirectory = nil
            previewURL = nil
        }
    }
}

private struct QuickLookFile: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        if context.coordinator.url != url { context.coordinator.url = url; controller.reloadData() }
    }
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
#endif
