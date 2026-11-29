import AppKit
import PDFKit
import XCTest
@testable import ZImager

@MainActor
final class LibraryGridTests: XCTestCase {
    func testGridCellsComeFromThumbnailURLAndSliderDoesNotRefetch() async throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let page = Data("""
        {"rows":[
          {"uid":"still-1","relPath":"Photos/img1.jpg","ext":"jpg","mediaClass":"image","thumbRel":".zimage/cache/thumbs/ab/still-1.jpg","phase":"thumbed","isKeeper":false,"pinned":false},
          {"uid":"pdf-1","relPath":"Photos/doc.pdf","ext":"pdf","mediaClass":"pdf","phase":"discovered","isKeeper":false,"pinned":false},
          {"uid":"mov-1","relPath":"Photos/clip.mov","ext":"mov","mediaClass":"video","phase":"discovered","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let fake = GridFakeListener()
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        fake.enqueue(.success(HelperResponse(status: 200, body: jpeg)))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-grid-\(UUID().uuidString)", isDirectory: true)
        var opened: [(URL, String)] = []
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { url, bundleID in
                opened.append((url, bundleID))
            }
        )
        await browser.reload()
        XCTAssertEqual(browser.rows.map(\.uid), ["still-1", "pdf-1", "mov-1"])
        let still = try XCTUnwrap(browser.cells["still-1"])
        let thumb = try XCTUnwrap(still.thumbnailURL)
        XCTAssertEqual(thumb.scheme, "https")
        XCTAssertFalse(thumb.isFileURL)
        XCTAssertEqual(thumb.path, "/v1/assets/still-1/thumbnail")
        XCTAssertEqual(still.imageData, jpeg)
        XCTAssertFalse(still.placeholder)
        XCTAssertEqual(fake.paths, ["/v1/assets", "/v1/assets/still-1/thumbnail"])
        XCTAssertFalse(fake.urls.contains { $0.isFileURL })

        let pdfCell = try XCTUnwrap(browser.cells["pdf-1"])
        XCTAssertTrue(pdfCell.placeholder)
        XCTAssertNil(pdfCell.thumbnailURL)
        let movCell = try XCTUnwrap(browser.cells["mov-1"])
        XCTAssertEqual(movCell.badge, "Video")
        XCTAssertTrue(movCell.placeholder)

        let requests = browser.thumbnailRequestCount
        browser.setPreviewPoints(80)
        browser.setPreviewPoints(480)
        browser.setPreviewPoints(10)
        XCTAssertEqual(browser.previewPoints, PreviewSize.minimumPoints)
        browser.setPreviewPoints(900)
        XCTAssertEqual(browser.previewPoints, PreviewSize.maximumPoints)
        XCTAssertEqual(browser.thumbnailRequestCount, requests)
        XCTAssertEqual(fake.paths, ["/v1/assets", "/v1/assets/still-1/thumbnail"])

        browser.openInEditor(try XCTUnwrap(browser.rows.first { $0.uid == "mov-1" }))
        XCTAssertTrue(opened.isEmpty)
        browser.selectedUID = "pdf-1"
        browser.openSelected()
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(opened[0].1, "com.Win32Forth.ZImager")
        XCTAssertEqual(opened[0].0.lastPathComponent, "doc.pdf")
        XCTAssertTrue(opened[0].0.isFileURL)
    }

    func testPreviewColumnCountDropsAsTheWidthShrinks() {
        let cell = PreviewSize.defaultPoints
        XCTAssertEqual(PreviewSize.columnCount(width: 720, cell: cell), 4)
        XCTAssertEqual(PreviewSize.columnCount(width: 719, cell: cell), 3)
        XCTAssertEqual(PreviewSize.columnCount(width: 544, cell: cell), 3)
        XCTAssertEqual(PreviewSize.columnCount(width: 543, cell: cell), 2)
        XCTAssertEqual(PreviewSize.columnCount(width: 192, cell: cell), 1)
        XCTAssertEqual(PreviewSize.columnCount(width: 40, cell: cell), 1)
    }

    func testPDFGridItemOpensPagePickerAndMovieDoesNot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-handoff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pdfURL = root.appendingPathComponent("Photos/page.pdf")
        let document = PDFDocument()
        let image = NSImage(size: NSSize(width: 32, height: 32))
        image.lockFocus()
        NSColor.white.set()
        NSRect(x: 0, y: 0, width: 32, height: 32).fill()
        image.unlockFocus()
        let page = try XCTUnwrap(PDFPage(image: image))
        document.insert(page, at: 0)
        XCTAssertTrue(document.write(to: pdfURL))

        var opened: [URL] = []
        let browser = LibraryBrowser(
            client: LibraryAppClient.offline(),
            libraryRoot: root,
            openFile: { url, _ in opened.append(url) }
        )
        let pdf = LibraryAsset(uid: "pdf-1", relPath: "Photos/page.pdf", ext: "pdf", mediaClass: "pdf")
        let mov = LibraryAsset(uid: "mov-1", relPath: "Photos/clip.mov", ext: "mov", mediaClass: "video")
        browser.openInEditor(mov)
        XCTAssertTrue(opened.isEmpty)
        browser.openInEditor(pdf)
        XCTAssertEqual(opened, [pdfURL])

        let editor = EditorModel()
        editor.openSecurityScopedFile(at: pdfURL)
        XCTAssertTrue(editor.showsPDFPicker)
        XCTAssertNotNil(editor.pdfDocument)

        let movURL = root.appendingPathComponent("Photos/clip.mov")
        try Data().write(to: movURL)
        let movieEditor = EditorModel()
        movieEditor.openSecurityScopedFile(at: movURL)
        XCTAssertFalse(movieEditor.showsPDFPicker)
    }

    func testSandboxPreferencesRestoreTheHelperHostAndFolder() throws {
        let suite = "com.Win32Forth.ZImageLibrary.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-container-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plist = folder.appendingPathComponent("com.Win32Forth.ZImageLibrary.plist")
        let bookmark = Data("bookmark".utf8)
        let stored: [String: Any] = [
            LibraryAppClient.hostDefaultsKey: "192.168.1.147",
            LibraryFolderBookmark.defaultsKey: bookmark,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: stored, format: .binary, options: 0)
        try data.write(to: plist)
        SandboxPreferenceImport.adopt(into: defaults, containerPlist: plist)
        XCTAssertEqual(defaults.string(forKey: LibraryAppClient.hostDefaultsKey), "192.168.1.147")
        XCTAssertEqual(defaults.data(forKey: LibraryFolderBookmark.defaultsKey), bookmark)
        defaults.set("10.0.0.8", forKey: LibraryAppClient.hostDefaultsKey)
        SandboxPreferenceImport.adopt(into: defaults, containerPlist: plist)
        XCTAssertEqual(defaults.string(forKey: LibraryAppClient.hostDefaultsKey), "10.0.0.8")
        defaults.removeObject(forKey: LibraryAppClient.hostDefaultsKey)
        defaults.set(Data("servers".utf8), forKey: HelperServerList.serversKey)
        SandboxPreferenceImport.adopt(into: defaults, containerPlist: plist)
        XCTAssertNil(defaults.string(forKey: LibraryAppClient.hostDefaultsKey))
    }

    func testShareBookmarkRoundTripAndSidebarOmitsDuplicates() throws {
        XCTAssertEqual(LibrarySidebar.items, ["Photos", "Review", "Duplicates"])
        XCTAssertFalse(LibrarySidebar.items.contains("_Duplicates"))
        let suite = "com.Win32Forth.ZImageLibrary.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(LibraryFolderBookmark.resolve(defaults: defaults))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try LibraryFolderBookmark.store(folder, defaults: defaults)
        let resolved = try XCTUnwrap(LibraryFolderBookmark.resolve(defaults: defaults))
        XCTAssertEqual(resolved.standardizedFileURL.path, folder.standardizedFileURL.path)
    }

    func testSmbMountResolvesThroughTheLocalHostname() throws {
        XCTAssertEqual(
            LibraryPairing.mountHost(fromMountSource: "//win32forth@DS423._smb._tcp.local/BackupData"),
            "DS423._smb._tcp.local"
        )
        XCTAssertEqual(
            LibraryPairing.mountHost(fromMountSource: "smb://win32forth@DS423._smb._tcp.local/BackupData"),
            "DS423._smb._tcp.local"
        )
        var asked: [String] = []
        let address = try LibraryPairing.firstIPv4(mountHost: "DS423._smb._tcp.local") { name in
            asked.append(name)
            if name == "DS423.local" { return "192.168.1.147" }
            throw HelperError.notIPv4
        }
        XCTAssertEqual(address, "192.168.1.147")
        XCTAssertEqual(asked, ["DS423._smb._tcp.local", "DS423.local"])
        XCTAssertThrowsError(try LibraryPairing.firstIPv4(mountHost: "DS423._smb._tcp.local") { _ in
            throw HelperError.notIPv4
        }) { error in
            XCTAssertEqual(error as? HelperError, .notIPv4)
        }
    }

    func testPairingFileIsClaimedBeforeTheStoredToken() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-pair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".zimage"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("from-file\n".utf8).write(to: root.appendingPathComponent(".zimage/PAIRING-TOKEN"))
        try Data("from-auth\n".utf8).write(to: root.appendingPathComponent(".zimage/auth.token"))
        let material = try LibraryPairing.material(inLibraryRoot: root)
        XCTAssertEqual(material.token, "from-file")
        XCTAssertTrue(material.fromPairingFile)
        try FileManager.default.removeItem(at: root.appendingPathComponent(".zimage/PAIRING-TOKEN"))
        let stored = try LibraryPairing.material(inLibraryRoot: root)
        XCTAssertEqual(stored.token, "from-auth")
        XCTAssertFalse(stored.fromPairingFile)
    }

    func testConnectSwitchesTheGridToThePairedHelper() async throws {
        let browser = LibraryBrowser(
            client: LibraryAppClient.offline(),
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        await browser.reload()
        XCTAssertTrue(browser.session.isEmptyOffline)
        let page = Data(#"{"rows":[{"uid":"still-1","relPath":"Photos/img1.jpg","ext":"jpg","mediaClass":"image","thumbRel":".zimage/cache/thumbs/ab/still-1.jpg"}],"nextCursor":""}"#.utf8)
        let fake = GridFakeListener()
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        fake.enqueue(.success(HelperResponse(status: 200, body: Data([0xFF, 0xD8]))))
        browser.connect(HelperClient(credentials: HelperCredentials(host: "192.168.1.147", pin: Data([2]), token: "t")) { request in
            try await fake.send(request)
        })
        await browser.reload()
        XCTAssertEqual(browser.rows.map(\.uid), ["still-1"])
        XCTAssertEqual(fake.paths, ["/v1/assets", "/v1/assets/still-1/thumbnail"])
        XCTAssertNil(browser.notice)
    }

    func testVisibleFolderGetsAPreviewBeforeTheRestOfTheQueue() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-preview-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = photos.appendingPathComponent("first.jpg")
        let second = photos.appendingPathComponent("second.jpg")
        try Self.writeTinyJPEG(to: first)
        try Self.writeTinyJPEG(to: second)
        let page = Data("""
        {"rows":[
          {"uid":"aa-first","relPath":"Photos/2026/first.jpg","ext":"jpg","mediaClass":"image","phase":"discovered","isKeeper":false,"pinned":false},
          {"uid":"bb-second","relPath":"Photos/2026/second.jpg","ext":"jpg","mediaClass":"image","phase":"discovered","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        fake.enqueue(.success(HelperResponse(status: 200, body: Data(#"{"rows":[],"nextCursor":""}"#.utf8))))
        await browser.reload(media: "photo")
        fake.enqueue(.success(HelperResponse(status: 200, body: Data("{}".utf8))))
        fake.enqueue(.success(HelperResponse(status: 200, body: Data([0xFF, 0xD8]))))
        let made = await browser.previewVisibleOne()
        XCTAssertTrue(made)
        XCTAssertEqual(fake.paths, ["/v1/assets", "/v1/assets", "/v1/assets/aa-first/facts", "/v1/assets/aa-first/thumbnail"])
        XCTAssertEqual(browser.rows[0].thumbRel, ".zimage/cache/thumbs/aa/aa-first.jpg")
        XCTAssertNil(browser.rows[1].thumbRel)
        XCTAssertNotNil(browser.cells["aa-first"]?.imageData)
    }

    func testAStoredPreviewShowsBeforeTheCatalogRecordsIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-cached-preview-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let cache = root.appendingPathComponent(".zimage/cache/thumbs/aa/aa-first.jpg")
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: cache)
        let page = Data("""
        {"rows":[
          {"uid":"aa-first","relPath":"Photos/2026/first.jpg","ext":"jpg","mediaClass":"image","phase":"discovered","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        fake.enqueue(.success(HelperResponse(status: 200, body: Data(#"{"rows":[],"nextCursor":""}"#.utf8))))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.cells["aa-first"]?.imageData, jpeg)
        XCTAssertEqual(browser.cells["aa-first"]?.placeholder, false)
        XCTAssertNil(browser.rows[0].thumbRel)
        XCTAssertFalse(browser.awaitsPreviews)
        XCTAssertEqual(browser.thumbnailRequestCount, 0)
        XCTAssertEqual(fake.paths, ["/v1/assets", "/v1/assets"])
    }

    func testThePageShowsAPreviewWhileTheCatalogStoreIsBusy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-preview-first-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyJPEG(to: photos.appendingPathComponent("first.jpg"))
        let page = Data("""
        {"rows":[
          {"uid":"aa-first","relPath":"Photos/2026/first.jpg","ext":"jpg","mediaClass":"image","phase":"discovered","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let empty = Data(#"{"rows":[],"nextCursor":""}"#.utf8)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                if request.url?.path.hasSuffix("/facts") == true {
                    try await Task.sleep(for: .seconds(8))
                    return HelperResponse(status: 200, body: Data("{}".utf8))
                }
                let body = request.url?.path == "/v1/assets" && request.url?.query?.contains("cursor") != true ? page : empty
                return HelperResponse(status: 200, body: body)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        await browser.reload(media: "photo")
        let started = Date()
        let shown = await browser.previewVisibleBatch()
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(shown, 1)
        XCTAssertNotNil(browser.cells["aa-first"]?.imageData)
        XCTAssertEqual(browser.cells["aa-first"]?.placeholder, false)
        XCTAssertNil(browser.rows[0].thumbRel)
        XCTAssertFalse(browser.awaitsPreviews)
    }

    func testBuildPreviewsStoresOnlyPhotosThatHaveNone() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-build-server-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyJPEG(to: photos.appendingPathComponent("kept.jpg"))
        try Self.writeTinyJPEG(to: photos.appendingPathComponent("missing.jpg"))
        try Self.writeTinyJPEG(to: photos.appendingPathComponent("failed.jpg"))
        let page = Data("""
        {"rows":[
          {"uid":"aa-kept","relPath":"Photos/2026/kept.jpg","ext":"jpg","mediaClass":"image","phase":"thumbed","thumbRel":".zimage/cache/thumbs/aa/aa-kept.jpg","isKeeper":false,"pinned":false},
          {"uid":"bb-missing","relPath":"Photos/2026/missing.jpg","ext":"jpg","mediaClass":"image","phase":"discovered","isKeeper":false,"pinned":false},
          {"uid":"cc-failed","relPath":"Photos/2026/failed.jpg","ext":"jpg","mediaClass":"image","phase":"discovered","decodeSupport":"failed","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let empty = Data(#"{"rows":[],"nextCursor":""}"#.utf8)
        let box = BuildPreviewReplies(page: page, empty: empty)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                box.reply(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid).sorted(), ["aa-kept", "bb-missing", "cc-failed"])

        browser.nameFilter = "lisa"
        await browser.buildMissingFolderPreviews()
        XCTAssertEqual(browser.folderPreviewBuildNote, FolderPreviewBuild.filterNote)
        XCTAssertTrue(box.facts.isEmpty)

        browser.nameFilter = ""
        await browser.buildMissingFolderPreviews()
        XCTAssertEqual(Set(box.facts), [
            "/v1/assets/bb-missing/facts",
            "/v1/assets/cc-failed/facts",
        ])
        XCTAssertEqual(browser.rows.first { $0.uid == "bb-missing" }?.thumbRel, ".zimage/cache/thumbs/bb/bb-missing.jpg")
        XCTAssertEqual(browser.rows.first { $0.uid == "cc-failed" }?.thumbRel, ".zimage/cache/thumbs/cc/cc-failed.jpg")
        XCTAssertEqual(browser.rows.first { $0.uid == "aa-kept" }?.thumbRel, ".zimage/cache/thumbs/aa/aa-kept.jpg")
        XCTAssertNotNil(browser.cells["bb-missing"]?.imageData)
        XCTAssertNotNil(browser.cells["cc-failed"]?.imageData)
        XCTAssertEqual(browser.folderPreviewBuildNote, "Built 2 previews.")
        XCTAssertFalse(browser.folderPreviewBuildBusy)

        let sent = box.facts.count
        await browser.buildMissingFolderPreviews()
        XCTAssertEqual(box.facts.count, sent)
        XCTAssertEqual(browser.folderPreviewBuildNote, "Every photo in this folder already has a preview.")
    }

    private static func writeTinyJPEG(to url: URL) throws {
        let image = NSImage(size: NSSize(width: 8, height: 8))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .jpeg, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url)
    }

    func testBlankSquaresWaitForPreviewsAndOversizedFilesStayEmpty() async throws {
        let waiting = Data("""
        {"rows":[
          {"uid":"soon","relPath":"Photos/soon.jpg","ext":"jpg","mediaClass":"image","phase":"discovered","isKeeper":false,"pinned":false},
          {"uid":"retry","relPath":"Photos/retry.jpg","ext":"jpg","mediaClass":"image","phase":"discovered","decodeSupport":"unknown","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let settled = Data("""
        {"rows":[
          {"uid":"huge","relPath":"Photos/huge.jpg","ext":"jpg","mediaClass":"image","phase":"discovered","decodeSupport":"needs_mac","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                let body = request.url?.path == "/v1/assets" ? waiting : Data()
                return HelperResponse(status: 200, body: body)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        await browser.reload()
        XCTAssertTrue(browser.awaitsPreviews)
        XCTAssertEqual(browser.previewStatus, "Reduced previews are still being written. These squares fill in as each one is stored.")
        XCTAssertNil(browser.cells["soon"]?.badge)
        XCTAssertNil(browser.cells["retry"]?.badge)
        XCTAssertTrue(browser.cells["soon"]?.placeholder == true)

        let settledBrowser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { _ in
                HelperResponse(status: 200, body: settled)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        await settledBrowser.reload()
        XCTAssertFalse(settledBrowser.awaitsPreviews)
        XCTAssertEqual(settledBrowser.previewStatus, "Some photos are over 32 million pixels or could not be reduced. Those squares stay empty.")
        XCTAssertEqual(settledBrowser.cells["huge"]?.badge, "No preview")
        XCTAssertEqual(settledBrowser.thumbnailRequestCount, 0)
    }

    func testContextMenuPutsZImageFirstAndShowsDecimalMegabytes() throws {
        XCTAssertEqual(LibraryItemMenu.commandOrder, ["Open with ZImage", "Show in Finder", "Open With"])
        XCTAssertEqual(LibraryItemMenu.videoCommandOrder, ["Open with QuickTime Player", "Show in Finder", "Open With"])
        XCTAssertEqual(LibraryItemMenu.captureLabel(nil), "No date")
        XCTAssertEqual(LibraryItemMenu.captureLabel("1964"), "1964")
        XCTAssertEqual(LibraryItemMenu.captureLabel("2020-05-01T12:00:00Z"), "2020-05-01")
        let minnesota = "Photos/2010/20100714_27 Minnisota trip/20100717_100SSCAM day 4/SDC13577.MP4"
        XCTAssertEqual(PathCapture.day(in: minnesota), "2010-07-17")
        XCTAssertEqual(PathCapture.lines(for: minnesota), ["Path date 2010-07-17"])
        XCTAssertEqual(LibraryItemMenu.videoCaption(captureTime: nil, relPath: minnesota), "2010-07-17")
        XCTAssertEqual(LibraryItemMenu.videoCaption(captureTime: "2011-01-02T00:00:00Z", relPath: minnesota), "2011-01-02")
        XCTAssertEqual(LibraryItemMenu.videoCaption(captureTime: nil, relPath: "Photos/2010/clip.mp4"), "2010")
        XCTAssertEqual(LibraryItemMenu.videoCaption(captureTime: nil, relPath: "Photos/clip.mp4"), "No date")
        XCTAssertEqual(LibraryItemMenu.sizeLabel(bytes: 2_500_000), "2.5 MB")
        XCTAssertEqual(LibraryItemMenu.sizeLabel(bytes: 0), "0.0 MB")
        XCTAssertEqual(LibraryItemMenu.sizeLabel(bytes: nil), LibraryItemMenu.sizeUnavailable)

        let zimage = URL(fileURLWithPath: "/Applications/ZImage.app")
        let preview = URL(fileURLWithPath: "/System/Applications/Preview.app")
        let targets = LibraryItemMenu.applications(
            zimage: zimage,
            others: [preview, zimage, preview]
        ) { url in
            url.deletingPathExtension().lastPathComponent
        }
        XCTAssertEqual(targets.map(\.name), ["ZImage", "Preview"])
        XCTAssertEqual(targets.map(\.isZImage), [true, false])
        let quickTime = URL(fileURLWithPath: "/System/Applications/QuickTime Player.app")
        let vlc = URL(fileURLWithPath: "/Applications/VLC.app")
        let videoTargets = LibraryItemMenu.videoApplications(
            quickTime: quickTime,
            others: [zimage, vlc, quickTime],
            editor: zimage
        ) { url in
            url.deletingPathExtension().lastPathComponent
        }
        XCTAssertEqual(videoTargets.map(\.name), ["QuickTime Player", "VLC"])
        XCTAssertEqual(videoTargets.map(\.isZImage), [false, false])

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-menu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Photos/still.jpg")
        try Data(count: 1_500_000).write(to: file)
        let browser = LibraryBrowser(
            client: LibraryAppClient.offline(),
            libraryRoot: root,
            openFile: { _, _ in }
        )
        let asset = LibraryAsset(uid: "still", relPath: "Photos/still.jpg", ext: "jpg", mediaClass: "image")
        XCTAssertEqual(browser.fileURL(for: asset), file)
        XCTAssertEqual(browser.sizeLabel(for: asset), "1.5 MB")
        let video = LibraryAsset(uid: "clip", relPath: "Photos/clip.mov", ext: "mov", mediaClass: "video")
        XCTAssertFalse(browser.canOpenInEditor(video))
        XCTAssertTrue(browser.canOpenInEditor(asset))
        let mov = root.appendingPathComponent("Photos/clip.mov")
        try Data(count: 8).write(to: mov)
        var played: [URL] = []
        var edited: [URL] = []
        browser.openVideo = { played.append($0) }
        browser.openFile = { url, _ in edited.append(url) }
        browser.openPrimary(video)
        XCTAssertEqual(played, [mov])
        XCTAssertTrue(edited.isEmpty)
        browser.openPrimary(asset)
        XCTAssertEqual(edited, [file])
        XCTAssertEqual(played.count, 1)
        let webm = LibraryAsset(uid: "webm", relPath: "Photos/clip.webm", ext: "webm", mediaClass: "other")
        XCTAssertTrue(browser.isVideo(webm))
    }

    func testVideoListSortsByDateAndPhotosOmitVideos() async throws {
        let page = Data("""
        {"rows":[
          {"uid":"later","relPath":"Photos/later.mp4","ext":"mp4","mediaClass":"video","captureTime":"2020-05-01T12:00:00Z","isKeeper":false,"pinned":false},
          {"uid":"still","relPath":"Photos/a.jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false},
          {"uid":"earlier","relPath":"Photos/earlier.mov","ext":"mov","mediaClass":"video","captureTime":"2014-07-04T15:30:00Z","isKeeper":false,"pinned":false},
          {"uid":"undated","relPath":"Photos/none.mov","ext":"mov","mediaClass":"video","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        let empty = Data(#"{"rows":[],"nextCursor":""}"#.utf8)
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        await browser.reload(media: "video")
        XCTAssertEqual(browser.rows.map(\.uid), ["earlier", "later", "undated"])
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["still"])
        XCTAssertEqual(queryValue("media", fake.urls[0]), "video")
        XCTAssertEqual(queryValue("q", fake.urls[0]), "Photos/")
        XCTAssertEqual(queryValue("media", fake.urls[1]), "photo")
        XCTAssertEqual(queryValue("q", fake.urls[1]), "Photos/")
        XCTAssertEqual(queryValue("media", fake.urls[2]), "video")
        browser.displayFolder = "Photos/2026"
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        await browser.reload(media: "photo")
        XCTAssertEqual(queryValue("media", fake.urls[3]), "photo")
        XCTAssertEqual(queryValue("q", fake.urls[3]), "Photos/2026/")
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        await browser.reload(media: "video")
        XCTAssertEqual(queryValue("media", fake.urls[5]), "video")
        XCTAssertEqual(queryValue("q", fake.urls[5]), "Photos/2026/")
    }

    func testNameFilterIsSentWithTheDisplayedFolder() async throws {
        let page = Data(#"{"rows":[],"nextCursor":""}"#.utf8)
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        browser.nameQuery = " Red "
        browser.applyNameFilter()
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.nameFilter, "Red")
        XCTAssertEqual(queryValue("q", fake.urls[0]), "Photos/2026/")
        XCTAssertEqual(queryValue("name", fake.urls[0]), "Red")
        XCTAssertEqual(queryValue("media", fake.urls[0]), "photo")
        XCTAssertEqual(queryValue("name", fake.urls[1]), "Red")
        XCTAssertEqual(queryValue("media", fake.urls[1]), "video")
        browser.clearNameFilter()
        XCTAssertEqual(browser.nameQuery, "")
        XCTAssertEqual(browser.nameFilter, "")
    }

    func testNameFilterReadsPagesAfterTheFirstTwoHundred() async throws {
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        func row(_ uid: String, _ path: String, _ ext: String, _ kind: String) -> String {
            #"{"uid":"\#(uid)","relPath":"\#(path)","ext":"\#(ext)","mediaClass":"\#(kind)","isKeeper":false,"pinned":false}"#
        }
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        browser.nameQuery = "Red"
        browser.applyNameFilter()
        fake.enqueue(.success(HelperResponse(status: 200, body: page(
            [
                row("stored", "Photos/Stored/keep.jpg", "jpg", "image"),
                row("other", "Photos/2026/portrait.jpg", "jpg", "image"),
            ].joined(separator: ","),
            cursor: "200"
        ))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(
            [
                row("redeye", "Photos/2026/Red eye test.jpg", "jpg", "image"),
                row("redtwo", "Photos/2026/red-eye-2.jpg", "jpg", "image"),
            ].joined(separator: ","),
            cursor: ""
        ))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(
            [
                row("redclip", "Photos/2026/red-eye.mov", "mov", "video"),
                row("clip", "Photos/2026/clip.mov", "mov", "video"),
            ].joined(separator: ","),
            cursor: ""
        ))))
        await browser.reload(media: "photo")
        XCTAssertEqual(Set(browser.rows.map(\.uid)), ["redeye", "redtwo", "redclip"])
        XCTAssertEqual(fake.urls.count, 3)
        XCTAssertEqual(queryValue("name", fake.urls[0]), "Red")
        XCTAssertNil(queryValue("cursor", fake.urls[0]))
        XCTAssertEqual(queryValue("cursor", fake.urls[1]), "200")
        XCTAssertEqual(queryValue("media", fake.urls[1]), "photo")
        XCTAssertEqual(queryValue("media", fake.urls[2]), "video")
        XCTAssertNil(browser.notice)
        XCTAssertFalse(browser.showsFolderPager)

        browser.clearNameFilter()
        fake.enqueue(.success(HelperResponse(status: 200, body: page(
            row("portrait", "Photos/2026/portrait.jpg", "jpg", "image"),
            cursor: "999"
        ))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertEqual(fake.urls.count, 6)
        XCTAssertNil(queryValue("cursor", fake.urls[3]))
        XCTAssertEqual(queryValue("cursor", fake.urls[4]), "999")
        XCTAssertEqual(queryValue("media", fake.urls[5]), "video")
        XCTAssertEqual(browser.rows.map(\.uid), ["portrait"])
        XCTAssertFalse(browser.showsFolderPager)
    }

    func testServerFolderPagerStepsThroughPhotosPastTwoHundred() async throws {
        func row(_ uid: String, _ path: String, _ ext: String, _ kind: String) -> String {
            #"{"uid":"\#(uid)","relPath":"\#(path)","ext":"\#(ext)","mediaClass":"\#(kind)","isKeeper":false,"pinned":false}"#
        }
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        let first = (0..<200).map {
            row(String(format: "p%03d", $0), String(format: "Photos/p%03d.jpg", $0), "jpg", "image")
        }.joined(separator: ",")
        let tail = row("p200", "Photos/p200.jpg", "jpg", "image")
        let clip = row("clip", "Photos/zzz.mp4", "mp4", "video")
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        fake.enqueue(.success(HelperResponse(status: 200, body: page(first, cursor: "c1"))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(tail, cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(clip, cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.folderPhotoTotal, 201)
        XCTAssertTrue(browser.showsFolderPager)
        XCTAssertEqual(browser.folderPagerTitle, "201 photos")
        XCTAssertEqual(browser.folderPagerRange, "1\u{2013}200 of 201")
        XCTAssertFalse(browser.folderPageCanGoBack)
        XCTAssertTrue(browser.folderPageCanGoForward)
        XCTAssertEqual(browser.rows.count, 201)
        XCTAssertEqual(browser.rows.first?.uid, "p000")
        XCTAssertEqual(browser.rows.last?.uid, "clip")
        XCTAssertEqual(fake.urls.count, 3)
        XCTAssertNil(queryValue("cursor", fake.urls[0]))
        XCTAssertEqual(queryValue("cursor", fake.urls[1]), "c1")
        XCTAssertEqual(queryValue("media", fake.urls[2]), "video")

        await browser.showNextFolderPage()
        XCTAssertEqual(browser.rows.map(\.uid), ["p200"])
        XCTAssertEqual(browser.folderPagerRange, "201\u{2013}201 of 201")
        XCTAssertTrue(browser.folderPageCanGoBack)
        XCTAssertFalse(browser.folderPageCanGoForward)
        XCTAssertEqual(fake.urls.count, 3)

        await browser.showLastFolderPage()
        XCTAssertEqual(browser.rows.map(\.uid), ["p200"])
        await browser.showFirstFolderPage()
        XCTAssertEqual(browser.rows.count, 201)
        XCTAssertEqual(browser.rows.last?.uid, "clip")
        await browser.showNextFolderPage()
        await browser.showPreviousFolderPage()
        XCTAssertEqual(browser.rows.first?.uid, "p000")
        XCTAssertEqual(fake.urls.count, 3)

        let before = fake.urls.count
        fake.enqueue(.success(HelperResponse(status: 200, body: page(first, cursor: "c1"))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(clip, cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertEqual(fake.urls.count, before + 2)
        XCTAssertNil(queryValue("cursor", fake.urls[before]))
        XCTAssertEqual(queryValue("media", fake.urls[before + 1]), "video")
        XCTAssertEqual(browser.rows.count, 201)
        XCTAssertEqual(browser.folderPhotoTotal, 201)
        XCTAssertEqual(browser.rows.last?.uid, "clip")

        await browser.showNextFolderPage()
        fake.enqueue(.success(HelperResponse(status: 200, body: page(tail, cursor: ""))))
        await browser.reload(media: "photo")
        let refreshed = fake.urls[fake.urls.count - 1]
        XCTAssertEqual(queryValue("media", refreshed), "photo")
        XCTAssertEqual(queryValue("cursor", refreshed), "c1")
        XCTAssertEqual(browser.rows.map(\.uid), ["p200"])
        XCTAssertEqual(fake.urls.count, before + 3)
    }

    func testLaterFolderPageKeepsPreviewsThatWereAlreadyMade() async throws {
        func row(_ uid: String) -> String {
            #"{"uid":"\#(uid)","relPath":"Photos/\#(uid).jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}"#
        }
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-page-preview-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyJPEG(to: photos.appendingPathComponent("p000.jpg"))
        try Self.writeTinyJPEG(to: photos.appendingPathComponent("p200.jpg"))
        let first = (0..<200).map { row(String(format: "p%03d", $0)) }.joined(separator: ",")
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        fake.enqueue(.success(HelperResponse(status: 200, body: page(first, cursor: "c1"))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(row("p200"), cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        await browser.reload(media: "photo")
        fake.enqueue(.success(HelperResponse(status: 200, body: Data("{}".utf8))))
        fake.enqueue(.success(HelperResponse(status: 200, body: Data([0xFF, 0xD8]))))
        let firstPreview = await browser.previewVisibleOne()
        XCTAssertTrue(firstPreview)
        XCTAssertNotNil(browser.rows.first { $0.uid == "p000" }?.thumbRel)

        await browser.showNextFolderPage()
        XCTAssertTrue(browser.awaitsPreviews)
        XCTAssertEqual(browser.rows.map(\.uid), ["p200"])
        fake.enqueue(.success(HelperResponse(status: 200, body: Data("{}".utf8))))
        fake.enqueue(.success(HelperResponse(status: 200, body: Data([0xFF, 0xD8]))))
        let secondPreview = await browser.previewVisibleOne()
        XCTAssertTrue(secondPreview)
        XCTAssertNotNil(browser.rows.first { $0.uid == "p200" }?.thumbRel)

        await browser.showFirstFolderPage()
        XCTAssertNotNil(browser.rows.first { $0.uid == "p000" }?.thumbRel)
        await browser.showNextFolderPage()
        XCTAssertNotNil(browser.rows.first { $0.uid == "p200" }?.thumbRel)
        XCTAssertFalse(browser.awaitsPreviews)
    }

    func testALaterPageIsNotScannedUntilItIsShown() async throws {
        func row(_ uid: String) -> String {
            #"{"uid":"\#(uid)","relPath":"Photos/\#(uid).jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}"#
        }
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-folder-rest-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyJPEG(to: photos.appendingPathComponent("p200.jpg"))
        let first = (0..<200).map { row(String(format: "p%03d", $0)) }.joined(separator: ",")
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        fake.enqueue(.success(HelperResponse(status: 200, body: page(first, cursor: "c1"))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(row("p200"), cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.folderPage, 0)
        XCTAssertEqual(browser.rows.first?.uid, "p000")
        fake.enqueue(.success(HelperResponse(status: 200, body: Data("{}".utf8))))
        fake.enqueue(.success(HelperResponse(status: 200, body: Data([0xFF, 0xD8]))))
        let made = await browser.previewNextFolderStill()
        let offscreen = await browser.previewOffscreenBatch()
        XCTAssertFalse(made)
        XCTAssertEqual(offscreen, 0)
        XCTAssertEqual(browser.folderPage, 0)
        XCTAssertEqual(browser.rows.first?.uid, "p000")
        XCTAssertNil(browser.rows.first { $0.uid == "p000" }?.thumbRel)
        XCTAssertTrue(browser.awaitsPreviews)
        await browser.showNextFolderPage()
        XCTAssertEqual(browser.rows.map(\.uid), ["p200"])
        XCTAssertNil(browser.rows.first?.thumbRel)
        XCTAssertTrue(browser.awaitsPreviews)
        XCTAssertNotEqual(browser.previewStatus, "Making previews for the rest of this folder.")
    }

    func testServerFolderOfExactlyTwoHundredHidesThePager() async throws {
        func row(_ index: Int) -> String {
            let uid = String(format: "p%03d", index)
            return #"{"uid":"\#(uid)","relPath":"Photos/\#(uid).jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}"#
        }
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        let full = (0..<200).map(row).joined(separator: ",")
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        fake.enqueue(.success(HelperResponse(status: 200, body: page(full, cursor: "c1"))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.folderPhotoTotal, 200)
        XCTAssertFalse(browser.showsFolderPager)
        XCTAssertEqual(browser.rows.count, 200)
        XCTAssertEqual(fake.urls.count, 3)
        XCTAssertEqual(queryValue("cursor", fake.urls[1]), "c1")
        XCTAssertEqual(queryValue("media", fake.urls[2]), "video")
        await browser.showNextFolderPage()
        await browser.showLastFolderPage()
        XCTAssertEqual(browser.rows.count, 200)
        XCTAssertFalse(browser.folderPageCanGoForward)
        XCTAssertEqual(fake.urls.count, 3)
    }

    func testFolderTreeListsDirectoriesOnly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-tree-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("2026/day"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("2024"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: photos.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        try Data([0xFF]).write(to: photos.appendingPathComponent("note.jpg"))
        try Data([0xFF]).write(to: photos.appendingPathComponent("2026/day/a.jpg"))
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(
            LibraryFolderScan.childFolders(libraryRoot: root, parent: "Photos").map(\.name),
            ["2024", "2026"]
        )
        XCTAssertEqual(
            LibraryFolderScan.childFolders(libraryRoot: root, parent: "Photos/2026").map(\.rel),
            ["Photos/2026/day"]
        )
        XCTAssertEqual(LibraryFolderScan.childFolders(libraryRoot: root, parent: "Photos/2026/day"), [])
        let lowerRoot = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-tree-lower-\(UUID().uuidString)", isDirectory: true)
        let lowerPhotos = lowerRoot.appendingPathComponent("photos", isDirectory: true)
        try FileManager.default.createDirectory(at: lowerPhotos.appendingPathComponent("1998"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: lowerRoot) }
        XCTAssertEqual(
            LibraryFolderScan.childFolders(libraryRoot: lowerRoot, parent: "Photos").map(\.rel),
            ["Photos/1998"]
        )
    }

    func testDisplayFolderStaysInsidePhotos() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-display-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("2026"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("_Duplicates").appendingPathComponent("ab"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(DisplayFolder.prefix(selected: photos, libraryRoot: root), "Photos")
        XCTAssertEqual(
            DisplayFolder.prefix(selected: photos.appendingPathComponent("2026"), libraryRoot: root),
            "Photos/2026"
        )
        XCTAssertEqual(
            DisplayFolder.prefix(selected: photos.appendingPathComponent("_Duplicates").appendingPathComponent("ab"), libraryRoot: root),
            "Photos/_Duplicates/ab"
        )
        XCTAssertNil(DisplayFolder.prefix(selected: root, libraryRoot: root))
        XCTAssertNil(DisplayFolder.prefix(selected: root.appendingPathComponent("Audio"), libraryRoot: root))
        let lower = URL(fileURLWithPath: "/Volumes/BackupData124/photos/1998")
        XCTAssertEqual(
            DisplayFolder.prefix(selected: lower, libraryRoot: URL(fileURLWithPath: "/Volumes/BackupData124")),
            "Photos/1998"
        )
        XCTAssertEqual(DisplayFolder.needle("Photos"), "Photos/")
        XCTAssertEqual(DisplayFolder.needle("Photos/2026"), "Photos/2026/")
        XCTAssertNil(DisplayFolder.needle("Audio"))
        XCTAssertNil(DisplayFolder.needle("Photos/../Audio"))
        XCTAssertEqual(LibrarySidebar.sectionAfterTreePick("Videos"), "Photos")
        XCTAssertEqual(LibrarySidebar.media(for: "Videos"), "photo")
        XCTAssertEqual(LibrarySidebar.sectionAfterTreePick("Photos"), "Photos")
        XCTAssertEqual(LibrarySidebar.sectionAfterTreePick("Review"), "Photos")
        XCTAssertEqual(LibrarySidebar.sectionAfterTreePick("Duplicates"), "Photos")
    }

    func testReorgFolderPickerKeepsAPhotosPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-reorg-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("2025", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("_Duplicates", isDirectory: true).appendingPathComponent("ab", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Audio", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(
            ReorgFolder.prefix(selected: photos.appendingPathComponent("2025", isDirectory: true), libraryRoot: root),
            "Photos/2025"
        )
        XCTAssertEqual(ReorgFolder.prefix(selected: photos, libraryRoot: root), "Photos")
        XCTAssertNil(ReorgFolder.prefix(selected: root.appendingPathComponent("Audio"), libraryRoot: root))
        XCTAssertNil(ReorgFolder.prefix(selected: photos.appendingPathComponent("_Duplicates").appendingPathComponent("ab"), libraryRoot: root))
        XCTAssertNil(ReorgFolder.prefix(selected: root, libraryRoot: root))
        XCTAssertEqual(ReorgCopy.outsidePhotos, "The plan prefix must be Photos or a folder inside it.")
    }

    func testChangedFolderDoesNotStartTheOldPlan() async throws {
        let status = Data("""
        {"reorgSafeToReboot":true,"runState":"plan_ready","phase":"Photos","pauseRequested":false,"move":3,"alreadyPlaced":1,"park":0,"leave":2,"cacheBytes":10,"rssBytes":1,"lastRecovery":"none"}
        """.utf8)
        let fake = GridFakeListener()
        fake.enqueue(.success(HelperResponse(status: 200, body: status)))
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        await browser.loadReorg()
        browser.reorgPrefix = "Photos/2025"
        browser.reorgPrefixChanged(from: "Photos", to: "Photos/2025")
        await browser.startReorg()
        XCTAssertEqual(browser.reorgNotice, ReorgCopy.startNeedsPlan(typed: "Photos/2025", saved: "Photos"))
        XCTAssertNil(browser.reorgPending)
        XCTAssertEqual(fake.paths, ["/v1/reorg/status"])
    }

    func testPlanTimeoutNamesTheWaitAndStartShowsTheCopy() async throws {
        let planning = Data("""
        {"reorgSafeToReboot":true,"runState":"planning","phase":"Photos","pauseRequested":false,"move":4,"alreadyPlaced":1,"park":2,"leave":0,"counting":true,"cacheBytes":0,"rssBytes":0,"lastRecovery":"none"}
        """.utf8)
        let running = Data("""
        {"reorgSafeToReboot":false,"runState":"running","phase":"Photos","pauseRequested":false,"move":3,"alreadyPlaced":1,"park":0,"leave":2,"cacheBytes":10,"rssBytes":1,"lastRecovery":"none"}
        """.utf8)
        let ready = Data("""
        {"reorgSafeToReboot":true,"runState":"plan_ready","phase":"Photos","pauseRequested":false,"move":3,"alreadyPlaced":1,"park":0,"leave":2,"cacheBytes":10,"rssBytes":1,"lastRecovery":"none"}
        """.utf8)
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        fake.enqueue(.failure(URLError(.timedOut)))
        fake.enqueue(.success(HelperResponse(status: 200, body: planning)))
        await browser.planReorg()
        XCTAssertNil(browser.reorgNotice)
        XCTAssertEqual(browser.reorgPending, .planning("Photos"))
        XCTAssertEqual(browser.reorg?.runState, "planning")
        let counting = ReorgActivity.readout(status: browser.reorg, typedPrefix: browser.reorgPrefix, pending: browser.reorgPending)
        XCTAssertTrue(counting.showsCounts)
        XCTAssertEqual(counting.activity, "Counting")
        XCTAssertEqual(browser.reorg?.move, 4)
        XCTAssertEqual(browser.reorg?.park, 2)
        fake.enqueue(.success(HelperResponse(status: 200, body: ready)))
        await browser.loadReorg()
        XCTAssertEqual(browser.reorg?.runState, "plan_ready")
        XCTAssertNil(browser.reorgNotice)
        XCTAssertNil(browser.reorgPending)
        fake.enqueue(.success(HelperResponse(status: 200, body: running)))
        await browser.startReorg()
        XCTAssertEqual(browser.reorg?.runState, "running")
        XCTAssertNil(browser.reorgPending)
        XCTAssertNil(browser.reorgNotice)
        let copy = ReorgActivity.readout(status: browser.reorg, typedPrefix: "Photos", pending: nil)
        XCTAssertEqual(copy.activity, "Copying")
        XCTAssertTrue(copy.showsCounts)
        XCTAssertEqual(fake.paths, ["/v1/reorg/plan", "/v1/reorg/status", "/v1/reorg/status", "/v1/reorg/start"])
    }

    func testOfflineLaunchDoesNotDial() async {
        let fake = GridFakeListener()
        let browser = LibraryBrowser(client: LibraryAppClient.offline(), libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory()), openFile: { _, _ in })
        await browser.reload()
        XCTAssertTrue(browser.session.isEmptyOffline)
        XCTAssertTrue(browser.rows.isEmpty)
        XCTAssertEqual(fake.callCount, 0)
        XCTAssertEqual(browser.thumbnailRequestCount, 0)
    }

    func testDeleteAllRemovesOnlyTheRemovedShelf() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-removed-\(UUID().uuidString)", isDirectory: true)
    let shelf = root.appendingPathComponent("Photos/_Removed", isDirectory: true)
    let nested = shelf.appendingPathComponent("nested", isDirectory: true)
    let other = root.appendingPathComponent("Photos/2024", isDirectory: true)
    let lookalike = root.appendingPathComponent("Photos/_RemovedExtra", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: lookalike, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let parked = shelf.appendingPathComponent("a.jpg")
    let buried = nested.appendingPathComponent("b.jpg")
    let kept = other.appendingPathComponent("c.jpg")
    let extra = lookalike.appendingPathComponent("d.jpg")
    try Data("a".utf8).write(to: parked)
    try Data("b".utf8).write(to: buried)
    try Data("c".utf8).write(to: kept)
    try Data("d".utf8).write(to: extra)
    XCTAssertTrue(DisplayFolder.isRemovedShelf("Photos/_Removed"))
    XCTAssertFalse(DisplayFolder.isRemovedShelf("Photos/_RemovedExtra"))
    XCTAssertFalse(DisplayFolder.isRemovedShelf("Photos/_Removed/nested"))
    XCTAssertFalse(DisplayFolder.isRemovedShelf("Photos"))

    let fake = GridFakeListener()
    let browser = LibraryBrowser(
        client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
            try await fake.send(request)
        },
        libraryRoot: root,
        openFile: { _, _ in }
    )
    browser.displayFolder = "Photos/2024"
    await browser.deleteAllRemoved()
    XCTAssertTrue(FileManager.default.fileExists(atPath: parked.path))
    XCTAssertEqual(fake.callCount, 0)

    browser.displayFolder = "Photos/_Removed"
    let scan = Data(#"{"prefix":"Photos/_Removed","runState":"completed","phase":"","done":1,"total":1,"added":0,"removed":2}"#.utf8)
    let empty = Data(#"{"rows":[],"nextCursor":""}"#.utf8)
    fake.enqueue(.success(HelperResponse(status: 200, body: scan)))
    fake.enqueue(.success(HelperResponse(status: 200, body: scan)))
    for _ in 0..<6 {
        fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
    }
    await browser.deleteAllRemoved()
    XCTAssertTrue(FileManager.default.fileExists(atPath: shelf.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: parked.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: nested.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: extra.path))
    for _ in 0..<40 where browser.rescanBusy {
        try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertFalse(browser.rescanBusy)
    XCTAssertTrue(fake.paths.contains("/v1/folders/rescan"))
    }

    func testDeleteAllRemovesTheShelfWhenTheServerIsTheMirror() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: MirrorRoster.dutyKey)
        defaults.set(MirrorRoster.mirror, forKey: MirrorRoster.dutyKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: MirrorRoster.dutyKey)
            } else {
                defaults.removeObject(forKey: MirrorRoster.dutyKey)
            }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-removed-mirror-\(UUID().uuidString)", isDirectory: true)
        let shelf = root.appendingPathComponent("Photos/_Removed", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let parked = shelf.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: parked)
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/_Removed"
        XCTAssertTrue(browser.isMirror)
        let scan = Data(#"{"prefix":"Photos/_Removed","runState":"completed","phase":"","done":1,"total":1,"added":0,"removed":1}"#.utf8)
        let empty = Data(#"{"rows":[],"nextCursor":""}"#.utf8)
        fake.enqueue(.success(HelperResponse(status: 200, body: scan)))
        fake.enqueue(.success(HelperResponse(status: 200, body: scan)))
        for _ in 0..<6 {
            fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        }
        await browser.deleteAllRemoved()
        XCTAssertTrue(FileManager.default.fileExists(atPath: shelf.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parked.path))
        for _ in 0..<40 where browser.rescanBusy || !fake.paths.contains("/v1/folders/rescan") {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(browser.rescanBusy)
        XCTAssertTrue(fake.paths.contains("/v1/folders/rescan"))
    }

    func testRescanChecksTheOpenPageAndDoesNotWalkTheFolder() async throws {
        func row(_ uid: String, _ path: String) -> String {
            #"{"uid":"\#(uid)","relPath":"\#(path)","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}"#
        }
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        let first = (0..<200).map { row(String(format: "p%03d", $0), String(format: "Photos/1964/p%03d.jpg", $0)) }.joined(separator: ",")
        let video = #"{"uid":"clip","relPath":"Photos/1964/clip.mp4","ext":"mp4","mediaClass":"video","isKeeper":false,"pinned":false}"#
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos"
        fake.enqueue(.success(HelperResponse(status: 200, body: page(first, cursor: "c1"))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(row("p200", "Photos/1964/p200.jpg"), cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(video, cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.folderPage, 0)
        XCTAssertEqual(browser.rows.count, 201)
        await browser.showNextFolderPage()
        XCTAssertEqual(browser.rows.map(\.relPath), ["Photos/1964/p200.jpg"])

        let before = fake.callCount
        fake.enqueue(.success(HelperResponse(status: 404, body: Data())))
        browser.rescanDisplayFolder()
        for _ in 0..<40 where browser.rescanBusy {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(browser.rescanBusy)
        XCTAssertEqual(fake.callCount, before + 1)
        XCTAssertEqual(fake.paths.filter { $0.contains("rescan") }, ["/v1/folders/rescan-page"])
        struct Posted: Decodable {
            var prefix: String
            var paths: [String]
        }
        let posted = try JSONDecoder().decode(Posted.self, from: fake.bodies.last ?? Data())
        XCTAssertEqual(posted.prefix, "Photos")
        XCTAssertEqual(posted.paths, ["Photos/1964/p200.jpg"])
        XCTAssertEqual(browser.notice, FolderPageRescan.helperNotice)
    }

    func testRescanOfAnEmptyPageDoesNotCallTheHelper() {
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos"
        browser.rescanDisplayFolder()
        XCTAssertEqual(fake.callCount, 0)
        XCTAssertFalse(browser.rescanBusy)
        XCTAssertEqual(browser.notice, FolderPageRescan.emptyNotice)
    }

    func testEmptyFolderRefreshClearsTheGrid() async throws {
        func row(_ uid: String) -> String {
            #"{"uid":"\#(uid)","relPath":"Photos/\#(uid).jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}"#
        }
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        let first = (0..<200).map { row(String(format: "p%03d", $0)) }.joined(separator: ",")
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        let empty = page("", cursor: "")
        fake.enqueue(.success(HelperResponse(status: 200, body: page(first, cursor: "c1"))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(row("p200"), cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        await browser.reload(media: "photo")
        await browser.showNextFolderPage()
        XCTAssertEqual(browser.rows.map(\.uid), ["p200"])
        XCTAssertTrue(browser.showsFolderPager)
        XCTAssertEqual(browser.folderPhotoTotal, 201)
        browser.selectedUID = "p200"
        browser.selectedUIDs = ["p200"]

        let before = fake.callCount
        fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        await browser.reload(media: "photo")
        XCTAssertTrue(browser.rows.isEmpty)
        XCTAssertFalse(browser.showsFolderPager)
        XCTAssertEqual(browser.folderPhotoTotal, 0)
        XCTAssertEqual(browser.folderPage, 0)
        XCTAssertNil(browser.selectedUID)
        XCTAssertTrue(browser.selectedUIDs.isEmpty)
        XCTAssertGreaterThan(fake.callCount, before + 1)
    }

    func testFailedFolderRefreshKeepsThePage() async throws {
        func row(_ uid: String) -> String {
            #"{"uid":"\#(uid)","relPath":"Photos/\#(uid).jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}"#
        }
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        fake.enqueue(.success(HelperResponse(status: 200, body: page(row("keep"), cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["keep"])
        browser.selectedUID = "keep"
        let before = fake.callCount
        fake.enqueue(.failure(URLError(.timedOut)))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["keep"])
        XCTAssertEqual(browser.selectedUID, "keep")
        XCTAssertEqual(browser.folderPhotoTotal, 1)
        XCTAssertEqual(fake.callCount, before + 1)
    }

    func testShorterFolderRefreshDropsLaterPages() async throws {
        func row(_ uid: String) -> String {
            #"{"uid":"\#(uid)","relPath":"Photos/\#(uid).jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}"#
        }
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        let first = (0..<200).map { row(String(format: "p%03d", $0)) }.joined(separator: ",")
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        fake.enqueue(.success(HelperResponse(status: 200, body: page(first, cursor: "c1"))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(row("p200"), cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertTrue(browser.showsFolderPager)
        XCTAssertEqual(browser.folderPhotoTotal, 201)

        let before = fake.callCount
        let left = [row("p000"), row("p001")].joined(separator: ",")
        fake.enqueue(.success(HelperResponse(status: 200, body: page(left, cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["p000", "p001"])
        XCTAssertEqual(browser.folderPhotoTotal, 2)
        XCTAssertFalse(browser.showsFolderPager)
        XCTAssertFalse(browser.folderPageCanGoForward)
        XCTAssertEqual(fake.callCount, before + 2)
    }

    func testDeleteAllClearsALoadedRemovedFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-removed-grid-\(UUID().uuidString)", isDirectory: true)
        let shelf = root.appendingPathComponent("Photos/_Removed", isDirectory: true)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let parked = shelf.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: parked)
        func page(_ rows: String, cursor: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":"\#(cursor)"}"#.utf8)
        }
        let still = #"{"uid":"gone","relPath":"Photos/_Removed/a.jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}"#
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/_Removed"
        fake.enqueue(.success(HelperResponse(status: 200, body: page(still, cursor: ""))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page("", cursor: ""))))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["gone"])
        browser.selectedUID = "gone"
        browser.selectedUIDs = ["gone"]

        let scan = Data(#"{"prefix":"Photos/_Removed","runState":"completed","phase":"","done":1,"total":1,"added":0,"removed":1}"#.utf8)
        let empty = page("", cursor: "")
        fake.enqueue(.success(HelperResponse(status: 200, body: scan)))
        fake.enqueue(.success(HelperResponse(status: 200, body: scan)))
        for _ in 0..<4 {
            fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        }
        await browser.deleteAllRemoved()
        XCTAssertFalse(FileManager.default.fileExists(atPath: parked.path))
        XCTAssertTrue(browser.rows.isEmpty)
        XCTAssertNil(browser.selectedUID)
        for _ in 0..<40 where browser.rescanBusy {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(browser.rescanBusy)
        XCTAssertTrue(browser.rows.isEmpty)
        XCTAssertFalse(browser.showsFolderPager)
    }

    func testMoveFolderPicksTheDirectoryFromTheOpenFolder() {
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/_Review", fileRelPath: "Photos/_Review/Undated/e0/a.jpg", folderName: "Tom Schoenect"),
            "Photos/Tom Schoenect"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/_Duplicates/g1", fileRelPath: "Photos/_Duplicates/g1/b.jpg", folderName: " Tom Schoenect "),
            "Photos/Tom Schoenect"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/2024", fileRelPath: "Photos/2024/2024-06-15/a.jpg", folderName: "Tom Schoenect"),
            "Photos/Tom Schoenect"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/2024", fileRelPath: "Photos/2024/a.jpg", folderName: "Tom Schoenect"),
            "Photos/Tom Schoenect"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/2024/2024-06-15", fileRelPath: "Photos/2024/2024-06-15/a.jpg", folderName: "Tom Schoenect"),
            "Photos/Tom Schoenect"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Albums", fileRelPath: "Photos/Albums/a.jpg", folderName: "Tom Schoenect"),
            "Photos/Tom Schoenect"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Cartoons", fileRelPath: "Photos/Cartoons/a.jpg", folderName: "Sketches"),
            "Photos/Sketches"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Cartoons", fileRelPath: "Photos/Cartoons/Inner/a.jpg", folderName: "Sketches"),
            "Photos/Sketches"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos", fileRelPath: "Photos/a.jpg", folderName: "Cartoons"),
            "Photos/Cartoons"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/_Removed", fileRelPath: "Photos/_Removed/a.jpg", folderName: "Cartoons"),
            "Photos/Cartoons"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/2024/2024-06-15/Birthday", fileRelPath: "Photos/2024/2024-06-15/Birthday/a.jpg", folderName: "Cartoons"),
            "Photos/Cartoons"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Blogger 1600", fileRelPath: "Photos/Blogger 1600/a.jpg", folderName: "Miracle"),
            "Photos/Miracle"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Blogger 1600", fileRelPath: "Photos/Blogger 1600/a.jpg", folderName: "Miracle", subfolder: true),
            "Photos/Blogger 1600/Miracle"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/2024", fileRelPath: "Photos/2024/2024-06-15/a.jpg", folderName: "Tom Schoenect", subfolder: true),
            "Photos/2024/Tom Schoenect"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Cartoons", fileRelPath: "Photos/Cartoons/Inner/a.jpg", folderName: "Sketches", subfolder: true),
            "Photos/Cartoons/Sketches"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/_Review", fileRelPath: "Photos/_Review/a.jpg", folderName: "Tom Schoenect", subfolder: true),
            "Photos/_Review/Tom Schoenect"
        )
        XCTAssertNil(FolderMove.directory(displayFolder: "Photos/Albums", fileRelPath: "Photos/2024/a.jpg", folderName: "Tom Schoenect"))
        XCTAssertNil(FolderMove.directory(displayFolder: "Photos/2024", fileRelPath: "Photos/2024/a.jpg", folderName: "../Tom"))
        XCTAssertNil(FolderMove.directory(displayFolder: "Photos/_Review", fileRelPath: "Photos/_Review/a.jpg", folderName: "_Removed"))
        XCTAssertEqual(
            FolderMove.rescanPrefixes(displayFolder: "Photos/_Review", destinations: ["Photos/Tom Schoenect"]),
            ["Photos/_Review", "Photos/Tom Schoenect"]
        )
        XCTAssertEqual(
            FolderMove.rescanPrefixes(displayFolder: "Photos/2024", destinations: ["Photos/2024/2024-06-15/Tom Schoenect"]),
            ["Photos/2024"]
        )
    }

    func testMoveFolderCreatesTheNamedFolderAndLeavesOtherFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-move-\(UUID().uuidString)", isDirectory: true)
        let review = root.appendingPathComponent("Photos/_Review/Undated", isDirectory: true)
        let year = root.appendingPathComponent("Photos/2024/2024-06-15", isDirectory: true)
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: year, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let parked = review.appendingPathComponent("a.jpg")
        let sameName = review.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: sameName, withIntermediateDirectories: true)
        let second = sameName.appendingPathComponent("a.jpg")
        let kept = year.appendingPathComponent("c.jpg")
        try Data("a".utf8).write(to: parked)
        try Data("b".utf8).write(to: second)
        try Data("c".utf8).write(to: kept)
        let outcome = FolderMove.perform(libraryRoot: root, items: [
            ("Photos/_Review/Undated/a.jpg", "Photos/Tom Schoenect"),
            ("Photos/_Review/Undated/nested/a.jpg", "Photos/Tom Schoenect"),
            ("Photos/../../secret.jpg", "Photos/Tom Schoenect"),
        ])
        XCTAssertEqual(outcome.moved, 2)
        XCTAssertEqual(outcome.stayed, 1)
        XCTAssertEqual(outcome.directories, ["Photos/Tom Schoenect"])
        let dest = root.appendingPathComponent("Photos/Tom Schoenect")
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("a.jpg")), Data("a".utf8))
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("a-2.jpg")), Data("b".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: parked.path))
        let already = FolderMove.perform(libraryRoot: root, items: [
            ("Photos/Tom Schoenect/a.jpg", "Photos/Tom Schoenect"),
        ])
        XCTAssertEqual(already.moved, 0)
        XCTAssertEqual(already.stayed, 1)
        XCTAssertEqual(already.directories, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent("a-3.jpg").path))
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("a.jpg")), Data("a".utf8))
        XCTAssertEqual(try Data(contentsOf: kept), Data("c".utf8))
        let dated = FolderMove.perform(libraryRoot: root, items: [
            ("Photos/2024/2024-06-15/c.jpg", "Photos/2024/2024-06-15/Tom Schoenect"),
        ])
        XCTAssertEqual(dated.moved, 1)
        XCTAssertEqual(
            try Data(contentsOf: year.appendingPathComponent("Tom Schoenect/c.jpg")),
            Data("c".utf8)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/Tom Schoenect/c.jpg").path))
        let cartoons = root.appendingPathComponent("Photos/Cartoons", isDirectory: true)
        try FileManager.default.createDirectory(at: cartoons, withIntermediateDirectories: true)
        let drawing = cartoons.appendingPathComponent("d.jpg")
        try Data("d".utf8).write(to: drawing)
        let sketched = FolderMove.perform(libraryRoot: root, items: [
            ("Photos/Cartoons/d.jpg", "Photos/Cartoons/Sketches"),
        ])
        XCTAssertEqual(sketched.moved, 1)
        XCTAssertEqual(sketched.directories, ["Photos/Cartoons/Sketches"])
        XCTAssertEqual(try Data(contentsOf: cartoons.appendingPathComponent("Sketches/d.jpg")), Data("d".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: drawing.path))
    }

    func testMoveSelectedFromReviewLandsUnderPhotos() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-move-review-\(UUID().uuidString)", isDirectory: true)
        let review = root.appendingPathComponent("Photos/_Review", isDirectory: true)
        let other = root.appendingPathComponent("Photos/2024", isDirectory: true)
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let parked = review.appendingPathComponent("a.jpg")
        let kept = other.appendingPathComponent("c.jpg")
        try Data("a".utf8).write(to: parked)
        try Data("c".utf8).write(to: kept)
        func page(_ rows: String) -> Data {
            Data(#"{"rows":[\#(rows)],"nextCursor":""}"#.utf8)
        }
        let still = #"{"uid":"move-me","relPath":"Photos/_Review/a.jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}"#
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/_Review"
        fake.enqueue(.success(HelperResponse(status: 200, body: page(still))))
        fake.enqueue(.success(HelperResponse(status: 200, body: page(""))))
        await browser.reload(media: "photo")
        browser.selectedUIDs = ["move-me"]
        let scan = Data(#"{"prefix":"Photos/_Review","runState":"completed","phase":"","done":1,"total":1,"added":0,"removed":1}"#.utf8)
        let empty = page("")
        for _ in 0..<4 {
            fake.enqueue(.success(HelperResponse(status: 200, body: scan)))
        }
        for _ in 0..<4 {
            fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        }
        XCTAssertEqual(browser.folderTreeRevision, 0)
        await browser.moveSelected(to: "Tom Schoenect")
        let dest = root.appendingPathComponent("Photos/Tom Schoenect/a.jpg")
        XCTAssertEqual(try Data(contentsOf: dest), Data("a".utf8))
        XCTAssertTrue(browser.rows.isEmpty)
        XCTAssertEqual(browser.folderPage, 0)
        XCTAssertEqual(browser.folderTreeRevision, 1)
        XCTAssertEqual(browser.folderTreeParents, ["Photos"])
        XCTAssertTrue(
            LibraryFolderScan.childFolders(libraryRoot: root, parent: "Photos").contains { $0.rel == "Photos/Tom Schoenect" }
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: parked.path))
        XCTAssertEqual(try Data(contentsOf: kept), Data("c".utf8))
        XCTAssertFalse(browser.moveBusy)
        XCTAssertFalse(browser.rescanBusy)
        XCTAssertTrue(fake.paths.contains("/v1/folders/rescan"))
        XCTAssertEqual(browser.notice, "Moved 1 file to Photos/Tom Schoenect.")
    }

    func testRenameFolderRewritesTheOpenFolderAndKeepsThePhotoOnDisk() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-catalog-rename-\(UUID().uuidString)", isDirectory: true)
        let album = root.appendingPathComponent("Photos/Album", isDirectory: true)
        let sibling = root.appendingPathComponent("Photos/Album2", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = album.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: photo)
        try Data("b".utf8).write(to: sibling.appendingPathComponent("b.jpg"))
        let fake = GridFakeListener()
        let empty = Data(#"{"rows":[],"nextCursor":""}"#.utf8)
        fake.enqueue(.success(HelperResponse(status: 200, body: Data(#"{"renamed":1}"#.utf8))))
        for _ in 0..<4 {
            fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
        }
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/Album"
        await browser.renameFolder("Photos/Album", to: "  Trip Album  ")
        let dest = root.appendingPathComponent("Photos/Trip Album/a.jpg")
        XCTAssertEqual(try Data(contentsOf: dest), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
        XCTAssertEqual(try Data(contentsOf: sibling.appendingPathComponent("b.jpg")), Data("b".utf8))
        XCTAssertEqual(browser.displayFolder, "Photos/Trip Album")
        XCTAssertEqual(browser.notice, "Renamed to Trip Album.")
        XCTAssertFalse(browser.moveBusy)
        XCTAssertEqual(browser.folderTreeRevision, 1)
        XCTAssertEqual(browser.folderTreeParents, ["Photos"])
        XCTAssertTrue(fake.paths.contains("/v1/folders/rename"))
        let body = try JSONDecoder().decode(RenameBody.self, from: fake.bodies[0])
        XCTAssertEqual(body.from, "Photos/Album")
        XCTAssertEqual(body.to, "Photos/Trip Album")
    }

    func testRenameFolderMovesBackWhenTheHelperHasNoRoute() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-catalog-restore-\(UUID().uuidString)", isDirectory: true)
        let album = root.appendingPathComponent("Photos/Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = album.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: photo)
        let fake = GridFakeListener()
        fake.enqueue(.success(HelperResponse(status: 404, body: Data("404 page not found".utf8))))
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/Album"
        await browser.renameFolder("Photos/Album", to: "Trip")
        XCTAssertEqual(try Data(contentsOf: photo), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/Trip").path))
        XCTAssertEqual(browser.displayFolder, "Photos/Album")
        XCTAssertEqual(browser.notice, "The folder stayed as it is. The catalog could not follow the new name.")
        XCTAssertFalse(browser.moveBusy)
        XCTAssertEqual(browser.folderTreeRevision, 0)
        XCTAssertEqual(fake.paths, ["/v1/folders/rename"])
    }

    func testRenameFolderKeepsTheNewNameWhenTheHelperAnswersAfterATimeout() async throws {
        let harness = try folderRenameHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.fake.enqueue(.failure(URLError(.timedOut)))
        harness.fake.enqueue(.success(HelperResponse(status: 200, body: Data(#"{"renamed":1}"#.utf8))))
        enqueueEmptyFolderPages(harness.fake)
        await harness.browser.renameFolder("Photos/Album", to: "Trip")
        let moved = harness.root.appendingPathComponent("Photos/Trip/a.jpg")
        XCTAssertEqual(try Data(contentsOf: moved), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.photo.path))
        XCTAssertEqual(harness.browser.notice, "Renamed to Trip.")
        XCTAssertEqual(harness.browser.displayFolder, "Photos/Trip")
        XCTAssertEqual(harness.fake.paths.filter { $0 == "/v1/folders/rename" }.count, 2)
    }

    func testRenameFolderKeepsTheNewNameWhenARetrySaysTheNameIsTaken() async throws {
        let harness = try folderRenameHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.fake.enqueue(.failure(URLError(.timedOut)))
        harness.fake.enqueue(.success(HelperResponse(status: 409, body: Data(#"{"error":"taken"}"#.utf8))))
        enqueueEmptyFolderPages(harness.fake)
        await harness.browser.renameFolder("Photos/Album", to: "Trip")
        XCTAssertEqual(try Data(contentsOf: harness.root.appendingPathComponent("Photos/Trip/a.jpg")), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.photo.path))
        XCTAssertEqual(harness.browser.notice, "Renamed to Trip.")
    }

    func testRenameFolderLeavesTheNewNameWhenTheHelperNeverAnswers() async throws {
        let harness = try folderRenameHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.fake.enqueue(.failure(URLError(.timedOut)))
        harness.fake.enqueue(.failure(URLError(.timedOut)))
        enqueueEmptyFolderPages(harness.fake)
        await harness.browser.renameFolder("Photos/Album", to: "Trip")
        XCTAssertEqual(try Data(contentsOf: harness.root.appendingPathComponent("Photos/Trip/a.jpg")), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.photo.path))
        XCTAssertEqual(harness.browser.notice, "Renamed to Trip. The catalog may still be catching up.")
        XCTAssertEqual(harness.fake.paths.filter { $0 == "/v1/folders/rename" }.count, 2)
    }

    func testRenameFolderMovesBackWhenTheHelperIsUnreachable() async throws {
        let harness = try folderRenameHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.fake.enqueue(.failure(URLError(.cannotConnectToHost)))
        await harness.browser.renameFolder("Photos/Album", to: "Trip")
        XCTAssertEqual(try Data(contentsOf: harness.photo), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.root.appendingPathComponent("Photos/Trip").path))
        XCTAssertEqual(harness.browser.notice, "The folder stayed as it is. The catalog could not follow the new name.")
        XCTAssertEqual(harness.fake.paths, ["/v1/folders/rename"])
    }

    func testRenameFolderLeavesPhotosAndTheShelves() async {
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { _ in
                throw URLError(.cannotConnectToHost)
            },
            libraryRoot: URL(fileURLWithPath: "/tmp/zimage-shelf-rename"),
            openFile: { _, _ in }
        )
        await browser.renameFolder("Photos", to: "Library")
        XCTAssertEqual(browser.notice, "Photos stays at the top of the library.")
        await browser.renameFolder("Photos/_Duplicates", to: "Copies")
        XCTAssertEqual(browser.notice, "That folder keeps its name.")
        XCTAssertEqual(browser.folderTreeRevision, 0)
    }
}

private struct RenameBody: Decodable {
    var from: String
    var to: String
}

private struct FolderRenameHarness {
    var root: URL
    var photo: URL
    var browser: LibraryBrowser
    var fake: GridFakeListener
}

@MainActor
private func folderRenameHarness() throws -> FolderRenameHarness {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("zimage-catalog-rename-\(UUID().uuidString)", isDirectory: true)
    let album = root.appendingPathComponent("Photos/Album", isDirectory: true)
    try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
    let photo = album.appendingPathComponent("a.jpg")
    try Data("a".utf8).write(to: photo)
    let fake = GridFakeListener()
    let browser = LibraryBrowser(
        client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
            try await fake.send(request)
        },
        libraryRoot: root,
        openFile: { _, _ in }
    )
    browser.displayFolder = "Photos/Album"
    return FolderRenameHarness(root: root, photo: photo, browser: browser, fake: fake)
}

private final class BuildPreviewReplies: @unchecked Sendable {
    private let lock = NSLock()
    private let page: Data
    private let empty: Data
    private var assetCalls = 0
    private var sent: [String] = []

    init(page: Data, empty: Data) {
        self.page = page
        self.empty = empty
    }

    var facts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return sent
    }

    func reply(_ request: URLRequest) -> HelperResponse {
        let path = request.url?.path ?? ""
        if path == "/v1/assets" {
            lock.lock()
            assetCalls += 1
            let first = assetCalls == 1
            lock.unlock()
            return HelperResponse(status: 200, body: first ? page : empty)
        }
        if path.hasSuffix("/facts") {
            lock.lock()
            sent.append(path)
            lock.unlock()
            return HelperResponse(status: 200, body: Data("{}".utf8))
        }
        if path.hasSuffix("/thumbnail") {
            return HelperResponse(status: 200, body: Data([0xFF, 0xD8, 0xFF, 0xD9]))
        }
        return HelperResponse(status: 404, body: Data())
    }
}

private func enqueueEmptyFolderPages(_ fake: GridFakeListener) {
    let empty = Data(#"{"rows":[],"nextCursor":""}"#.utf8)
    for _ in 0..<4 {
        fake.enqueue(.success(HelperResponse(status: 200, body: empty)))
    }
}

private func queryValue(_ name: String, _ url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

private final class GridFakeListener: @unchecked Sendable {
    private let lock = NSLock()
    private var script: [Result<HelperResponse, Error>] = []
    private var seen: [URL] = []
    private var seenBodies: [Data] = []

    var paths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return seen.map(\.path)
    }

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return seen.count
    }

    func enqueue(_ result: Result<HelperResponse, Error>) {
        lock.lock()
        script.append(result)
        lock.unlock()
    }

    var bodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return seenBodies
    }

    func send(_ request: URLRequest) async throws -> HelperResponse {
        let next = take(request.url, request.httpBody)
        guard let next else { throw URLError(.cannotConnectToHost) }
        return try next.get()
    }

    private func take(_ url: URL?, _ body: Data?) -> Result<HelperResponse, Error>? {
        lock.lock()
        defer { lock.unlock() }
        if let url { seen.append(url) }
        seenBodies.append(body ?? Data())
        return script.isEmpty ? nil : script.removeFirst()
    }
}
