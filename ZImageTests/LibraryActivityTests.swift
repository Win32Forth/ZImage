import XCTest
@testable import ZImager

final class LibraryActivityTests: XCTestCase {
    func testPagesGroupAFolderAndSpillPastTheHelperLimit() {
        var paths = ["Notes/a.jpg", "Photos", "../Photos/a.jpg"]
        for number in 1...LibraryActivity.pageLimit {
            paths.append("Photos/Album/a-\(number).jpg")
        }
        paths.append("Photos/Album/extra.jpg")
        paths.append("Photos/Other/b.jpg")
        let pages = LibraryActivity.pages(paths: paths)
        XCTAssertEqual(pages.map(\.prefix), ["Photos/Album", "Photos/Album", "Photos/Other"])
        XCTAssertEqual(pages[0].paths.count, LibraryActivity.pageLimit)
        XCTAssertEqual(pages[1].paths, ["Photos/Album/extra.jpg"])
        XCTAssertEqual(pages[2].paths, ["Photos/Other/b.jpg"])
    }

    func testEnqueueRemembersAMoveAndDropsItAfterTheCatalogWritesIt() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-activity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        LibraryActivity.enqueue(
            paths: ["Photos/_Review/a.jpg", "Photos/Album/a.jpg", "Photos/_Review/a.jpg"],
            root: root
        )
        XCTAssertEqual(
            LibraryActivity.load(root: root),
            [
                LibraryActivity.Page(prefix: "Photos/_Review", paths: ["Photos/_Review/a.jpg"]),
                LibraryActivity.Page(prefix: "Photos/Album", paths: ["Photos/Album/a.jpg"]),
            ]
        )
        LibraryActivity.remove(paths: ["Photos/_Review/a.jpg"], root: root)
        XCTAssertEqual(
            LibraryActivity.load(root: root),
            [LibraryActivity.Page(prefix: "Photos/Album", paths: ["Photos/Album/a.jpg"])]
        )
        LibraryActivity.remove(paths: ["Photos/Album/a.jpg"], root: root)
        XCTAssertFalse(LibraryActivity.hasWork(root: root))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".zimage/mac-activities.json").path))
    }

    func testAMovedFileKeepsItsNewFolderWhenTheCatalogStillHasTheOldOne() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-locate-\(UUID().uuidString)", isDirectory: true)
        let year = root.appendingPathComponent("Photos/1964", isDirectory: true)
        let trip = year.appendingPathComponent("Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let stored = "Photos/1964/a.jpg"
        let moved = "Photos/1964/Trip/a.jpg"
        try Data("a".utf8).write(to: root.appending(path: moved))
        XCTAssertEqual(FolderLocate.resolve(stored: stored, root: root), moved)

        let other = year.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("b".utf8).write(to: other.appendingPathComponent("b.jpg"))
        let parked = "Photos/1964/Old/b.jpg"
        XCTAssertEqual(FolderLocate.resolve(stored: parked, root: root), "Photos/1964/Other/b.jpg")

        try Data("d".utf8).write(to: other.appendingPathComponent("d.jpg"))
        try Data("d".utf8).write(to: trip.appendingPathComponent("d.jpg"))
        XCTAssertEqual(FolderLocate.resolve(stored: "Photos/1964/Alone/d.jpg", root: root), "Photos/1964/Alone/d.jpg")

        let queued = "Photos/1950/c.jpg"
        let landed = "Photos/1964/Trip/c.jpg"
        try Data("c".utf8).write(to: root.appending(path: landed))
        LibraryActivity.enqueue(paths: [queued, landed], root: root)
        XCTAssertEqual(FolderLocate.resolve(stored: queued, root: root), landed)
        LibraryActivity.remove(paths: [queued, landed], root: root)
        XCTAssertEqual(FolderLocate.resolve(stored: queued, root: root), landed)
    }
}

@MainActor
final class MoveDuringRescanTests: XCTestCase {
    func testMoveSelectedRunsWhileTheLibraryRescanContinues() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-move-during-rescan-\(UUID().uuidString)", isDirectory: true)
        let review = root.appendingPathComponent("Photos/_Review", isDirectory: true)
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let parked = review.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: parked)
        let gate = MoveRescanGate()
        let script = MoveRescanScript(gate: gate)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await script.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/_Review"
        await browser.reload(media: "photo")
        browser.selectedUID = browser.rows[0].uid
        browser.selectedUIDs = [browser.rows[0].uid]
        let parkedScan = expectation(description: "library rescan is waiting on the helper")
        script.whenParked = { parkedScan.fulfill() }
        browser.rescanDisplayFolder()
        await fulfillment(of: [parkedScan], timeout: 5)
        XCTAssertTrue(browser.rescanBusy)
        await browser.moveSelected(to: "Album")
        let dest = root.appendingPathComponent("Photos/Album/a.jpg")
        XCTAssertEqual(try Data(contentsOf: dest), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parked.path))
        XCTAssertFalse(LibraryActivity.hasWork(root: root))
        XCTAssertEqual(browser.notice, "Moved 1 file to Photos/Album.")
        XCTAssertTrue(browser.rows.isEmpty)
        let bodies = script.pageBodies
        XCTAssertGreaterThanOrEqual(bodies.count, 2, "bodies: \(bodies)")
        XCTAssertTrue(bodies.contains { $0.contains("_Review") }, "bodies: \(bodies)")
        XCTAssertTrue(bodies.contains { $0.contains("Album") }, "bodies: \(bodies)")
        gate.release()
        for _ in 0..<40 where browser.rescanBusy {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(browser.rescanBusy)
    }

    func testMoveCurrentFolderRunsWhileTheLibraryRescanContinues() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-folder-into-rescan-\(UUID().uuidString)", isDirectory: true)
        let misc = root.appendingPathComponent("Photos/2012 Misc", isDirectory: true)
        let year = root.appendingPathComponent("Photos/2012", isDirectory: true)
        try FileManager.default.createDirectory(at: misc, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: year, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = misc.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: photo)
        let gate = MoveRescanGate()
        let script = MoveRescanScript(gate: gate)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await script.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2012 Misc"
        await browser.reload(media: "photo")
        let parkedScan = expectation(description: "library rescan is waiting on the helper")
        script.whenParked = { parkedScan.fulfill() }
        browser.rescanDisplayFolder()
        await fulfillment(of: [parkedScan], timeout: 5)
        XCTAssertTrue(browser.rescanBusy)
        await browser.moveCurrentFolder(into: "2012")
        let dest = root.appendingPathComponent("Photos/2012/2012 Misc/a.jpg")
        XCTAssertEqual(try Data(contentsOf: dest), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
        XCTAssertEqual(browser.displayFolder, "Photos/2012/2012 Misc")
        XCTAssertEqual(browser.notice, "Moved 2012 Misc into Photos/2012.")
        XCTAssertTrue(browser.rescanBusy)
        XCTAssertFalse(LibraryActivity.hasWork(root: root))
        let renames = script.renameBodies.map { $0.replacingOccurrences(of: "\\/", with: "/") }
        XCTAssertTrue(
            renames.contains { $0.contains("Photos/2012 Misc") && $0.contains("Photos/2012/2012 Misc") },
            "bodies: \(renames)"
        )
        gate.release()
        for _ in 0..<40 where browser.rescanBusy {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(browser.rescanBusy)
    }

    func testOrganizeRunsWhileTheFolderRescanContinues() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-organize-during-rescan-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("Photos/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let parked = inbox.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: parked)
        try FileDateStamp.set(parked, year: 1999, month: 3, day: 2)
        let gate = MoveRescanGate()
        let script = MoveRescanScript(gate: gate)
        defer { gate.release() }
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await script.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/Inbox"
        await browser.reload(media: "photo")
        let parkedScan = expectation(description: "folder rescan is waiting on the helper")
        script.whenParked = { parkedScan.fulfill() }
        browser.rescanDisplayFolder()
        await fulfillment(of: [parkedScan], timeout: 5)
        XCTAssertTrue(browser.rescanBusy)
        await browser.organizeDisplayFolder(repeating: false)
        let dated = root.appendingPathComponent("Photos/1999/1999-03-02/a.jpg")
        XCTAssertEqual(try Data(contentsOf: dated), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parked.path))
        let organized = "Organized Inbox with the first page, 1 photo. 1 went to a date folder."
        XCTAssertEqual(browser.notice, organized)
        XCTAssertFalse(browser.organizeBusy)
        gate.release()
        for _ in 0..<40 where browser.rescanBusy {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(browser.rescanBusy)
        XCTAssertEqual(browser.notice, organized)
        XCTAssertNil(browser.rescanMeter)
    }
}

@MainActor
final class OrganizeContinuesTests: XCTestCase {
    func testContinueRecordsMovedPathsAndReadsTheNextPage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-organize-pages-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("Photos/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let count = FolderPage.limit + 1
        for number in 0..<count {
            let name = String(format: "photo-%03d.jpg", number)
            let photo = inbox.appendingPathComponent(name)
            try Data("a".utf8).write(to: photo)
            try FileDateStamp.set(photo, year: 1999, month: 3, day: 2)
        }
        let gate = MoveRescanGate()
        let script = OrganizeCatalogScript(gate: gate)
        defer { gate.release() }
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await script.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/Inbox"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.count, FolderPage.limit)
        let finished = expectation(description: "organize finishes both pages without waiting on the catalog")
        Task { @MainActor in
            await browser.organizeDisplayFolder(repeating: true)
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 8)
        let day = root.appendingPathComponent("Photos/1999/1999-03-02", isDirectory: true)
        let moved = try FileManager.default.contentsOfDirectory(atPath: day.path)
        XCTAssertEqual(moved.count, count)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inbox.path), [])
        XCTAssertEqual(browser.notice, "Organized Inbox with 2 pages, \(count) photos. \(count) went to date folders.")
        XCTAssertEqual(script.fullRescans, 0)
        XCTAssertFalse(browser.organizeBusy)
        let queued = LibraryActivity.load(root: root).flatMap(\.paths)
        XCTAssertTrue(queued.contains("Photos/Inbox/photo-000.jpg") || script.pageBodies.contains { $0.contains("photo-000") })
        XCTAssertTrue(queued.contains { $0.hasPrefix("Photos/1999/1999-03-02/") } || script.pageBodies.contains { $0.contains("Photos/1999/1999-03-02") || $0.contains("Photos\\/1999\\/1999-03-02") })
    }

    func testUndatedPictGoesToReview() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-organize-pict-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("Photos/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pict = inbox.appendingPathComponent("old.pict")
        try Data("pict".utf8).write(to: pict)
        try FileDateStamp.set(pict, year: 1999, month: 3, day: 2)
        let undated = inbox.appendingPathComponent("ancient.pict")
        try Data("old".utf8).write(to: undated)
        try FileDateStamp.set(undated, year: 1700, month: 1, day: 1)
        let gate = MoveRescanGate()
        let script = OrganizeCatalogScript(gate: gate)
        defer { gate.release() }
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await script.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/Inbox"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map { $0.ext ?? "" }.sorted(), ["pict", "pict"])
        await browser.organizeDisplayFolder(repeating: false)
        let moved = root.appendingPathComponent("Photos/1999/1999-03-02/old.pict")
        XCTAssertEqual(try Data(contentsOf: moved), Data("pict".utf8))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Photos/_Review/ancient.pict")), Data("old".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pict.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: undated.path))
        XCTAssertEqual(browser.notice, "Organized Inbox with the first page, 2 photos. 1 went to Photos/_Review. 1 went to a date folder.")
    }

    func testReviewFolderUsesTheFileDate() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-organize-review-\(UUID().uuidString)", isDirectory: true)
        let review = root.appendingPathComponent("Photos/_Review", isDirectory: true)
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pict = review.appendingPathComponent("old.pict")
        try Data("pict".utf8).write(to: pict)
        try FileDateStamp.set(pict, year: 1999, month: 3, day: 14)
        let gate = MoveRescanGate()
        let script = OrganizeCatalogScript(gate: gate)
        defer { gate.release() }
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await script.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/_Review"
        await browser.reload(media: "photo")
        await browser.organizeDisplayFolder(repeating: false)
        let moved = root.appendingPathComponent("Photos/1999/1999-03-14/old.pict")
        XCTAssertEqual(try Data(contentsOf: moved), Data("pict".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pict.path))
        XCTAssertEqual(browser.notice, "Organized _Review with the first page, 1 photo. 1 went to a date folder.")
    }

    func testDatedVideoGoesToTheVideoFolderAndAnUndatedVideoStays() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-organize-video-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("Photos/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let still = inbox.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: still)
        try FileDateStamp.set(still, year: 1999, month: 3, day: 2)
        try datedMovie().write(to: inbox.appendingPathComponent("clip.mov"))
        try Data("b".utf8).write(to: inbox.appendingPathComponent("nodate.mov"))
        let gate = MoveRescanGate()
        let script = OrganizeCatalogScript(gate: gate)
        defer { gate.release() }
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await script.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/Inbox"
        await browser.reload(media: "photo")
        await browser.organizeDisplayFolder(repeating: true)
        let videoFolder = root.appendingPathComponent("Photos/2010/2010-07-17 Video/clip.mov")
        XCTAssertEqual(try Data(contentsOf: videoFolder), datedMovie())
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("nodate.mov")), Data("b".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("clip.mov").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("a.jpg").path))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Photos/1999/1999-03-02/a.jpg")), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/_Review").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/2010/2010-07-17/clip.mov").path))
    }

    func testContinueOrganizesPhotosInsideSubfolders() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-organize-nested-\(UUID().uuidString)", isDirectory: true)
        let originals = root.appendingPathComponent("Photos/Photos Library Dad/originals", isDirectory: true)
        let bucket = originals.appendingPathComponent("0", isDirectory: true)
        let nested = bucket.appendingPathComponent("nested", isDirectory: true)
        let other = originals.appendingPathComponent("A", isDirectory: true)
        let removed = originals.appendingPathComponent("_Removed", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: removed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = bucket.appendingPathComponent("a.jpg")
        let deeper = nested.appendingPathComponent("c.jpg")
        let second = other.appendingPathComponent("b.jpg")
        let kept = removed.appendingPathComponent("d.jpg")
        for url in [first, deeper, second, kept] {
            try Data(url.lastPathComponent.utf8).write(to: url)
            try FileDateStamp.set(url, year: 1999, month: 3, day: 2)
        }
        let made = try makeOrganizeBrowser(root: root)
        defer { made.gate.release() }
        let browser = made.browser
        browser.displayFolder = "Photos/Photos Library Dad/originals"
        await browser.reload(media: "photo")
        XCTAssertTrue(browser.rows.isEmpty)
        XCTAssertTrue(browser.canOrganizeFirstPage())
        await browser.organizeDisplayFolder(repeating: true)
        let day = root.appendingPathComponent("Photos/1999/1999-03-02", isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: day.appendingPathComponent("a.jpg")), Data("a.jpg".utf8))
        XCTAssertEqual(try Data(contentsOf: day.appendingPathComponent("b.jpg")), Data("b.jpg".utf8))
        XCTAssertEqual(try Data(contentsOf: day.appendingPathComponent("c.jpg")), Data("c.jpg".utf8))
        XCTAssertEqual(try Data(contentsOf: kept), Data("d.jpg".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: deeper.path))
        XCTAssertEqual(browser.notice, "Organized Photos Library Dad/originals with 3 pages, 3 photos. 3 went to date folders.")
    }

    func testYesOnAFolderOfFoldersReadsTheFirstPageOnly() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-organize-nested-yes-\(UUID().uuidString)", isDirectory: true)
        let bucket = root.appendingPathComponent("Photos/originals/0", isDirectory: true)
        let other = root.appendingPathComponent("Photos/originals/A", isDirectory: true)
        try FileManager.default.createDirectory(at: bucket, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let count = FolderPage.limit + 1
        for number in 0..<count {
            let photo = bucket.appendingPathComponent(String(format: "photo-%03d.jpg", number))
            try Data("a".utf8).write(to: photo)
            try FileDateStamp.set(photo, year: 1999, month: 3, day: 2)
        }
        let extra = other.appendingPathComponent("extra.jpg")
        try Data("b".utf8).write(to: extra)
        try FileDateStamp.set(extra, year: 1999, month: 3, day: 2)
        let made = try makeOrganizeBrowser(root: root)
        defer { made.gate.release() }
        let browser = made.browser
        browser.displayFolder = "Photos/originals"
        await browser.reload(media: "photo")
        await browser.organizeDisplayFolder(repeating: false)
        let day = root.appendingPathComponent("Photos/1999/1999-03-02", isDirectory: true)
        let moved = try FileManager.default.contentsOfDirectory(atPath: day.path)
        XCTAssertEqual(moved.count, FolderPage.limit)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bucket.appendingPathComponent("photo-200.jpg").path))
        XCTAssertEqual(try Data(contentsOf: extra), Data("b".utf8))
        XCTAssertEqual(browser.notice, "Organized originals with the first page, \(FolderPage.limit) photos. \(FolderPage.limit) went to date folders.")
    }

    func testYesLeavesASubfolderWhenTheOpenFolderHasPhotos() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-organize-nested-own-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("Photos/Inbox", isDirectory: true)
        let sub = inbox.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let own = inbox.appendingPathComponent("a.jpg")
        let child = sub.appendingPathComponent("b.jpg")
        try Data("a".utf8).write(to: own)
        try Data("b".utf8).write(to: child)
        try FileDateStamp.set(own, year: 1999, month: 3, day: 2)
        try FileDateStamp.set(child, year: 1999, month: 3, day: 2)
        let made = try makeOrganizeBrowser(root: root)
        defer { made.gate.release() }
        let browser = made.browser
        browser.displayFolder = "Photos/Inbox"
        await browser.reload(media: "photo")
        await browser.organizeDisplayFolder(repeating: false)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Photos/1999/1999-03-02/a.jpg")), Data("a".utf8))
        XCTAssertEqual(try Data(contentsOf: child), Data("b".utf8))
        XCTAssertEqual(browser.notice, "Organized Inbox with the first page, 1 photo. 1 went to a date folder.")
    }

    func testContinueMovesEventFoldersWithoutChangingWhatIsInside() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-event-org-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("Photos/Photos 2023", isDirectory: true)
        let chili = inbox.appendingPathComponent("20231118_100_PANA Chili Cookoff/inner", isDirectory: true)
        let blessing = inbox.appendingPathComponent("2023-01-01 CTHD Bike Blessing/keep", isDirectory: true)
        let bucket = inbox.appendingPathComponent("0", isDirectory: true)
        let yearOnly = inbox.appendingPathComponent("2013", isDirectory: true)
        let removed = inbox.appendingPathComponent("_Removed", isDirectory: true)
        let parked = root.appendingPathComponent("Photos/2023/2023-12-14 NightShot", isDirectory: true)
        let blocked = inbox.appendingPathComponent("20231214_NightShot/nested", isDirectory: true)
        for folder in [chili, blessing, bucket, yearOnly, removed, parked, blocked] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let shot = chili.appendingPathComponent("shot.jpg")
        let note = blessing.appendingPathComponent("note.txt")
        let loose = bucket.appendingPathComponent("loose.jpg")
        let readme = yearOnly.appendingPathComponent("readme.txt")
        let shelved = removed.appendingPathComponent("x.jpg")
        let stay = blocked.appendingPathComponent("stay.jpg")
        let already = parked.appendingPathComponent("keep.jpg")
        try Data("shot".utf8).write(to: shot)
        try Data("note".utf8).write(to: note)
        try Data("loose".utf8).write(to: loose)
        try Data("readme".utf8).write(to: readme)
        try Data("shelved".utf8).write(to: shelved)
        try Data("stay".utf8).write(to: stay)
        try Data("keep".utf8).write(to: already)
        try FileDateStamp.set(shot, year: 1999, month: 3, day: 2)
        try FileDateStamp.set(loose, year: 1999, month: 3, day: 2)
        let made = try makeOrganizeBrowser(root: root)
        defer { made.gate.release() }
        let browser = made.browser
        browser.displayFolder = "Photos/Photos 2023"
        await browser.reload(media: "photo")
        XCTAssertTrue(browser.rows.isEmpty)
        XCTAssertTrue(browser.canOrganizeFirstPage())
        await browser.organizeDisplayFolder(repeating: true)
        let movedShot = root.appendingPathComponent("Photos/2023/2023-11-18 Chili Cookoff/inner/shot.jpg")
        let movedNote = root.appendingPathComponent("Photos/2023/2023-01-01 CTHD Bike Blessing/keep/note.txt")
        XCTAssertEqual(try Data(contentsOf: movedShot), Data("shot".utf8))
        XCTAssertEqual(try Data(contentsOf: movedNote), Data("note".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shot.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
        XCTAssertEqual(try Data(contentsOf: parked.appendingPathComponent("nested/stay.jpg")), Data("stay".utf8))
        XCTAssertEqual(try Data(contentsOf: already), Data("keep".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stay.path))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Photos/1999/1999-03-02/loose.jpg")), Data("loose".utf8))
        XCTAssertEqual(try Data(contentsOf: readme), Data("readme".utf8))
        XCTAssertEqual(try Data(contentsOf: shelved), Data("shelved".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/1999/1999-03-02/shot.jpg").path))
        XCTAssertEqual(browser.displayFolder, "Photos/Photos 2023")
        XCTAssertEqual(
            browser.notice,
            "Organized Photos 2023 with the first page, 1 photo. 1 went to a date folder. Moved 3 event folders into their year folders."
        )
    }

    func testOrganizeOnAnEventFolderLeavesTheFilesInsideIt() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-event-self-\(UUID().uuidString)", isDirectory: true)
        let event = root.appendingPathComponent("Photos/Photos 2023/20231118_100_PANA Chili Cookoff", isDirectory: true)
        let inner = event.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let top = event.appendingPathComponent("top.jpg")
        let shot = inner.appendingPathComponent("shot.jpg")
        try Data("top".utf8).write(to: top)
        try Data("shot".utf8).write(to: shot)
        try FileDateStamp.set(top, year: 1999, month: 3, day: 2)
        try FileDateStamp.set(shot, year: 1999, month: 3, day: 2)
        let made = try makeOrganizeBrowser(root: root)
        defer { made.gate.release() }
        let browser = made.browser
        browser.displayFolder = "Photos/Photos 2023/20231118_100_PANA Chili Cookoff"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.count, 1)
        await browser.organizeDisplayFolder(repeating: false)
        let movedTop = root.appendingPathComponent("Photos/2023/2023-11-18 Chili Cookoff/top.jpg")
        let moved = root.appendingPathComponent("Photos/2023/2023-11-18 Chili Cookoff/inner/shot.jpg")
        XCTAssertEqual(try Data(contentsOf: movedTop), Data("top".utf8))
        XCTAssertEqual(try Data(contentsOf: moved), Data("shot".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/1999/1999-03-02/top.jpg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/1999/1999-03-02/shot.jpg").path))
        XCTAssertEqual(browser.displayFolder, "Photos/2023/2023-11-18 Chili Cookoff")
        XCTAssertEqual(browser.notice, "Organize Photos 2023/20231118_100_PANA Chili Cookoff. Moved 1 event folder into its year folder.")
        await browser.organizeDisplayFolder(repeating: true)
        XCTAssertEqual(try Data(contentsOf: moved), Data("shot".utf8))
        XCTAssertEqual(browser.notice, "Organize 2023/2023-11-18 Chili Cookoff. The event folder is already in its year folder.")
        XCTAssertEqual(browser.displayFolder, "Photos/2023/2023-11-18 Chili Cookoff")
    }

    private func makeOrganizeBrowser(root: URL) throws -> (browser: LibraryBrowser, gate: MoveRescanGate) {
        let gate = MoveRescanGate()
        let script = OrganizeCatalogScript(gate: gate)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await script.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        return (browser, gate)
    }

    /// Seconds from 1904-01-01 UTC to 2010-07-17 14:21:17 UTC.
    private func datedMovie() -> Data {
        let created = Data([0xC8, 0x67, 0x6C, 0xDD])
        var payload = Data(count: 4)
        payload.append(created)
        payload.append(created)
        payload.append(contentsOf: [0x00, 0x01, 0x5F, 0x90])
        payload.append(contentsOf: [0x00, 0x07, 0xB0, 0xC0])
        return box("moov", box("mvhd", payload))
    }

    private func box(_ type: String, _ payload: Data) -> Data {
        var data = Data()
        var size = UInt32(8 + payload.count).bigEndian
        withUnsafeBytes(of: &size) { data.append(contentsOf: $0) }
        data.append(Data(type.utf8))
        data.append(payload)
        return data
    }
}

private final class OrganizeCatalogScript: @unchecked Sendable {
    let gate: MoveRescanGate
    private let lock = NSLock()
    private var pages: [String] = []
    private var full = 0

    init(gate: MoveRescanGate) {
        self.gate = gate
    }

    var pageBodies: [String] {
        lock.lock()
        defer { lock.unlock() }
        return pages
    }

    var fullRescans: Int {
        lock.lock()
        defer { lock.unlock() }
        return full
    }

    private static func bodyText(_ request: URLRequest) -> String {
        if let data = request.httpBody, let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return text
        }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1024)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: 1024)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    func send(_ request: URLRequest) async throws -> HelperResponse {
        let path = request.url?.path ?? ""
        if path == "/v1/folders/rescan-page" {
            let text = Self.bodyText(request)
            lock.lock()
            pages.append(text)
            lock.unlock()
            await gate.wait()
            let applied = Data(#"{"prefix":"Photos","runState":"completed","phase":"scanning","done":1,"total":1,"added":1,"removed":1,"applied":true}"#.utf8)
            return HelperResponse(status: 200, body: applied)
        }
        if path == "/v1/folders/rescan" {
            lock.lock()
            full += 1
            lock.unlock()
            let done = Data(#"{"prefix":"Photos","runState":"completed","phase":"removing","done":1,"total":1,"added":0,"removed":0}"#.utf8)
            return HelperResponse(status: 200, body: done)
        }
        return HelperResponse(status: 404, body: Data())
    }
}

private final class MoveRescanGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            waiters.append(continuation)
            lock.unlock()
        }
    }

    func release() {
        lock.lock()
        let pending = waiters
        waiters = []
        lock.unlock()
        for continuation in pending {
            continuation.resume()
        }
    }
}

private final class MoveRescanScript: @unchecked Sendable {
    let gate: MoveRescanGate
    var whenParked: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var posts = 0
    private var gets = 0
    private var bodies: [String] = []
    private var renames: [String] = []

    init(gate: MoveRescanGate) {
        self.gate = gate
    }

    var pageBodies: [String] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }

    var renameBodies: [String] {
        lock.lock()
        defer { lock.unlock() }
        return renames
    }

    private static func bodyText(_ request: URLRequest) -> String {
        if let data = request.httpBody, let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return text
        }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1024)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: 1024)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    func send(_ request: URLRequest) async throws -> HelperResponse {
        let path = request.url?.path ?? ""
        if path == "/v1/folders/rescan-page" {
            let text = Self.bodyText(request)
            let post: Int
            lock.lock()
            posts += 1
            post = posts
            bodies.append(text)
            lock.unlock()
            if post == 1 {
                let running = Data(#"{"prefix":"Photos","runState":"running","phase":"scanning","done":85000,"total":1870426,"added":0,"removed":0}"#.utf8)
                return HelperResponse(status: 200, body: running)
            }
            let applied = Data(#"{"prefix":"Photos","runState":"completed","phase":"scanning","done":1,"total":1,"added":1,"removed":1,"applied":true}"#.utf8)
            return HelperResponse(status: 200, body: applied)
        }
        if path == "/v1/folders/rename" {
            let text = Self.bodyText(request)
            lock.lock()
            renames.append(text)
            lock.unlock()
            return HelperResponse(status: 200, body: Data(#"{"renamed":1}"#.utf8))
        }
        if path == "/v1/folders/rescan" {
            let get: Int
            lock.lock()
            gets += 1
            get = gets
            lock.unlock()
            if get == 1 {
                whenParked?()
                await gate.wait()
                let running = Data(#"{"prefix":"Photos","runState":"running","phase":"scanning","done":85000,"total":1870426,"added":0,"removed":0}"#.utf8)
                return HelperResponse(status: 200, body: running)
            }
            let done = Data(#"{"prefix":"Photos","runState":"completed","phase":"removing","done":1870426,"total":1870426,"added":0,"removed":0}"#.utf8)
            return HelperResponse(status: 200, body: done)
        }
        if path.hasSuffix("/thumbnail") {
            return HelperResponse(status: 200, body: Data([0xFF, 0xD8, 0xFF, 0xD9]))
        }
        return HelperResponse(status: 404, body: Data())
    }
}

import XCTest
@testable import ZImager

@MainActor
final class WorkEngineTests: XCTestCase {
    func testAFullLaneRunsTheUserTaskBeforeEarlierBackgroundWork() async {
        let engine = WorkEngine()
        let holder = Gate()
        let user = Gate()
        let background = engine.submit(title: "Catalog pages", lane: .catalog, priority: .background) { _ in
            await holder.wait()
        }
        let waiting = engine.submit(title: "Later page", lane: .catalog, priority: .background) { _ in
            await user.wait()
        }
        let now = engine.submit(title: "Open photo", lane: .catalog, priority: .user) { _ in
            await user.wait()
        }
        XCTAssertEqual(engine.task(background)?.state, .running)
        XCTAssertEqual(engine.task(waiting)?.state, .queued)
        XCTAssertEqual(engine.task(now)?.state, .queued)
        holder.open()
        await waitUntil { engine.task(now)?.state == .running }
        XCTAssertEqual(engine.task(waiting)?.state, .queued)
        user.open()
        await waitUntil { engine.results.count == 3 }
        XCTAssertEqual(engine.results.map(\.title), ["Later page", "Open photo", "Catalog pages"])
        XCTAssertTrue(engine.active.isEmpty)
    }

    func testTheFileLaneKeepsTheFourthTaskQueued() async {
        let engine = WorkEngine()
        let gate = Gate()
        var ids: [UUID] = []
        for number in 0..<4 {
            ids.append(engine.submit(title: "File \(number)", lane: .file, priority: .background) { _ in
                await gate.wait()
            })
        }
        XCTAssertEqual(ids.prefix(3).compactMap { engine.task($0)?.state }, [.running, .running, .running])
        XCTAssertEqual(engine.task(ids[3])?.state, .queued)
        gate.open()
        await waitUntil { engine.active.isEmpty }
        XCTAssertEqual(engine.results.count, 4)
    }

    func testTheSameKeyRunsOneTaskAtATime() async {
        let engine = WorkEngine()
        let gate = Gate()
        let first = engine.submit(title: "Move", lane: .file, priority: .background, key: "Photos/2010") { _ in
            await gate.wait()
        }
        let second = engine.submit(title: "Organize", lane: .file, priority: .user, key: "Photos/2010") { _ in }
        XCTAssertEqual(engine.task(first)?.state, .running)
        XCTAssertEqual(engine.task(second)?.state, .queued)
        gate.open()
        await waitUntil { engine.task(second)?.state == nil }
        XCTAssertEqual(engine.results.map(\.title), ["Organize", "Move"])
    }

    func testADroppedTaskLeavesNoResult() {
        let engine = WorkEngine()
        let id = engine.begin(title: "Reading previews.", detail: "Reading previews.", lane: .file, priority: .background)
        engine.drop(id)
        XCTAssertTrue(engine.active.isEmpty)
        XCTAssertTrue(engine.results.isEmpty)
    }

    func testRecordingUsesTheCatalogLane() {
        let engine = WorkEngine()
        let meter = TouchupMeter(title: "Recording the move in the catalog.", done: 6, total: 2587, fraction: 6 / 2587)
        let id = engine.reflect(existing: nil, meter: meter, lane: .file, priority: .user)
        let task = id.flatMap { engine.task($0) }
        XCTAssertEqual(task?.lane, .catalog)
        XCTAssertEqual(task?.priority, .background)
        XCTAssertEqual(task?.done, 6)
        XCTAssertEqual(task?.total, 2587)
        XCTAssertEqual(task?.line, "Recording the move in the catalog, 6 of 2,587")
    }

    func testAMoveMeterBecomesATaskAndAClearRemovesIt() {
        let engine = WorkEngine.shared
        engine.reset()
        defer { engine.reset() }
        let model = EditorModel()
        model.moveMeter = TouchupMeter(title: "Moving 1 of 2", done: 0, total: 2, fraction: 0)
        XCTAssertEqual(engine.active.first?.title, "Moving 1 of 2")
        model.moveMeter = nil
        XCTAssertTrue(engine.active.isEmpty)
        XCTAssertTrue(engine.results.isEmpty)
    }

    private func waitUntil(_ ready: @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if ready() { return }
            await Task.yield()
        }
        XCTFail("The task list did not reach the expected state.")
    }
}

/// One signal for a queued task. `open` releases every waiter.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    func open() {
        lock.lock()
        opened = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending {
            waiter.resume()
        }
    }
}
