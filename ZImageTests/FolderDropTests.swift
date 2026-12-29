import XCTest
@testable import ZImager

final class FolderDropTests: XCTestCase {
    func testAcceptedFilesArePhotosRawAndPDF() {
        XCTAssertTrue(FolderDrop.accepts("Day.pdf"))
        XCTAssertTrue(FolderDrop.accepts("Day.PDF"))
        XCTAssertTrue(FolderDrop.accepts("scan.tiff"))
        XCTAssertTrue(FolderDrop.accepts("frame.heic"))
        XCTAssertTrue(FolderDrop.accepts("camera.DNG"))
        XCTAssertTrue(FolderDrop.accepts("sensor.x3f"))
        XCTAssertTrue(FolderDrop.accepts("Layer.psd"))
        XCTAssertTrue(FolderDrop.accepts("scan.PICT"))
        XCTAssertFalse(FolderDrop.accepts("notes.txt"))
        XCTAssertFalse(FolderDrop.accepts("clip.mp4"))
        XCTAssertFalse(FolderDrop.accepts("cache.lzc"))
        XCTAssertFalse(FolderDrop.accepts("photo.jpg.txt"))
        XCTAssertFalse(FolderDrop.accepts("README"))
    }

    func testCopyLandsInTheOpenFolderAndKeepsAFreeName() throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try writeFile(named: "Bartlett.pdf", bytes: Data("page".utf8))
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let folder = "Photos/2017/2017-5-21"
        let outcome = FolderDrop.copy(urls: [source], libraryRoot: root, folder: folder)
        XCTAssertEqual(outcome.copied, ["Photos/2017/2017-5-21/Bartlett.pdf"])
        XCTAssertEqual(outcome.skipped, 0)
        XCTAssertEqual(outcome.failed, 0)
        let landed = root.appendingPathComponent("Photos/2017/2017-5-21/Bartlett.pdf")
        XCTAssertEqual(try Data(contentsOf: landed), Data("page".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(
            FolderDrop.finished(folder: folder, outcome: outcome),
            "Copied Bartlett.pdf into Photos/2017/2017-5-21."
        )
    }

    func testTakenNameGainsASuffixAndOtherTypesStay() throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let folderURL = root.appendingPathComponent("Photos/2017/2017-5-21", isDirectory: true)
        try Data("old".utf8).write(to: folderURL.appendingPathComponent("Day.jpg"))
        let photo = try writeFile(named: "Day.jpg", bytes: Data("new".utf8))
        let text = try writeFile(named: "notes.txt", bytes: Data("x".utf8), beside: photo)
        defer { try? FileManager.default.removeItem(at: photo.deletingLastPathComponent()) }
        let folder = "Photos/2017/2017-5-21"
        let outcome = FolderDrop.copy(urls: [photo, text], libraryRoot: root, folder: folder)
        XCTAssertEqual(outcome.copied, ["Photos/2017/2017-5-21/Day-2.jpg"])
        XCTAssertEqual(outcome.skipped, 1)
        XCTAssertEqual(try Data(contentsOf: folderURL.appendingPathComponent("Day.jpg")), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: folderURL.appendingPathComponent("Day-2.jpg")), Data("new".utf8))
        XCTAssertEqual(
            FolderDrop.finished(folder: folder, outcome: outcome),
            "Copied Day-2.jpg into Photos/2017/2017-5-21. 1 was not a photo or a PDF."
        )
    }

    func testAFileAlreadyInThatFolderIsNotCopiedAgain() throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let landed = root.appendingPathComponent("Photos/2017/2017-5-21/Day.pdf")
        try Data("page".utf8).write(to: landed)
        let folder = "Photos/2017/2017-5-21"
        let outcome = FolderDrop.copy(urls: [landed], libraryRoot: root, folder: folder)
        XCTAssertTrue(outcome.copied.isEmpty)
        XCTAssertEqual(outcome.already, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/2017/2017-5-21/Day-2.pdf").path))
        XCTAssertEqual(FolderDrop.finished(folder: folder, outcome: outcome), "That file is already in Photos/2017/2017-5-21.")
    }

    func testAFolderOutsidePhotosIsRefused() throws {
        let root = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try writeFile(named: "Day.jpg", bytes: Data("x".utf8))
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let outside = FolderDrop.copy(urls: [source], libraryRoot: root, folder: "Photos/../Outside")
        XCTAssertTrue(outside.missingFolder)
        XCTAssertTrue(outside.copied.isEmpty)
        XCTAssertEqual(FolderDrop.finished(folder: "Photos/../Outside", outcome: outside), FolderDrop.missingFolderNotice)
        let absent = FolderDrop.copy(urls: [source], libraryRoot: root, folder: "Photos/2017/2017-5-22")
        XCTAssertTrue(absent.missingFolder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Outside").path))
    }

    private func makeLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Photos/2017/2017-5-21", isDirectory: true), withIntermediateDirectories: true)
        return root
    }

    private func writeFile(named name: String, bytes: Data, beside other: URL? = nil) throws -> URL {
        let directory: URL
        if let other {
            directory = other.deletingLastPathComponent()
        } else {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-drop-src-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let url = directory.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }
}
