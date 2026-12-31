import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ZImager

final class ImageInfoTests: XCTestCase {
    func testStillSplitsDateGeneralExifAndTIFF() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-info-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeJPEG(to: url)
        try FileDateStamp.set(url, year: 1999, month: 3, day: 2)

        let report = ImageInfoFacts.read(url, video: false)
        XCTAssertEqual(report.date.first, url.lastPathComponent)
        XCTAssertTrue(report.date.contains("DateTimeOriginal 1999:03:02 12:00:00"))
        XCTAssertTrue(report.date.contains { $0.hasPrefix("File date 1999-03-02") })
        let bytes = try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertTrue(report.date.contains("File size \(String(format: "%.1f MB", Double(bytes) / 1_000_000))"))
        XCTAssertFalse(report.date.contains { $0.contains("PixelWidth") })

        XCTAssertTrue(report.general.contains("PixelWidth  8"))
        XCTAssertTrue(report.general.contains("PixelHeight  6"))
        XCTAssertFalse(report.general.contains { $0.contains("DateTimeOriginal") || $0.contains("TestMake") })

        XCTAssertTrue(report.exif.contains("DateTimeOriginal  1999:03:02 12:00:00"))
        XCTAssertTrue(report.exif.contains("LensModel  Test Lens"))
        XCTAssertFalse(report.exif.contains { $0.contains("TestMake") })

        XCTAssertTrue(report.tiff.contains("Make  TestMake"))
        XCTAssertTrue(report.tiff.contains("Model  TestModel"))
        XCTAssertTrue(report.tiff.contains("DateTime  1999:03:02 12:00:01"))
        XCTAssertFalse(report.tiff.contains { $0.contains("LensModel") })
    }

    func testAMissingFileSaysItCouldNotBeRead() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-info-missing-\(UUID().uuidString).jpg")
        let report = ImageInfoFacts.read(url, video: false)
        XCTAssertTrue(report.date.contains("The file could not be read from the library folder."))
        XCTAssertTrue(report.date.contains("No file size is stored."))
        XCTAssertTrue(report.general.isEmpty)
        XCTAssertTrue(report.exif.isEmpty)
        XCTAssertTrue(report.tiff.isEmpty)
    }

    private func writeJPEG(to url: URL) throws {
        let image = try XCTUnwrap(MacCheckpoint.image(width: 8, height: 6) { _, _ in 40 })
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        )
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: 1,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "1999:03:02 12:00:00",
                kCGImagePropertyExifLensModel: "Test Lens",
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "TestMake",
                kCGImagePropertyTIFFModel: "TestModel",
                kCGImagePropertyTIFFDateTime: "1999:03:02 12:00:01",
            ],
        ]
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
