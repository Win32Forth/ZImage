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
        let review = root.appendingPathComponent("Photos/_Review/a.jpg")
        XCTAssertEqual(try Data(contentsOf: review), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parked.path))
        let organized = "Organized the first page, 1 photo. 1 went to Photos/_Review."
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
            try Data("a".utf8).write(to: inbox.appendingPathComponent(name))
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
        let review = root.appendingPathComponent("Photos/_Review", isDirectory: true)
        let moved = try FileManager.default.contentsOfDirectory(atPath: review.path)
        XCTAssertEqual(moved.count, count)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inbox.path), [])
        XCTAssertEqual(browser.notice, "Organized 2 pages, \(count) photos. \(count) went to Photos/_Review.")
        XCTAssertEqual(script.fullRescans, 0)
        XCTAssertFalse(browser.organizeBusy)
        let queued = LibraryActivity.load(root: root).flatMap(\.paths)
        XCTAssertTrue(queued.contains("Photos/Inbox/photo-000.jpg") || script.pageBodies.contains { $0.contains("photo-000") })
        XCTAssertTrue(queued.contains { $0.hasPrefix("Photos/_Review/") } || script.pageBodies.contains { $0.contains("Photos/_Review") || $0.contains("Photos\\/_Review") })
    }

    func testDatedVideoGoesToTheVideoFolderAndAnUndatedVideoStays() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-organize-video-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("Photos/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("a".utf8).write(to: inbox.appendingPathComponent("a.jpg"))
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
        let review = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Photos/_Review").path)
        XCTAssertEqual(review, ["a.jpg"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/2010/2010-07-17/clip.mov").path))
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
