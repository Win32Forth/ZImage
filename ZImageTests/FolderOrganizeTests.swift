import XCTest
@testable import ZImager

enum FileDateStamp {
    static func set(_ url: URL, year: Int, month: Int, day: Int) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
}

final class FolderOrganizeTests: XCTestCase {
    func testCatalogDateWinsAndInvalidDaysAreRefused() throws {
        let header = [
            "DateTimeOriginal 1999:01:02 00:00:00",
            "DateTimeDigitized 1998:03:04 00:00:00",
            "DateTime 1997:05:06 00:00:00",
        ]
        XCTAssertEqual(
            FolderOrganize.day(catalog: "2024-06-15T12:00:00Z", headerLines: header)?.folder,
            "Photos/2024/2024-06-15"
        )
        XCTAssertEqual(FolderOrganize.day(catalog: nil, headerLines: header)?.folder, "Photos/1999/1999-01-02")
        XCTAssertEqual(
            FolderOrganize.day(catalog: "", headerLines: ["DateTimeDigitized 2010:03:04 01:02:03"])?.folder,
            "Photos/2010/2010-03-04"
        )
        XCTAssertEqual(
            FolderOrganize.day(catalog: nil, headerLines: ["DateTime 2011:05:06 00:00:00"])?.folder,
            "Photos/2011/2011-05-06"
        )
        XCTAssertNil(FolderOrganize.day(catalog: nil, headerLines: []))
        let stamped = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-file-day-\(UUID().uuidString).jpg")
        try Data("a".utf8).write(to: stamped)
        defer { try? FileManager.default.removeItem(at: stamped) }
        try FileDateStamp.set(stamped, year: 1999, month: 3, day: 2)
        XCTAssertEqual(
            FolderOrganize.day(catalog: nil, headerLines: [], fileURL: stamped)?.folder,
            "Photos/1999/1999-03-02"
        )
        XCTAssertEqual(
            FolderOrganize.day(catalog: "2024-06-15T12:00:00Z", headerLines: [], fileURL: stamped)?.folder,
            "Photos/2024/2024-06-15"
        )
        XCTAssertEqual(
            FolderOrganize.day(catalog: nil, headerLines: ["DateTimeOriginal 2010:03:04 01:02:03"], fileURL: stamped)?.folder,
            "Photos/2010/2010-03-04"
        )
        try FileDateStamp.set(stamped, year: 2200, month: 1, day: 1)
        let reread = URL(fileURLWithPath: stamped.path)
        XCTAssertNil(FolderOrganize.day(catalog: nil, headerLines: [], fileURL: reread))
        let shown = FileDateFacts.line(for: reread)
        XCTAssertTrue(shown.hasPrefix("File date 2200-01-01 "), shown)
        XCTAssertNil(FolderOrganize.day(catalog: "0000:00:00 00:00:00", headerLines: []))
        XCTAssertNil(FolderOrganize.day(catalog: "2024-02-31", headerLines: []))
        XCTAssertNil(FolderOrganize.day(catalog: "1700-01-01", headerLines: []))
        XCTAssertNil(FolderOrganize.folder(for: nil).hasPrefix("Photos/_Review") ? nil : FolderOrganize.folder(for: nil))
        XCTAssertEqual(FolderOrganize.folder(for: nil), "Photos/_Review")
    }

    func testDuplicateIsSameSizeOrARenamedCollision() {
        let neighbors = [
            FolderOrganize.Neighbor(name: "a.jpg", size: 10),
            FolderOrganize.Neighbor(name: "b.jpg", size: 10),
        ]
        XCTAssertTrue(FolderOrganize.isDuplicate(sourceName: "a.jpg", placedName: "a.jpg", placedSize: 10, neighbors: neighbors))
        XCTAssertFalse(FolderOrganize.isDuplicate(
            sourceName: "a.jpg",
            placedName: "a.jpg",
            placedSize: 11,
            neighbors: [FolderOrganize.Neighbor(name: "b.jpg", size: 9)]
        ))
        XCTAssertTrue(FolderOrganize.isDuplicate(sourceName: "a.jpg", placedName: "a-2.jpg", placedSize: 4, neighbors: []))
        XCTAssertFalse(FolderOrganize.allows("Photos/_Duplicates"))
        XCTAssertFalse(FolderOrganize.allows("Photos/_Removed/extra"))
        XCTAssertTrue(FolderOrganize.allows("Photos/Blogger 1600"))
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 1, dated: 2, duplicates: 1, stayed: 1),
            "Organized the first page, 4 photos. 1 went to Photos/_Review. 2 went to date folders. 1 duplicate preview was saved. 1 stayed."
        )
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 2, dated: 1, duplicates: 0, stayed: 3, stopped: true),
            "Organize stopped after 6 photos. 2 went to Photos/_Review. 1 went to a date folder. 3 stayed. The rest were left in place."
        )
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 0, dated: 0, duplicates: 0, stayed: 0, stopped: true),
            "Organize stopped before any photo was moved."
        )
        XCTAssertEqual(FolderOrganize.placeName("Photos"), "Photos")
        XCTAssertEqual(FolderOrganize.placeName("Photos/2024"), "2024")
        XCTAssertEqual(FolderOrganize.placeName("Photos/Photos Library Dad/originals/2"), "Photos Library Dad/originals/2")
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 0, dated: 0, duplicates: 0, stayed: 2, pages: 263, folder: "2024"),
            "Organized 2024 with 263 pages, 2 photos. 2 stayed."
        )
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 0, dated: 1, duplicates: 0, stayed: 0, folder: "2024"),
            "Organized 2024 with the first page, 1 photo. 1 went to a date folder."
        )
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 0, dated: 0, duplicates: 0, stayed: 6, stopped: true, folder: "2024"),
            "Organize 2024 stopped after 6 photos. 6 stayed. The rest were left in place."
        )
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 0, dated: 0, duplicates: 0, stayed: 0, eventMoved: 1, folder: "Photos 2023"),
            "Organize Photos 2023. Moved 1 event folder into its year folder."
        )
    }

    func testMovePlacesTheFileAndADuplicatePreview() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-organize-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("Photos/Inbox", isDirectory: true)
        let day = root.appendingPathComponent("Photos/2024/2024-06-15", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("same-bytes".utf8)
        try bytes.write(to: inbox.appendingPathComponent("a.jpg"))
        try bytes.write(to: day.appendingPathComponent("b.jpg"))
        let outcome = FolderMove.perform(libraryRoot: root, items: [("Photos/Inbox/a.jpg", "Photos/2024/2024-06-15")])
        XCTAssertEqual(outcome.moved, 1)
        XCTAssertEqual(outcome.placed, ["Photos/2024/2024-06-15/a.jpg"])
        let placed = root.appendingPathComponent("Photos/2024/2024-06-15/a.jpg")
        let size = Int64((try placed.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
        XCTAssertTrue(FolderOrganize.isDuplicate(
            sourceName: "a.jpg",
            placedName: "a.jpg",
            placedSize: size,
            neighbors: FolderOrganize.neighbors(of: day)
        ))
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let reference = FolderMove.writeNewFile(
            libraryRoot: root,
            directory: FolderOrganize.duplicatesFolder,
            fileName: FolderOrganize.referenceFileName(placedPath: outcome.placed[0]),
            data: jpeg
        )
        XCTAssertEqual(reference, "Photos/_Duplicates/a.jpg")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Photos/_Duplicates/a.jpg")), jpeg)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("a.jpg").path))
        XCTAssertEqual(try Data(contentsOf: placed), bytes)
    }

    func testAPhotoAlreadyInItsDayFolderStaysEligibleForConfidence() throws {
        let day = FolderOrganize.Day(year: 2024, month: 6, day: 15)
        XCTAssertTrue(FolderOrganize.alreadyPlaced(path: "Photos/2024/2024-06-15/a.jpg", day: day))
        XCTAssertTrue(FolderOrganize.alreadyPlaced(path: "Photos/2024/2024-06-15/event/a.jpg", day: day))
        XCTAssertFalse(FolderOrganize.alreadyPlaced(path: "Photos/Inbox/a.jpg", day: day))
        XCTAssertFalse(FolderOrganize.alreadyPlaced(path: "Photos/2024/a.jpg", day: day))
        XCTAssertFalse(FolderOrganize.alreadyPlaced(path: "Photos/2024/2024-06-16/a.jpg", day: day))
        XCTAssertFalse(FolderOrganize.alreadyPlaced(path: "Photos/2024/2024-06-15-extra/a.jpg", day: day))
        XCTAssertTrue(FolderOrganize.alreadyPlaced(path: "Photos/1999/1999-05-23 My biker event/a.jpg", day: FolderOrganize.Day(year: 1999, month: 5, day: 23)))
        XCTAssertTrue(FolderOrganize.alreadyPlaced(path: "Photos/1999/1999-05-23 My biker event/ride/a.jpg", day: FolderOrganize.Day(year: 1999, month: 5, day: 23)))
        XCTAssertFalse(FolderOrganize.alreadyPlaced(path: "Photos/1999/1999-05-23-extra/a.jpg", day: FolderOrganize.Day(year: 1999, month: 5, day: 23)))
        let lines = [
            "DateTimeOriginal 2020:01:01 00:00:00",
            "DateTimeDigitized 2024:06:15 08:00:00",
            "DateTime 1999:01:01 00:00:00",
        ]
        XCTAssertTrue(FolderOrganize.headerMatches(day: day, headerLines: lines))
        XCTAssertFalse(FolderOrganize.headerMatches(day: day, headerLines: ["DateTimeOriginal 2020:01:01 00:00:00"]))
        XCTAssertTrue(FolderOrganize.headerMatches(day: day, headerLines: [
            "DateTimeOriginal 2020:01:01 00:00:00",
            "DateTime 2024:06:15 08:00:00",
        ]))
        XCTAssertEqual(
            FolderOrganize.day(catalog: nil, headerLines: [
                "DateTimeOriginal 0000:00:00",
                "DateTime 2024:06:15 08:00:00",
            ])?.folder,
            "Photos/2024/2024-06-15"
        )
        XCTAssertTrue(FolderOrganize.confidenceIsZero(0))
        XCTAssertFalse(FolderOrganize.confidenceIsZero(nil))
        XCTAssertFalse(FolderOrganize.confidenceIsZero(0.95))
        XCTAssertFalse(FolderOrganize.confidenceIsZero(1))
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 0, dated: 0, duplicates: 0, stayed: 2, confirmed: 1, pages: 3, confidenceMissed: true),
            "Organized 3 pages, 2 photos. 1 catalog confidence was set to 1.00. Catalog confidence was not stored. 2 stayed."
        )
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 0, dated: 0, duplicates: 0, stayed: 2, confirmed: 2, shared: 1),
            "Organized the first page, 2 photos. 2 catalog confidence values were set to 1.00. 2 stayed. 1 photo has two folders for its date."
        )
        let biker = FolderOrganize.Day(year: 1999, month: 5, day: 23)
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: biker, childNames: ["1999-05-23 My biker event"]),
            .folder("Photos/1999/1999-05-23 My biker event")
        )
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: biker, childNames: ["1999-05-23"]),
            .folder("Photos/1999/1999-05-23")
        )
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: biker, childNames: []),
            .folder("Photos/1999/1999-05-23")
        )
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: biker, childNames: ["1999-05-23 Morning", "1999-05-23 Evening"]),
            .folder("Photos/1999/1999-05-23")
        )
        XCTAssertTrue(FolderOrganize.alreadyIn(path: "Photos/1999/1999-05-23/a.jpg", destination: "Photos/1999/1999-05-23"))
        XCTAssertFalse(FolderOrganize.alreadyIn(path: "Photos/1999/1999-05-23 Morning/a.jpg", destination: "Photos/1999/1999-05-23"))
        XCTAssertTrue(FolderOrganize.alreadyIn(path: "Photos/1999/1999-05-23 Morning/a.jpg", destination: "Photos/1999/1999-05-23 Morning"))
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: biker, childNames: ["1999-05-23", "1999-05-23 My biker event"]),
            .folder("Photos/1999/1999-05-23")
        )
        let videoDay = FolderOrganize.Day(year: 2010, month: 5, day: 31)
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: videoDay, childNames: ["2010-05-31 Video", "2010-05-31"]),
            .folder("Photos/2010/2010-05-31")
        )
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: videoDay, childNames: ["2010-05-31 Video"]),
            .folder("Photos/2010/2010-05-31")
        )
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: videoDay, childNames: ["2010-05-31"], video: true),
            .folder("Photos/2010/2010-05-31 Video")
        )
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: videoDay, childNames: [], video: true),
            .folder("Photos/2010/2010-05-31 Video")
        )
        XCTAssertEqual(
            FolderOrganize.day(catalog: nil, headerLines: ["Container created 2010-05-05 14:21:17 UTC"])?.folder,
            "Photos/2010/2010-05-05"
        )
        XCTAssertEqual(
            FolderOrganize.videoFolder(for: FolderOrganize.Day(year: 2010, month: 5, day: 5)),
            "Photos/2010/2010-05-05 Video"
        )
        XCTAssertEqual(
            FolderOrganize.datedFolder(day: biker, childNames: ["1999-05-23-extra", "1998-01-01"]),
            .folder("Photos/1999/1999-05-23")
        )
        XCTAssertFalse(FolderOrganize.matchesDay("1999-05-23 ", date: "1999-05-23"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-daynames-\(UUID().uuidString)", isDirectory: true)
        let described = root.appendingPathComponent("Photos/1999/1999-05-23 My biker event", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: described, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: described.appendingPathComponent("a.jpg"))
        XCTAssertEqual(FolderOrganize.childFolders(libraryRoot: root, year: 1999), .names(["1999-05-23 My biker event"]))
        XCTAssertEqual(FolderOrganize.childFolders(libraryRoot: root, year: 2001), .names([]))
        XCTAssertEqual(
            FolderOrganize.summary(reviewed: 0, dated: 0, duplicates: 0, stayed: 2, confirmed: 2),
            "Organized the first page, 2 photos. 2 catalog confidence values were set to 1.00. 2 stayed."
        )
    }

    func testEventFolderNamesUseTheStandardDate() {
        func name(_ raw: String) -> String? {
            FolderOrganize.eventFolder(named: raw)?.name
        }
        XCTAssertEqual(name("2023-01-01 CTHD Bike Blessing"), "2023-01-01 CTHD Bike Blessing")
        XCTAssertEqual(name("20231118_100_PANA Chili Cookoff"), "2023-11-18 Chili Cookoff")
        XCTAssertEqual(name("2023-11-18_100_PANA first GX85"), "2023-11-18 first GX85")
        XCTAssertEqual(name("2024-01-06-100_PANA 18MM F6.3"), "2024-01-06 18MM F6.3")
        XCTAssertEqual(name("20231214_NightShot"), "2023-12-14 NightShot")
        XCTAssertEqual(name("20231217 Night"), "2023-12-17 Night")
        XCTAssertEqual(name("20231128 _whitmyer pan"), "2023-11-28 whitmyer pan")
        XCTAssertEqual(name("20231225_from 1970s"), "2023-12-25 from 1970s")
        XCTAssertEqual(name("20231118_101_PANA Test"), "2023-11-18 Test")
        XCTAssertEqual(name("20231214_100_SONY Test"), "2023-12-14 Test")
        XCTAssertEqual(name("20231118_100_PANA"), "2023-11-18")
        XCTAssertEqual(name("20100414_100SIGMA pond"), "2010-04-14 pond")
        XCTAssertEqual(name("2013-1-5 IMAGES picnic"), "2013-01-05 picnic")
        XCTAssertEqual(name("2013-01-5_100NCD60"), "2013-01-05")
        XCTAssertEqual(name("2013-1-05 100_FUJI"), "2013-01-05")
        XCTAssertEqual(name("2013-11-5 108_FUJI day"), "2013-11-05 day")
        XCTAssertEqual(name("2013-5-15_100MSDCF"), "2013-05-15")
        XCTAssertEqual(name("2013-5-6_101MSDCF"), "2013-05-06")
        XCTAssertEqual(name("2013-5-6 101OLYMP"), "2013-05-06")
        XCTAssertEqual(name("2013-5-6_101_FUJI"), "2013-05-06")
        XCTAssertEqual(name("2013-5-6 107_PANA"), "2013-05-06")
        XCTAssertEqual(name("2013-5-6_100_PANA_IMAGES picnic"), "2013-05-06 picnic")
        XCTAssertEqual(name("2013-1-5 Video"), "2013-01-05 Video")
        XCTAssertEqual(name("2013-1-5"), "2013-01-05")
        XCTAssertEqual(name("2013-01-5"), "2013-01-05")
        XCTAssertEqual(name("2013-1-05"), "2013-01-05")
        XCTAssertNil(name("2013"))
        XCTAssertNil(name("2024"))
        XCTAssertNil(name("2023-01-01"))
        XCTAssertNil(name("2023-01-01 Video"))
        XCTAssertNil(name("20230231_Nope"))
        XCTAssertNil(name("2023-13-01"))
        XCTAssertNil(name("2023-01-01-CTHD"))
        XCTAssertEqual(
            FolderOrganize.eventFolder(named: "20231118_100_PANA Chili Cookoff")?.relative,
            "Photos/2023/2023-11-18 Chili Cookoff"
        )
        XCTAssertEqual(
            FolderOrganize.organizedRelatives("Photos/2010/20100414_100SIGMA pond/SDIM1041_2_3HDR.hdr"),
            ["Photos/2010/2010-04-14 pond/SDIM1041_2_3HDR.hdr"]
        )
        XCTAssertEqual(
            FolderOrganize.organizedRelatives("Photos/Photos 2023/20231225_from 1970s/inside/a.jpg"),
            ["Photos/2023/2023-12-25 from 1970s/inside/a.jpg"]
        )
        XCTAssertEqual(
            FolderOrganize.organizedRelatives("Photos/2010/2010-04-14 100SIGMA pond/a.jpg"),
            ["Photos/2010/2010-04-14 pond/a.jpg"]
        )
        XCTAssertEqual(
            FolderOrganize.organizedRelatives("Photos/2013/2013-1-5 IMAGES picnic/a.jpg"),
            ["Photos/2013/2013-01-05 picnic/a.jpg"]
        )
        let stored = "Photos/2010/20100414_100SIGMA pond/SDIM1041_2_3HDR_tonemapped.jpg"
        let moved = "Photos/2010/2010-04-14 pond/SDIM1041_2_3HDR_tonemapped.jpg"
        let legacy = "Photos/2010/2010-04-14 100SIGMA pond/SDIM1041_2_3HDR_tonemapped.jpg"
        XCTAssertEqual(FolderOrganize.readableRelative(stored) { $0 == stored }, stored)
        XCTAssertEqual(FolderOrganize.readableRelative(stored) { $0 == moved }, moved)
        XCTAssertEqual(FolderOrganize.readableRelative(stored) { $0 == legacy }, legacy)
        XCTAssertEqual(FolderOrganize.readableRelative(stored) { _ in false }, stored)
    }

    func testAnEventFolderMovesAsOneDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-event-dir-\(UUID().uuidString)", isDirectory: true)
        let inside = root.appendingPathComponent("Photos/Photos 2023/20231225_from 1970s/inside", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = inside.appendingPathComponent("a.jpg")
        try Data("keep".utf8).write(to: photo)
        try FileDateStamp.set(photo, year: 1974, month: 6, day: 1)
        let before = try XCTUnwrap(FolderOrganize.fileDate(of: photo))
        let source = "Photos/Photos 2023/20231225_from 1970s"
        XCTAssertEqual(
            FolderOrganize.placeEventDirectory(libraryRoot: root, relative: source),
            .moved(from: source, to: "Photos/2023/2023-12-25 from 1970s")
        )
        let moved = root.appendingPathComponent("Photos/2023/2023-12-25 from 1970s/inside/a.jpg")
        XCTAssertEqual(try Data(contentsOf: moved), Data("keep".utf8))
        let after = try XCTUnwrap(FolderOrganize.fileDate(of: URL(fileURLWithPath: moved.path)))
        XCTAssertEqual(after, before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
        XCTAssertEqual(
            FolderOrganize.placeEventDirectory(libraryRoot: root, relative: "Photos/2023/2023-12-25 from 1970s"),
            .stayed
        )
        let parked = root.appendingPathComponent("Photos/2023/2023-12-14 NightShot", isDirectory: true)
        let parkedNested = parked.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: parkedNested, withIntermediateDirectories: true)
        try Data("there".utf8).write(to: parked.appendingPathComponent("keep.jpg"))
        try Data("inside".utf8).write(to: parkedNested.appendingPathComponent("keep.jpg"))
        let blockedDir = root.appendingPathComponent("Photos/Photos 2023/20231214_NightShot/nested", isDirectory: true)
        try FileManager.default.createDirectory(at: blockedDir, withIntermediateDirectories: true)
        let stayed = blockedDir.appendingPathComponent("stay.jpg")
        try Data("source".utf8).write(to: stayed)
        try Data("clash".utf8).write(to: blockedDir.appendingPathComponent("keep.jpg"))
        try Data("top".utf8).write(to: root.appendingPathComponent("Photos/Photos 2023/20231214_NightShot/keep.jpg"))
        let blocked = "Photos/Photos 2023/20231214_NightShot"
        XCTAssertEqual(
            FolderOrganize.placeEventDirectory(libraryRoot: root, relative: blocked),
            .moved(from: blocked, to: "Photos/2023/2023-12-14 NightShot")
        )
        XCTAssertEqual(try Data(contentsOf: parked.appendingPathComponent("nested/stay.jpg")), Data("source".utf8))
        XCTAssertEqual(try Data(contentsOf: parked.appendingPathComponent("keep.jpg")), Data("there".utf8))
        XCTAssertEqual(try Data(contentsOf: parked.appendingPathComponent("keep-2.jpg")), Data("top".utf8))
        XCTAssertEqual(try Data(contentsOf: parkedNested.appendingPathComponent("keep.jpg")), Data("inside".utf8))
        XCTAssertEqual(try Data(contentsOf: parkedNested.appendingPathComponent("keep-2.jpg")), Data("clash".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stayed.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(blocked).path))
    }
}
