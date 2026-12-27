#if os(iOS)
import XCTest
import UIKit
import CoreGraphics
import UniformTypeIdentifiers

final class AttachmentTests: XCTestCase {
    func testImportedFileKeepsNameAndExactBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("مثال.txt")
        let bytes = Data([0, 255, 17, 10])
        try bytes.write(to: url)
        let attachment = try NottsAttachmentImport.readFile(url)
        XCTAssertEqual(attachment.name, "مثال.txt")
        XCTAssertEqual(attachment.data, bytes)
        XCTAssertFalse(attachment.isImage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testSyntheticFilePickerReturnsBytesAndRemovesItsCopy() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let copy = directory.appendingPathComponent("fixture.bin")
        let bytes = Data([1, 0, 255])
        try bytes.write(to: copy)
        let done = expectation(description: "file picker")
        let coordinator = AttachmentPicker.Coordinator { result in
            do {
                let attachments = try XCTUnwrap(result).get()
                XCTAssertEqual(attachments.first?.data, bytes)
                XCTAssertEqual(attachments.first?.name, "fixture.bin")
                XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
            } catch { XCTFail("\(error)") }
            done.fulfill()
        }
        coordinator.documentPicker(UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true), didPickDocumentsAt: [copy])
        wait(for: [done], timeout: 5)
    }

    func testSyntheticCameraPickerProducesJPEG() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 8)).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
        }
        var value: Result<[NottsAttachment], Error>?
        let coordinator = AttachmentPicker.Coordinator { value = $0 }
        coordinator.imagePickerController(UIImagePickerController(), didFinishPickingMediaWithInfo: [.originalImage: image])
        let attachment = try XCTUnwrap(try XCTUnwrap(value).get().first)
        XCTAssertTrue(attachment.name.hasSuffix(".jpg"))
        XCTAssertTrue(attachment.isImage)
        XCTAssertNotNil(UIImage(data: attachment.data))
    }

    func testPhotoRepresentationPreservesBytesAndImageType() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 8)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 12, height: 8))
        }
        let bytes = try XCTUnwrap(image.pngData())
        let attachment = NottsAttachmentImport.photo(data: bytes, suggestedName: "holiday", typeIdentifier: "public.png")
        XCTAssertEqual(attachment.name, "holiday.png")
        XCTAssertEqual(attachment.data, bytes)
        XCTAssertTrue(attachment.isImage)
    }

    func testSmallerPhotosKeepTheirShapeAndOtherFilesStayAsTheyAre() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 1500), format: format).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 3000, height: 1500))
        }
        let original = NottsAttachment(name: "holiday.png", data: try XCTUnwrap(image.pngData()), isImage: true)
        let small = NottsPicture.resized(original, to: 1000), result = try XCTUnwrap(UIImage(data: small.data))
        XCTAssertEqual(small.name, "holiday.jpg")
        XCTAssertEqual(result.size, CGSize(width: 1000, height: 500))
        XCTAssertEqual(NottsPicture.resized(original, to: nil).data, original.data)
        XCTAssertEqual(NottsPicture.resized(original, to: 4000).data, original.data)
        let file = NottsAttachment(name: "a.pdf", data: Data([1, 2]), isImage: false)
        XCTAssertEqual(NottsPicture.resized(file, to: 1000).data, file.data)
    }

    func testScanPDFHasEveryPageAndStableOrientedPageSizes() throws {
        func image(_ size: CGSize, _ color: UIColor) -> UIImage {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            return UIGraphicsImageRenderer(size: size, format: format).image { context in
                color.setFill(); context.fill(CGRect(origin: .zero, size: size))
            }
        }
        let first = image(CGSize(width: 240, height: 320), .red)
        let second = image(CGSize(width: 360, height: 180), .blue)
        let rotated = UIImage(cgImage: try XCTUnwrap(first.cgImage), scale: 1, orientation: .right)
        let attachment = try NottsAttachmentImport.scanPDF([first, second, rotated])
        XCTAssertTrue(attachment.name.hasSuffix(".pdf"))
        XCTAssertFalse(attachment.isImage)
        let provider = try XCTUnwrap(CGDataProvider(data: attachment.data as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(document.numberOfPages, 3)
        XCTAssertEqual(try XCTUnwrap(document.page(at: 1)).getBoxRect(.mediaBox).size, first.size)
        XCTAssertEqual(try XCTUnwrap(document.page(at: 2)).getBoxRect(.mediaBox).size, second.size)
        XCTAssertEqual(try XCTUnwrap(document.page(at: 3)).getBoxRect(.mediaBox).size, CGSize(width: 320, height: 240))
        XCTAssertThrowsError(try NottsAttachmentImport.scanPDF([]))
    }
}
#endif
