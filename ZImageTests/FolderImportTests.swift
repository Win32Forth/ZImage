import XCTest
@testable import ZImager

final class FolderImportTests: XCTestCase {
    func testADescribedDayFolderIsReused() {
        let day = FolderOrganize.Day(year: 2010, month: 5, day: 31)
        XCTAssertEqual(
            FolderImport.destination(day: day, names: .names(["2010-05-31 Picnic"])),
            "Photos/2010/2010-05-31 Picnic"
        )
    }

    func testAMissingDateUsesReviewAndAnUnreadableYearIsRefused() {
        let day = FolderOrganize.Day(year: 2010, month: 5, day: 31)
        XCTAssertEqual(FolderImport.destination(day: nil, names: .names([])), "Photos/_Review")
        XCTAssertNil(FolderImport.destination(day: day, names: .unreadable))
    }

    func testShelvesAreNotImportFolders() {
        XCTAssertTrue(FolderImport.shelf("Photos/_Removed"))
        XCTAssertTrue(FolderImport.shelf("Photos/_Duplicates"))
        XCTAssertFalse(FolderImport.shelf("Photos/2010/2010-05-31"))
    }

    func testAFileDateCreatesTheDayFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Photos", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-import-src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let file = source.appendingPathComponent("Day.jpg")
        try Data("photo".utf8).write(to: file)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2010, month: 5, day: 31, hour: 15)))
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let outcome = FolderImport.copyOne(url: file, libraryRoot: root, folder: nil, cache: FolderImport.YearCache())
        XCTAssertEqual(outcome.copied, ["Photos/2010/2010-05-31/Day.jpg"])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Photos/2010/2010-05-31/Day.jpg")), Data("photo".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testCopyCreatesAMissingDayFolderAndADropStillRefusesOne() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-import-miss-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Photos", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-import-src2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let file = source.appendingPathComponent("Day.jpg")
        try Data("photo".utf8).write(to: file)
        let refused = FolderDrop.copy(urls: [file], libraryRoot: root, folder: "Photos/2010/2010-05-31")
        XCTAssertTrue(refused.missingFolder)
        let created = FolderDrop.copy(urls: [file], libraryRoot: root, folder: "Photos/2010/2010-05-31", createMissing: true)
        XCTAssertEqual(created.copied, ["Photos/2010/2010-05-31/Day.jpg"])
        XCTAssertEqual(created.directories, ["Photos/2010/2010-05-31"])
    }

    func testADiskFolderReceivesTheCopy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-import-disk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-import-src3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let file = source.appendingPathComponent("Scan.hdr")
        try Data("hdr".utf8).write(to: file)
        let outcome = FolderDrop.copy(urls: [file], into: folder)
        XCTAssertEqual(outcome.copied, ["Scan.hdr"])
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Scan.hdr")), Data("hdr".utf8))
        XCTAssertTrue(FolderDrop.accepts("frame.exr"))
    }
}
