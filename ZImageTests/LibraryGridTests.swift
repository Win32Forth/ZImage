import AppKit
import CoreGraphics
import ImageIO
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

        let day = root.appendingPathComponent("Photos/day", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let zai = day.appendingPathComponent("Day-2.png")
        try Data([0x89]).write(to: zai)
        var catalogOpens: [String] = []
        var fileOpens: [URL] = []
        browser.openFile = { url, _ in fileOpens.append(url) }
        browser.openCatalogFile = { _, uid, _ in catalogOpens.append(uid) }
        browser.openInEditor(LibraryAsset(
            uid: "folder-still:Photos/day/Day-2.png",
            relPath: "Photos/day/Day-2.png",
            ext: "png",
            mediaClass: "image"
        ))
        XCTAssertTrue(catalogOpens.isEmpty)
        XCTAssertEqual(fileOpens, [zai])
        browser.openInEditor(LibraryAsset(
            uid: "realuid",
            relPath: "Photos/day/Day-2.png",
            ext: "png",
            mediaClass: "image"
        ))
        XCTAssertEqual(catalogOpens, ["realuid"])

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
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        let made = await browser.previewVisibleOne()
        XCTAssertTrue(made)
        XCTAssertEqual(fake.paths, [])
        let firstUID = "folder-still:Photos/2026/first.jpg"
        XCTAssertEqual(browser.rows[0].uid, firstUID)
        XCTAssertNil(browser.rows[0].thumbRel)
        XCTAssertNil(browser.rows[1].thumbRel)
        XCTAssertNotNil(browser.cells[firstUID]?.imageData)
    }

    func testAStoredPreviewShowsBeforeTheCatalogRecordsIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-cached-preview-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyJPEG(to: photos.appendingPathComponent("first.jpg"))
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["folder-still:Photos/2026/first.jpg"])
        XCTAssertNil(browser.rows[0].thumbRel)
        XCTAssertEqual(browser.thumbnailRequestCount, 0)
        XCTAssertEqual(fake.paths, [])
        XCTAssertTrue(browser.awaitsPreviews)
    }

    func testThePageShowsAPreviewWhileTheCatalogStoreIsBusy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-preview-first-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.writeTinyJPEG(to: photos.appendingPathComponent("first.jpg"))
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { _ in
                try await Task.sleep(for: .seconds(8))
                return HelperResponse(status: 200, body: Data())
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        let started = Date()
        let shown = await browser.previewVisibleBatch()
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(shown, 1)
        let uid = "folder-still:Photos/2026/first.jpg"
        XCTAssertNotNil(browser.cells[uid]?.imageData)
        XCTAssertEqual(browser.cells[uid]?.placeholder, false)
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
        let box = BuildPreviewReplies(page: Data(), empty: Data())
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                box.reply(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertEqual(
            browser.rows.map(\.uid).sorted(),
            [
                "folder-still:Photos/2026/failed.jpg",
                "folder-still:Photos/2026/kept.jpg",
                "folder-still:Photos/2026/missing.jpg",
            ]
        )

        browser.nameFilter = "lisa"
        await browser.buildMissingFolderPreviews()
        XCTAssertEqual(browser.folderPreviewBuildNote, FolderPreviewBuild.filterNote)
        XCTAssertTrue(box.facts.isEmpty)

        browser.nameFilter = ""
        await browser.buildMissingFolderPreviews()
        XCTAssertTrue(box.facts.isEmpty)
        XCTAssertNotNil(browser.cells["folder-still:Photos/2026/missing.jpg"]?.imageData)
        XCTAssertNotNil(browser.cells["folder-still:Photos/2026/failed.jpg"]?.imageData)
        XCTAssertNotNil(browser.cells["folder-still:Photos/2026/kept.jpg"]?.imageData)
        XCTAssertEqual(browser.folderPreviewBuildNote, "Built 3 previews.")
        XCTAssertFalse(browser.folderPreviewBuildBusy)

        let sent = box.facts.count
        await browser.buildMissingFolderPreviews()
        XCTAssertEqual(box.facts.count, sent)
        XCTAssertEqual(browser.folderPreviewBuildNote, "Every photo in this folder already has a preview.")
    }

    /// Flat Radiance RGBE. Width stays under 8 so each scanline is uncompressed.
    private static func writeRadiance(width: Int, height: Int, red: Float, green: Float, blue: Float, to url: URL) throws {
        var bytes = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(height) +X \(width)\n".utf8)
        let peak = max(red, max(green, blue))
        let exponent = Int(floor(log2(Double(peak)))) + 1
        let mantissa = peak / Float(pow(2, Double(exponent)))
        let scale = mantissa * 256 / peak
        func channel(_ value: Float) -> UInt8 {
            UInt8(clamping: Int(value * scale))
        }
        let pixel = [channel(red), channel(green), channel(blue), UInt8(clamping: exponent + 128)]
        for _ in 0..<(width * height) {
            bytes.append(contentsOf: pixel)
        }
        try bytes.write(to: url)
    }

    private static func centerPixel(_ image: CGImage) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [0, 0, 0, 0] }
        let x = image.width / 2
        let y = image.height / 2
        context.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(y), width: CGFloat(image.width), height: CGFloat(image.height)))
        return pixel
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

    func testOpenFollowsAnOrganizedEventFolder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-hdr-open-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Photos/2010/2010-04-14 100SIGMA pond", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let jpeg = folder.appendingPathComponent("SDIM1041_2_3HDR_tonemapped.jpg")
        let radiance = folder.appendingPathComponent("SDIM1041_2_3HDR.hdr")
        try Data([0xFF, 0xD8]).write(to: jpeg)
        try Data([0x23, 0x3F]).write(to: radiance)
        let browser = LibraryBrowser(
            client: LibraryAppClient.offline(),
            libraryRoot: root,
            openFile: { _, _ in }
        )
        var opened: [URL] = []
        browser.openFile = { url, _ in opened.append(url) }
        let jpegAsset = LibraryAsset(
            uid: "jpeg",
            relPath: "Photos/2010/20100414_100SIGMA pond/SDIM1041_2_3HDR_tonemapped.jpg",
            ext: "jpg",
            mediaClass: "image"
        )
        let hdrAsset = LibraryAsset(
            uid: "radiance",
            relPath: "Photos/2010/20100414_100SIGMA pond/SDIM1041_2_3HDR.hdr",
            ext: "hdr",
            mediaClass: "other"
        )
        XCTAssertTrue(browser.canOpenInEditor(hdrAsset))
        browser.openPrimary(jpegAsset)
        browser.openPrimary(hdrAsset)
        XCTAssertEqual(opened, [jpeg, radiance])
    }

    func testCatalogPicturesTheEditorCanOpenWaitForAPreview() async throws {
        let waiting = Data("""
        {"rows":[
          {"uid":"radiance","relPath":"Photos/a.hdr","ext":"hdr","mediaClass":"other","phase":"discovered","isKeeper":false,"pinned":false},
          {"uid":"scene","relPath":"Photos/a.exr","ext":"exr","mediaClass":"other","phase":"discovered","isKeeper":false,"pinned":false},
          {"uid":"drawing","relPath":"Photos/a.pict","ext":"pict","mediaClass":"other","phase":"discovered","isKeeper":false,"pinned":false},
          {"uid":"layered","relPath":"Photos/a.psd","ext":"psd","mediaClass":"other","phase":"discovered","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let leftOut = Data("""
        {"rows":[
          {"uid":"page","relPath":"Photos/a.pdf","ext":"pdf","mediaClass":"pdf","phase":"discovered","isKeeper":false,"pinned":false},
          {"uid":"note","relPath":"Photos/a.txt","ext":"txt","mediaClass":"other","phase":"discovered","isKeeper":false,"pinned":false}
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
        XCTAssertEqual(browser.rows.map(\.uid), ["radiance", "scene", "drawing", "layered"])
        for asset in browser.rows {
            XCTAssertTrue(browser.canOpenInEditor(asset))
        }
        XCTAssertTrue(browser.awaitsPreviews)
        XCTAssertEqual(browser.previewStatus, "Reduced previews are still being written. These squares fill in as each one is stored.")

        let skipped = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                let body = request.url?.path == "/v1/assets" ? leftOut : Data()
                return HelperResponse(status: 200, body: body)
            },
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
        await skipped.reload()
        XCTAssertFalse(skipped.awaitsPreviews)
        XCTAssertTrue(skipped.canOpenInEditor(skipped.rows[0]))
        XCTAssertFalse(skipped.canOpenInEditor(skipped.rows[1]))
    }

    func testADarkRadianceFileGetsAVisibleFolderPreview() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-hdr-preview-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = photos.appendingPathComponent("dark.hdr")
        try Self.writeRadiance(width: 4, height: 4, red: 0.002, green: 0.0015, blue: 0.001, to: file)
        let page = Data("""
        {"rows":[
          {"uid":"radiance","relPath":"Photos/dark.hdr","ext":"hdr","mediaClass":"other","phase":"discovered","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                let body = request.url?.path == "/v1/assets" ? page : Data()
                return HelperResponse(status: 200, body: body)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        await browser.reload()
        XCTAssertTrue(browser.awaitsPreviews)
        let shown = await browser.previewVisibleBatch()
        XCTAssertEqual(shown, 1)
        let jpeg = try XCTUnwrap(browser.cells["radiance"]?.imageData)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertFalse(image.bitmapInfo.contains(.floatComponents))
        let pixel = Self.centerPixel(image)
        XCTAssertGreaterThan(pixel[0], 40)
        XCTAssertGreaterThan(pixel[1], 40)
        XCTAssertFalse(browser.awaitsPreviews)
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-video-list-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        let year = photos.appendingPathComponent("2026", isDirectory: true)
        try FileManager.default.createDirectory(at: year, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0xFF]).write(to: photos.appendingPathComponent("a.jpg"))
        try Data([0xFF]).write(to: photos.appendingPathComponent("clip.mov"))
        try Data([0xFF]).write(to: year.appendingPathComponent("year.jpg"))
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        let photoPage = Data("""
        {"rows":[
          {"uid":"still","relPath":"Photos/1964/a.jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}
        ],"nextCursor":""}
        """.utf8)
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        await browser.reload(media: "video")
        XCTAssertEqual(browser.rows.map(\.uid), ["earlier", "later", "undated"])
        fake.enqueue(.success(HelperResponse(status: 200, body: photoPage)))
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["still"])
        XCTAssertEqual(queryValue("media", fake.urls[0]), "video")
        XCTAssertEqual(queryValue("q", fake.urls[0]), "Photos/")
        XCTAssertEqual(queryValue("media", fake.urls[1]), "photo")
        XCTAssertEqual(queryValue("q", fake.urls[1]), "Photos/")
        XCTAssertEqual(fake.urls.count, 2)
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["folder-still:Photos/2026/year.jpg"])
        XCTAssertEqual(fake.urls.count, 2)
        fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        await browser.reload(media: "video")
        XCTAssertEqual(queryValue("media", fake.urls[2]), "video")
        XCTAssertEqual(queryValue("q", fake.urls[2]), "Photos/2026/")
    }

    func testPhotosRootShowsTheCatalogPageAndASubfolderStaysOnTheShare() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-root-page-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        let folder = photos.appendingPathComponent("Doran_and_Dale", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<12 {
            try Data([0xFF]).write(to: photos.appendingPathComponent(String(format: "loose%02d.jpg", index)))
        }
        try Data([0xFF]).write(to: folder.appendingPathComponent("dale.jpg"))
        try Data(count: 4).write(to: folder.appendingPathComponent("clip.mov"))
        let page = Data("""
        {"rows":[
          {"uid":"id-b","relPath":"Photos/2020/b.jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false},
          {"uid":"id-a","relPath":"Photos/1964/a.jpg","ext":"jpg","mediaClass":"image","isKeeper":false,"pinned":false}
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
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["id-a", "id-b"])
        XCTAssertEqual(browser.folderPhotoTotal, 2)
        XCTAssertFalse(browser.folderPageCounting)
        XCTAssertTrue(browser.session.writesEnabled)
        XCTAssertEqual(queryValue("media", fake.urls[0]), "photo")
        XCTAssertEqual(queryValue("q", fake.urls[0]), "Photos/")
        XCTAssertEqual(fake.urls.count, 1)
        XCTAssertNil(browser.notice)

        browser.displayFolder = "Photos/Doran_and_Dale"
        await browser.reload(media: "photo")
        XCTAssertEqual(
            Set(browser.rows.map(\.uid)),
            ["folder-still:Photos/Doran_and_Dale/dale.jpg", "folder-video:Photos/Doran_and_Dale/clip.mov"]
        )
        XCTAssertEqual(fake.urls.count, 1)
        XCTAssertEqual(browser.folderPhotoTotal, 1)
    }

    func testNameFilterIsSentWithTheDisplayedFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-name-one-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0xFF]).write(to: folder.appendingPathComponent("Red rose.jpg"))
        try Data([0xFF]).write(to: folder.appendingPathComponent("blue.jpg"))
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        browser.nameQuery = " Red "
        browser.applyNameFilter()
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.nameFilter, "Red")
        XCTAssertEqual(browser.rows.map(\.uid), ["folder-still:Photos/2026/Red rose.jpg"])
        XCTAssertEqual(fake.urls.count, 0)
        browser.clearNameFilter()
        XCTAssertEqual(browser.nameQuery, "")
        XCTAssertEqual(browser.nameFilter, "")
    }

    func testNameFilterIncludesAPhotoInAMatchingFolder() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-name-path-\(UUID().uuidString)", isDirectory: true)
        let church = root.appendingPathComponent("Photos/2026/Sunday church", isDirectory: true)
        let park = root.appendingPathComponent("Photos/2026/park", isDirectory: true)
        let removed = root.appendingPathComponent("Photos/2026/_Removed/chapel", isDirectory: true)
        try FileManager.default.createDirectory(at: church, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: park, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: removed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0xFF]).write(to: church.appendingPathComponent("plain.jpg"))
        try Data([0xFF]).write(to: park.appendingPathComponent("tree.jpg"))
        try Data([0xFF]).write(to: root.appendingPathComponent("Photos/2026/church-bell.jpg"))
        try Data([0xFF]).write(to: removed.appendingPathComponent("hidden.jpg"))
        let browser = LibraryBrowser(
            client: LibraryAppClient.offline(),
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        browser.nameQuery = "church"
        browser.applyNameFilter()
        await browser.reload(media: "photo")
        XCTAssertEqual(
            Set(browser.rows.map(\.relPath)),
            [
                "Photos/2026/Sunday church/plain.jpg",
                "Photos/2026/church-bell.jpg",
            ]
        )
    }

    func testSelectFolderClearsTheNameFilterAndOpensThatFolder() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-reveal-\(UUID().uuidString)", isDirectory: true)
        let catalogFolder = root.appendingPathComponent("Photos/2010/2010-04-07 Palo Duro Canyon", isDirectory: true)
        let organized = root.appendingPathComponent("Photos/2010/2010-04-14 100SIGMA pond", isDirectory: true)
        let year = root.appendingPathComponent("Photos/2010", isDirectory: true)
        try FileManager.default.createDirectory(at: catalogFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: organized, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let canyon = catalogFolder.appendingPathComponent("IMG_8306.hdr")
        try Data("hdr".utf8).write(to: canyon)
        let pondName = "SDIM1041_2_3HDR.hdr"
        let storedPond = "Photos/2010/20100414_100SIGMA pond/\(pondName)"
        let movedPond = "Photos/2010/2010-04-14 100SIGMA pond/\(pondName)"
        try Data("pond".utf8).write(to: organized.appendingPathComponent(pondName))
        let plain = year.appendingPathComponent("plain.jpg")
        try Data("jpg".utf8).write(to: plain)

        let browser = LibraryBrowser(
            client: LibraryAppClient.offline(),
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos"
        browser.nameQuery = "HDR"
        browser.applyNameFilter()
        let nested = LibraryAsset(
            uid: "hdr",
            relPath: "Photos/2010/2010-04-07 Palo Duro Canyon/IMG_8306.hdr",
            ext: "hdr",
            mediaClass: "other"
        )
        XCTAssertTrue(FolderReveal.showsMenu(
            nameFilter: browser.nameFilter,
            contentSearch: false,
            photoFolder: FolderReveal.catalogFolder(nested.relPath),
            openFolder: browser.displayFolder
        ))
        XCTAssertTrue(FolderReveal.showsMenu(
            nameFilter: "",
            contentSearch: true,
            photoFolder: "Photos/2010",
            openFolder: "Photos/2010"
        ))
        XCTAssertFalse(FolderReveal.showsMenu(
            nameFilter: "",
            contentSearch: false,
            photoFolder: "Photos/2010",
            openFolder: "Photos/2010"
        ))
        XCTAssertNil(FolderReveal.catalogFolder("IMG_8306.hdr"))

        let missing = LibraryAsset(
            uid: "gone",
            relPath: "Photos/2010/2010-04-07 Missing/IMG_0001.hdr",
            ext: "hdr",
            mediaClass: "other"
        )
        browser.showContainingFolder(of: missing)
        XCTAssertEqual(browser.displayFolder, "Photos")
        XCTAssertEqual(browser.nameFilter, "HDR")
        XCTAssertEqual(browser.notice, "Could not read this folder.")

        XCTAssertEqual(browser.locatedRelative(for: nested), nested.relPath)
        browser.showContainingFolder(of: nested)
        XCTAssertEqual(browser.displayFolder, "Photos/2010/2010-04-07 Palo Duro Canyon")
        XCTAssertEqual(browser.nameFilter, "")
        XCTAssertEqual(browser.nameQuery, "")
        XCTAssertNil(browser.notice)
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.selectedUID, "folder-still:" + (nested.relPath ?? ""))

        let pond = LibraryAsset(uid: "pond", relPath: storedPond, ext: "hdr", mediaClass: "other")
        XCTAssertEqual(browser.locatedRelative(for: pond), movedPond)
        browser.displayFolder = "Photos"
        browser.nameQuery = "HDR"
        browser.applyNameFilter()
        browser.showContainingFolder(of: pond)
        XCTAssertEqual(browser.displayFolder, "Photos/2010/2010-04-14 100SIGMA pond")
        XCTAssertEqual(browser.nameFilter, "")
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.selectedUID, "folder-still:" + movedPond)

        browser.displayFolder = "Photos/2010"
        browser.nameQuery = "HDR"
        browser.applyNameFilter()
        browser.showContainingFolder(of: LibraryAsset(uid: "here", relPath: "Photos/2010/plain.jpg", ext: "jpg", mediaClass: "image"))
        XCTAssertEqual(browser.displayFolder, "Photos/2010")
        XCTAssertEqual(browser.nameFilter, "")
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.selectedUID, "folder-still:Photos/2010/plain.jpg")

        let trip = year.appendingPathComponent("Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
        try Data("moved".utf8).write(to: trip.appendingPathComponent("plain.jpg"))
        try FileManager.default.removeItem(at: plain)
        let shifted = LibraryAsset(uid: "shifted", relPath: "Photos/2010/plain.jpg", ext: "jpg", mediaClass: "image")
        XCTAssertEqual(browser.locatedRelative(for: shifted), "Photos/2010/Trip/plain.jpg")
        XCTAssertEqual(
            browser.readableFileURL(for: shifted)?.lastPathComponent,
            "plain.jpg"
        )
        browser.displayFolder = "Photos"
        browser.showContainingFolder(of: shifted)
        XCTAssertEqual(browser.displayFolder, "Photos/2010/Trip")
        XCTAssertNil(browser.notice)
    }

    func testNameFilterReadsPagesAfterTheFirstTwoHundred() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-name-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("day"), withIntermediateDirectories: true)
        try Data(count: 4).write(to: folder.appendingPathComponent("red-eye.mov"))
        try Data(count: 4).write(to: folder.appendingPathComponent("clip.mov"))
        try Data(count: 4).write(to: folder.appendingPathComponent("day/skip.mov"))
        try Data([0xFF]).write(to: folder.appendingPathComponent("portrait.jpg"))
        try Data([0xFF]).write(to: folder.appendingPathComponent("Red eye test.jpg"))
        try Data([0xFF]).write(to: folder.appendingPathComponent("red-eye-2.jpg"))
        defer { try? FileManager.default.removeItem(at: root) }
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        browser.nameQuery = "Red"
        browser.applyNameFilter()
        await browser.reload(media: "photo")
        XCTAssertEqual(
            Set(browser.rows.map(\.uid)),
            [
                "folder-still:Photos/2026/Red eye test.jpg",
                "folder-still:Photos/2026/red-eye-2.jpg",
                "folder-video:Photos/2026/red-eye.mov",
            ]
        )
        XCTAssertEqual(fake.urls.count, 0)
        XCTAssertNil(browser.notice)
        XCTAssertFalse(browser.showsFolderPager)

        browser.clearNameFilter()
        await browser.reload(media: "photo")
        XCTAssertEqual(fake.urls.count, 0)
        XCTAssertEqual(
            Set(browser.rows.map(\.uid)),
            [
                "folder-still:Photos/2026/Red eye test.jpg",
                "folder-still:Photos/2026/portrait.jpg",
                "folder-still:Photos/2026/red-eye-2.jpg",
                "folder-video:Photos/2026/clip.mov",
                "folder-video:Photos/2026/red-eye.mov",
            ]
        )
        XCTAssertFalse(browser.showsFolderPager)
    }

    func testServerFolderPagerStepsThroughPhotosPastTwoHundred() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-page-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0...200 {
            try Data([0xFF]).write(to: folder.appendingPathComponent(String(format: "p%03d.jpg", index)))
        }
        try Data(count: 4).write(to: folder.appendingPathComponent("zzz.mp4"))
        defer { try? FileManager.default.removeItem(at: root) }
        let clipUID = "folder-video:Photos/2026/zzz.mp4"
        let firstStill = "folder-still:Photos/2026/p000.jpg"
        let lastStill = "folder-still:Photos/2026/p200.jpg"
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.folderPhotoTotal, 201)
        XCTAssertTrue(browser.showsFolderPager)
        XCTAssertEqual(browser.folderPagerTitle, "201 photos")
        XCTAssertEqual(browser.folderPagerRange, "1\u{2013}200 of 201")
        XCTAssertFalse(browser.folderPageCanGoBack)
        XCTAssertTrue(browser.folderPageCanGoForward)
        XCTAssertEqual(browser.rows.count, 201)
        XCTAssertEqual(browser.rows.first { $0.mediaClass != "video" }?.uid, firstStill)
        XCTAssertTrue(browser.rows.contains { $0.uid == clipUID })
        XCTAssertEqual(fake.urls.count, 0)

        await browser.showNextFolderPage()
        XCTAssertEqual(browser.rows.map(\.uid), [lastStill])
        XCTAssertEqual(browser.folderPagerRange, "201\u{2013}201 of 201")
        XCTAssertTrue(browser.folderPageCanGoBack)
        XCTAssertFalse(browser.folderPageCanGoForward)
        XCTAssertEqual(fake.urls.count, 0)

        await browser.showLastFolderPage()
        XCTAssertEqual(browser.rows.map(\.uid), [lastStill])
        await browser.showFirstFolderPage()
        XCTAssertEqual(browser.rows.count, 201)
        XCTAssertTrue(browser.rows.contains { $0.uid == clipUID })
        await browser.showNextFolderPage()
        await browser.showPreviousFolderPage()
        XCTAssertEqual(browser.rows.first { $0.mediaClass != "video" }?.uid, firstStill)
        XCTAssertEqual(fake.urls.count, 0)

        await browser.reload(media: "photo")
        XCTAssertEqual(fake.urls.count, 0)
        XCTAssertEqual(browser.rows.count, 201)
        XCTAssertEqual(browser.folderPhotoTotal, 201)
        XCTAssertTrue(browser.rows.contains { $0.uid == clipUID })

        await browser.showNextFolderPage()
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), [lastStill])
        XCTAssertEqual(fake.urls.count, 0)
    }

    func testLaterFolderPageKeepsPreviewsThatWereAlreadyMade() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-page-preview-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0...200 {
            let url = photos.appendingPathComponent(String(format: "p%03d.jpg", index))
            if index == 0 || index == 200 {
                try Self.writeTinyJPEG(to: url)
            } else {
                try Data([0xFF]).write(to: url)
            }
        }
        let firstUID = "folder-still:Photos/2026/p000.jpg"
        let lastUID = "folder-still:Photos/2026/p200.jpg"
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { _ in
                throw URLError(.cannotConnectToHost)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        let firstPreview = await browser.previewVisibleOne()
        XCTAssertTrue(firstPreview)
        XCTAssertNotNil(browser.cells[firstUID]?.imageData)

        await browser.showNextFolderPage()
        XCTAssertTrue(browser.awaitsPreviews)
        XCTAssertEqual(browser.rows.map(\.uid), [lastUID])
        let secondPreview = await browser.previewVisibleOne()
        XCTAssertTrue(secondPreview)
        XCTAssertNotNil(browser.cells[lastUID]?.imageData)

        await browser.showFirstFolderPage()
        XCTAssertNotNil(browser.cells[firstUID]?.imageData)
        await browser.showNextFolderPage()
        XCTAssertNotNil(browser.cells[lastUID]?.imageData)
        XCTAssertFalse(browser.awaitsPreviews)
    }

    func testALaterPageIsNotScannedUntilItIsShown() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-folder-rest-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0...200 {
            try Data([0xFF]).write(to: photos.appendingPathComponent(String(format: "p%03d.jpg", index)))
        }
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { _ in
                throw URLError(.cannotConnectToHost)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.folderPage, 0)
        XCTAssertEqual(browser.rows.first?.uid, "folder-still:Photos/2026/p000.jpg")
        let made = await browser.previewNextFolderStill()
        let offscreen = await browser.previewOffscreenBatch()
        XCTAssertFalse(made)
        XCTAssertEqual(offscreen, 0)
        XCTAssertEqual(browser.folderPage, 0)
        XCTAssertEqual(browser.rows.first?.uid, "folder-still:Photos/2026/p000.jpg")
        XCTAssertNil(browser.rows.first?.thumbRel)
        XCTAssertTrue(browser.awaitsPreviews)
        await browser.showNextFolderPage()
        XCTAssertEqual(browser.rows.map(\.uid), ["folder-still:Photos/2026/p200.jpg"])
        XCTAssertNil(browser.rows.first?.thumbRel)
        XCTAssertTrue(browser.awaitsPreviews)
        XCTAssertNotEqual(browser.previewStatus, "Making previews for the rest of this folder.")
    }

    func testServerFolderOfExactlyTwoHundredHidesThePager() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-exact-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<200 {
            try Data([0xFF]).write(to: photos.appendingPathComponent(String(format: "p%03d.jpg", index)))
        }
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.folderPhotoTotal, 200)
        XCTAssertFalse(browser.showsFolderPager)
        XCTAssertEqual(browser.rows.count, 200)
        XCTAssertEqual(fake.urls.count, 0)
        await browser.showNextFolderPage()
        await browser.showLastFolderPage()
        XCTAssertEqual(browser.rows.count, 200)
        XCTAssertFalse(browser.folderPageCanGoForward)
        XCTAssertEqual(fake.urls.count, 0)
    }

    func testFolderArrowsMoveThroughTheVisibleFolders() {
        let rows = ["Photos", "Photos/1999", "Photos/1999/1999-03-24", "Photos/2000"]
        XCTAssertEqual(FolderArrow.neighbor(of: "Photos/1999", in: rows, by: 1), "Photos/1999/1999-03-24")
        XCTAssertEqual(FolderArrow.neighbor(of: "Photos/1999", in: rows, by: -1), "Photos")
        XCTAssertNil(FolderArrow.neighbor(of: "Photos", in: rows, by: -1))
        XCTAssertNil(FolderArrow.neighbor(of: "Photos/2000", in: rows, by: 1))
        XCTAssertNil(FolderArrow.neighbor(of: "missing", in: rows, by: 1))
        XCTAssertNil(FolderArrow.neighbor(of: "Photos", in: rows, by: 0))
        XCTAssertTrue(FolderArrow.shouldOpen(1, alreadyOpen: false))
        XCTAssertFalse(FolderArrow.shouldOpen(1, alreadyOpen: true))
        XCTAssertFalse(FolderArrow.shouldOpen(-1, alreadyOpen: false))
        XCTAssertFalse(FolderArrow.shouldOpen(0, alreadyOpen: false))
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
        try Data(count: 4).write(to: photos.appendingPathComponent("2026/day/clip.mp4"))
        try Data(count: 4).write(to: photos.appendingPathComponent("2026/day/note.jpg"))
        try Data(count: 4).write(to: photos.appendingPathComponent("2026/day/.hidden.mp4"))
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("2026/day/fake.mp4"), withIntermediateDirectories: true)
        XCTAssertEqual(
            FolderVideoScan.videos(libraryRoot: root, folder: "Photos/2026/day", name: nil).map(\.relPath),
            ["Photos/2026/day/clip.mp4"]
        )
        XCTAssertEqual(
            FolderVideoScan.videos(libraryRoot: root, folder: "Photos/2026", name: nil),
            []
        )
        XCTAssertEqual(
            FolderVideoScan.videos(libraryRoot: root, folder: "Photos/2026/day", name: "CLIP").map(\.uid),
            ["folder-video:Photos/2026/day/clip.mp4"]
        )
        XCTAssertEqual(
            FolderVideoScan.videos(libraryRoot: root, folder: "Photos/2026/day", name: "nope"),
            []
        )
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-rescan-page-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0...200 {
            try Data([0xFF]).write(to: photos.appendingPathComponent(String(format: "p%03d.jpg", index)))
        }
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.folderPage, 0)
        XCTAssertEqual(browser.rows.count, 200)
        await browser.showNextFolderPage()
        XCTAssertEqual(browser.rows.map(\.relPath), ["Photos/2026/p200.jpg"])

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
        XCTAssertEqual(posted.prefix, "Photos/2026")
        XCTAssertEqual(posted.paths, ["Photos/2026/p200.jpg"])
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

    func testANewBesideFileIsCataloguedWithoutWalkingTheFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-added-file-\(UUID().uuidString)", isDirectory: true)
        let day = root.appendingPathComponent("Photos/1964-11-24", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0x89]).write(to: day.appendingPathComponent("Day-2.png"))
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/1964-11-24"
        let scan = Data(#"{"prefix":"Photos/1964-11-24","runState":"completed","done":1,"total":1,"added":1,"removed":0,"applied":true}"#.utf8)
        fake.enqueue(.success(HelperResponse(status: 200, body: scan)))
        browser.catalogAddedFile("Day-2.png", in: "Photos/1964-11-24")
        for _ in 0..<40 where browser.notice != "Duplicated as Day-2.png." {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(browser.notice, "Duplicated as Day-2.png.")
        XCTAssertEqual(fake.paths.filter { $0.contains("rescan") }, ["/v1/folders/rescan-page"])
        struct Posted: Decodable {
            var prefix: String
            var paths: [String]
        }
        let posted = try JSONDecoder().decode(Posted.self, from: fake.bodies.first ?? Data())
        XCTAssertEqual(posted.prefix, "Photos/1964-11-24")
        XCTAssertEqual(posted.paths, ["Photos/1964-11-24/Day-2.png"])
    }

    func testEmptyFolderRefreshClearsTheGrid() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-empty-refresh-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0...200 {
            try Data([0xFF]).write(to: photos.appendingPathComponent(String(format: "p%03d.jpg", index)))
        }
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        await browser.showNextFolderPage()
        XCTAssertEqual(browser.rows.map(\.uid), ["folder-still:Photos/2026/p200.jpg"])
        XCTAssertTrue(browser.showsFolderPager)
        XCTAssertEqual(browser.folderPhotoTotal, 201)
        browser.selectedUID = "folder-still:Photos/2026/p200.jpg"
        browser.selectedUIDs = ["folder-still:Photos/2026/p200.jpg"]

        let before = fake.callCount
        for item in try FileManager.default.contentsOfDirectory(at: photos, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: item)
        }
        await browser.reload(media: "photo")
        XCTAssertTrue(browser.rows.isEmpty)
        XCTAssertFalse(browser.showsFolderPager)
        XCTAssertEqual(browser.folderPhotoTotal, 0)
        XCTAssertEqual(browser.folderPage, 0)
        XCTAssertNil(browser.selectedUID)
        XCTAssertTrue(browser.selectedUIDs.isEmpty)
        XCTAssertEqual(fake.callCount, before)
    }

    func testFailedFolderRefreshKeepsThePage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-keep-refresh-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0xFF]).write(to: photos.appendingPathComponent("keep.jpg"))
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["folder-still:Photos/2026/keep.jpg"])
        browser.selectedUID = "folder-still:Photos/2026/keep.jpg"
        let before = fake.callCount
        try FileManager.default.removeItem(at: photos)
        try Data([0xFF]).write(to: photos)
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["folder-still:Photos/2026/keep.jpg"])
        XCTAssertEqual(browser.selectedUID, "folder-still:Photos/2026/keep.jpg")
        XCTAssertEqual(browser.folderPhotoTotal, 1)
        XCTAssertEqual(fake.callCount, before)
    }

    func testShorterFolderRefreshDropsLaterPages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-shorter-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0...200 {
            try Data([0xFF]).write(to: photos.appendingPathComponent(String(format: "p%03d.jpg", index)))
        }
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2026"
        await browser.reload(media: "photo")
        XCTAssertTrue(browser.showsFolderPager)
        XCTAssertEqual(browser.folderPhotoTotal, 201)

        let before = fake.callCount
        for index in 2...200 {
            try FileManager.default.removeItem(at: photos.appendingPathComponent(String(format: "p%03d.jpg", index)))
        }
        await browser.reload(media: "photo")
        XCTAssertEqual(
            browser.rows.map(\.uid),
            ["folder-still:Photos/2026/p000.jpg", "folder-still:Photos/2026/p001.jpg"]
        )
        XCTAssertEqual(browser.folderPhotoTotal, 2)
        XCTAssertFalse(browser.showsFolderPager)
        XCTAssertFalse(browser.folderPageCanGoForward)
        XCTAssertEqual(fake.callCount, before)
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
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/_Removed"
        await browser.reload(media: "photo")
        XCTAssertEqual(browser.rows.map(\.uid), ["folder-still:Photos/_Removed/a.jpg"])
        browser.selectedUID = "folder-still:Photos/_Removed/a.jpg"
        browser.selectedUIDs = ["folder-still:Photos/_Removed/a.jpg"]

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
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Inbox", fileRelPath: "Photos/Inbox/a.jpg", folderName: "2010/2010-05-31"),
            "Photos/2010/2010-05-31"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Inbox", fileRelPath: "Photos/Inbox/a.jpg", folderName: "Photos/2010/2010-05-31"),
            "Photos/2010/2010-05-31"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Inbox", fileRelPath: "Photos/Inbox/a.jpg", folderName: "2010/2010-05-31", subfolder: true),
            "Photos/Inbox/2010/2010-05-31"
        )
        XCTAssertNil(FolderMove.directory(displayFolder: "Photos/Albums", fileRelPath: "Photos/2024/a.jpg", folderName: "Tom Schoenect"))
        XCTAssertNil(FolderMove.directory(displayFolder: "Photos/2024", fileRelPath: "Photos/2024/a.jpg", folderName: "../Tom"))
        XCTAssertNil(FolderMove.directory(displayFolder: "Photos/2024", fileRelPath: "Photos/2024/a.jpg", folderName: "2010/../2010-05-31"))
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/_Review", fileRelPath: "Photos/_Review/a.jpg", folderName: "_Removed"),
            "Photos/_Removed"
        )
        XCTAssertEqual(
            FolderMove.directory(displayFolder: "Photos/Inbox", fileRelPath: "Photos/Inbox/a.jpg", folderName: " Photos/_Removed ", subfolder: true),
            "Photos/_Removed"
        )
        XCTAssertNil(FolderMove.directory(displayFolder: "Photos/Inbox", fileRelPath: "Photos/Inbox/a.jpg", folderName: "2010/_Removed"))
        XCTAssertNil(FolderMove.directory(displayFolder: "Photos/Inbox", fileRelPath: "Photos/Inbox/a.jpg", folderName: "_Duplicates"))
        XCTAssertNil(FolderMove.directory(displayFolder: "Photos/Inbox", fileRelPath: "Photos/Inbox/a.jpg", folderName: "_Review"))
        XCTAssertEqual(
            FolderMove.rescanPrefixes(displayFolder: "Photos/_Review", destinations: ["Photos/Tom Schoenect"]),
            ["Photos/_Review", "Photos/Tom Schoenect"]
        )
        XCTAssertEqual(
            FolderMove.rescanPrefixes(displayFolder: "Photos/2024", destinations: ["Photos/2024/2024-06-15/Tom Schoenect"]),
            ["Photos/2024"]
        )
    }

    func testMoveFolderCreatesANestedDestination() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-move-path-\(UUID().uuidString)", isDirectory: true)
        let inbox = root.appendingPathComponent("Photos/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = inbox.appendingPathComponent("a.jpg")
        try Data("day".utf8).write(to: photo)
        let dest = FolderMove.directory(
            displayFolder: "Photos/Inbox",
            fileRelPath: "Photos/Inbox/a.jpg",
            folderName: "2010/2010-05-31"
        )
        XCTAssertEqual(dest, "Photos/2010/2010-05-31")
        let shelf = FolderMove.directory(
            displayFolder: "Photos/Inbox",
            fileRelPath: "Photos/Inbox/a.jpg",
            folderName: "_Removed"
        )
        XCTAssertEqual(shelf, "Photos/_Removed")
        let removed = FolderMove.perform(libraryRoot: root, items: [("Photos/Inbox/a.jpg", shelf!)])
        XCTAssertEqual(removed.moved, 1)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Photos/_Removed/a.jpg")), Data("day".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
        try Data("day".utf8).write(to: photo)
        let outcome = FolderMove.perform(libraryRoot: root, items: [("Photos/Inbox/a.jpg", dest!)])
        XCTAssertEqual(outcome.moved, 1)
        let landed = root.appendingPathComponent("Photos/2010/2010-05-31/a.jpg")
        XCTAssertEqual(try Data(contentsOf: landed), Data("day".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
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
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/_Review"
        await browser.reload(media: "photo")
        browser.selectedUID = browser.rows[0].uid
        browser.selectedUIDs = [browser.rows[0].uid]
        let applied = Data(#"{"prefix":"Photos/_Review","runState":"completed","applied":true,"done":1,"total":1,"added":0,"removed":1}"#.utf8)
        fake.enqueue(.success(HelperResponse(status: 200, body: applied)))
        fake.enqueue(.success(HelperResponse(status: 200, body: applied)))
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
        XCTAssertEqual(fake.paths.filter { $0.contains("rescan") }, ["/v1/folders/rescan-page", "/v1/folders/rescan-page"])
        let catalog = fake.bodies.map { (String(data: $0, encoding: .utf8) ?? "").replacingOccurrences(of: "\\/", with: "/") }
        XCTAssertTrue(catalog.contains { $0.contains("Photos/_Review/a.jpg") }, "bodies: \(catalog)")
        XCTAssertTrue(catalog.contains { $0.contains("Photos/Tom Schoenect/a.jpg") }, "bodies: \(catalog)")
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

    func testRemoveFromAFolderUsesTheCatalogId() async throws {
        let harness = try removalHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let relative = "Photos/1999-03-24/fireplace-448-2.png"
        let page = Data(#"{"rows":[{"uid":"cataloguid1","relPath":"Photos/1999-03-24/fireplace-448-2.png"}],"nextCursor":""}"#.utf8)
        harness.fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        harness.fake.enqueue(.success(HelperResponse(status: 200, body: Data(#"{"uid":"cataloguid1"}"#.utf8))))
        await harness.browser.removeFromLibrary([
            LibraryAsset(uid: "folder-still:" + relative, relPath: nil),
        ])
        XCTAssertEqual(harness.fake.paths, ["/v1/assets", "/v1/assets/cataloguid1/to-removed"])
        XCTAssertFalse(harness.fake.urls.contains { $0.absoluteString.contains("folder-still") })
        let lookup = try XCTUnwrap(harness.fake.urls.first)
        XCTAssertEqual(queryValue("media", lookup), "photo")
        XCTAssertEqual(queryValue("q", lookup), "Photos/1999-03-24/")
        XCTAssertEqual(queryValue("name", lookup), "fireplace-448-2.png")
        XCTAssertEqual(harness.browser.notice, "Moved to Photos/_Removed.")
    }

    func testRemoveFromAFolderSaysWhenTheCatalogHasNoRow() async throws {
        let harness = try removalHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.fake.enqueue(.success(HelperResponse(status: 200, body: Data(#"{"rows":[],"nextCursor":""}"#.utf8))))
        let relative = "Photos/1999-03-24/fireplace-448-2.png"
        await harness.browser.removeFromLibrary([
            LibraryAsset(uid: "folder-still:" + relative, relPath: nil),
        ])
        XCTAssertEqual(harness.fake.paths, ["/v1/assets"])
        XCTAssertEqual(
            harness.browser.notice,
            "folder-still:\(relative) stayed. It is not in the catalog."
        )
    }

    func testRemovePostsACatalogIdWithoutAPathLookup() async throws {
        let harness = try removalHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        harness.fake.enqueue(.success(HelperResponse(status: 200, body: Data(#"{"uid":"cataloguid1"}"#.utf8))))
        await harness.browser.removeFromLibrary([
            LibraryAsset(uid: "cataloguid1", relPath: nil),
        ])
        XCTAssertEqual(harness.fake.paths, ["/v1/assets/cataloguid1/to-removed"])
        XCTAssertEqual(harness.browser.notice, "Moved to Photos/_Removed.")
    }

    func testRemoveFromAFolderVideoUsesTheVideoCatalogId() async throws {
        let harness = try removalHarness()
        defer { try? FileManager.default.removeItem(at: harness.root) }
        let page = Data(#"{"rows":[{"uid":"videouid1","relPath":"Photos/1999-03-24/clip.mov"}],"nextCursor":""}"#.utf8)
        harness.fake.enqueue(.success(HelperResponse(status: 200, body: page)))
        harness.fake.enqueue(.success(HelperResponse(status: 200, body: Data(#"{"uid":"videouid1"}"#.utf8))))
        await harness.browser.removeFromLibrary([
            LibraryAsset(uid: "folder-video:Photos/1999-03-24/clip.mov", relPath: nil),
        ])
        XCTAssertEqual(harness.fake.paths, ["/v1/assets", "/v1/assets/videouid1/to-removed"])
        XCTAssertEqual(queryValue("media", try XCTUnwrap(harness.fake.urls.first)), "video")
        XCTAssertEqual(harness.browser.notice, "Moved to Photos/_Removed.")
    }

    func testMoveCurrentFolderNestsItAndKeepsTheName() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-folder-into-\(UUID().uuidString)", isDirectory: true)
        let misc = root.appendingPathComponent("Photos/2012 Misc", isDirectory: true)
        let year = root.appendingPathComponent("Photos/2012", isDirectory: true)
        try FileManager.default.createDirectory(at: misc, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: year, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = misc.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: photo)
        try Data("b".utf8).write(to: year.appendingPathComponent("b.jpg"))
        let fake = GridFakeListener()
        fake.enqueue(.success(HelperResponse(status: 200, body: Data(#"{"renamed":4353}"#.utf8))))
        enqueueEmptyFolderPages(fake)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2012 Misc"
        await browser.moveCurrentFolder(into: "2012")
        let dest = root.appendingPathComponent("Photos/2012/2012 Misc/a.jpg")
        XCTAssertEqual(try Data(contentsOf: dest), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
        XCTAssertEqual(try Data(contentsOf: year.appendingPathComponent("b.jpg")), Data("b".utf8))
        XCTAssertEqual(browser.displayFolder, "Photos/2012/2012 Misc")
        XCTAssertEqual(browser.notice, "Moved 2012 Misc into Photos/2012.")
        XCTAssertFalse(browser.moveBusy)
        XCTAssertEqual(browser.folderTreeParents, ["Photos", "Photos/2012"])
        XCTAssertTrue(fake.paths.contains("/v1/folders/rename"))
        let body = try JSONDecoder().decode(RenameBody.self, from: fake.bodies[0])
        XCTAssertEqual(body.from, "Photos/2012 Misc")
        XCTAssertEqual(body.to, "Photos/2012/2012 Misc")
        XCTAssertFalse(LibraryActivity.hasWork(root: root))
    }

    func testMoveCurrentFolderSaysWhenTheDestinationIsMissing() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-folder-into-missing-\(UUID().uuidString)", isDirectory: true)
        let misc = root.appendingPathComponent("Photos/2012 Misc", isDirectory: true)
        try FileManager.default.createDirectory(at: misc, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = misc.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: photo)
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2012 Misc"
        await browser.moveCurrentFolder(into: "1999")
        XCTAssertEqual(try Data(contentsOf: photo), Data("a".utf8))
        XCTAssertEqual(browser.displayFolder, "Photos/2012 Misc")
        XCTAssertEqual(browser.notice, "That folder is not in the library.")
        XCTAssertTrue(fake.paths.isEmpty)
    }

    func testMoveCurrentFolderMovesBackWhenTheHelperRefuses() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-folder-into-restore-\(UUID().uuidString)", isDirectory: true)
        let misc = root.appendingPathComponent("Photos/2012 Misc", isDirectory: true)
        let year = root.appendingPathComponent("Photos/2012", isDirectory: true)
        try FileManager.default.createDirectory(at: misc, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: year, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = misc.appendingPathComponent("a.jpg")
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
        browser.displayFolder = "Photos/2012 Misc"
        await browser.moveCurrentFolder(into: "Photos/2012")
        XCTAssertEqual(try Data(contentsOf: photo), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Photos/2012/2012 Misc").path))
        XCTAssertEqual(browser.displayFolder, "Photos/2012 Misc")
        XCTAssertEqual(browser.notice, "The folder stayed as it is. The catalog could not follow the move.")
        XCTAssertEqual(fake.paths, ["/v1/folders/rename"])
        XCTAssertFalse(browser.moveBusy)
    }

    func testMoveCurrentFolderKeepsTheNewPlaceWhenTheHelperNeverAnswers() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-folder-into-quiet-\(UUID().uuidString)", isDirectory: true)
        let misc = root.appendingPathComponent("Photos/2012 Misc", isDirectory: true)
        let year = root.appendingPathComponent("Photos/2012", isDirectory: true)
        try FileManager.default.createDirectory(at: misc, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: year, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = misc.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: photo)
        let fake = GridFakeListener()
        fake.enqueue(.failure(URLError(.timedOut)))
        fake.enqueue(.failure(URLError(.timedOut)))
        enqueueEmptyFolderPages(fake)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2012 Misc"
        await browser.moveCurrentFolder(into: "2012")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Photos/2012/2012 Misc/a.jpg")), Data("a".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
        XCTAssertEqual(browser.displayFolder, "Photos/2012/2012 Misc")
        XCTAssertEqual(browser.notice, "Moved 2012 Misc into Photos/2012. The catalog may still be catching up.")
        XCTAssertEqual(fake.paths.filter { $0 == "/v1/folders/rename" }.count, 2)
    }

    func testMergeCurrentFolderMovesPhotosIntoTheExistingFolder() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-folder-merge-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("Photos/2010-07-05", isDirectory: true)
        let destination = root.appendingPathComponent("Photos/2010/2010-07-05", isDirectory: true)
        let nested = source.appendingPathComponent("event", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kept = destination.appendingPathComponent("a.jpg")
        let moving = source.appendingPathComponent("a.jpg")
        let other = source.appendingPathComponent("b.jpg")
        let inside = nested.appendingPathComponent("c.jpg")
        try Data("kept".utf8).write(to: kept)
        try Data("moving".utf8).write(to: moving)
        try Data("other".utf8).write(to: other)
        try Data("inside".utf8).write(to: inside)
        try Data("junk".utf8).write(to: source.appendingPathComponent("Thumbs.db"))
        try FileManager.default.createSymbolicLink(
            at: source.appendingPathComponent("link.jpg"),
            withDestinationURL: moving
        )
        let applied = Data(#"{"prefix":"Photos/2010-07-05","runState":"completed","phase":"","done":1,"total":1,"added":0,"removed":1,"applied":true}"#.utf8)
        let fake = GridFakeListener()
        fake.enqueue(.success(HelperResponse(status: 200, body: applied)))
        fake.enqueue(.success(HelperResponse(status: 200, body: applied)))
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2010-07-05"
        await browser.moveCurrentFolder(into: "2010", merge: true)
        XCTAssertEqual(try Data(contentsOf: kept), Data("kept".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("a-2.jpg")), Data("moving".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("b.jpg")), Data("other".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("event/c.jpg")), Data("inside".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: moving.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inside.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("Thumbs.db")), Data("junk".utf8))
        let link = try source.appendingPathComponent("link.jpg").resourceValues(forKeys: [.isSymbolicLinkKey])
        XCTAssertEqual(link.isSymbolicLink, true)
        XCTAssertEqual(browser.displayFolder, "Photos/2010-07-05")
        XCTAssertEqual(browser.notice, "Merged 3 files into Photos/2010/2010-07-05. 1 stayed.")
        XCTAssertFalse(browser.moveBusy)
        XCTAssertEqual(fake.paths.filter { $0 == "/v1/folders/rescan" }.count, 2)
    }

    func testAllPhotosFromFolderMovesFilesAndLeavesTheFolder() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-all-photos-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("Photos/bad-name", isDirectory: true)
        let nested = source.appendingPathComponent("event", isDirectory: true)
        let destination = root.appendingPathComponent("Photos/2010/good-name", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kept = destination.appendingPathComponent("a.jpg")
        let moving = source.appendingPathComponent("a.jpg")
        let other = source.appendingPathComponent("b.jpg")
        let clip = source.appendingPathComponent("clip.mov")
        let inside = nested.appendingPathComponent("c.jpg")
        try Data("kept".utf8).write(to: kept)
        try Data("moving".utf8).write(to: moving)
        try Data("other".utf8).write(to: other)
        try Data("clip".utf8).write(to: clip)
        try Data("inside".utf8).write(to: inside)
        try Data("junk".utf8).write(to: source.appendingPathComponent("Thumbs.db"))
        try Data("note".utf8).write(to: source.appendingPathComponent("notes.txt"))
        try FileManager.default.createSymbolicLink(
            at: source.appendingPathComponent("link.jpg"),
            withDestinationURL: moving
        )
        let applied = Data(#"{"prefix":"Photos/bad-name","runState":"completed","phase":"","done":1,"total":1,"added":1,"removed":1,"applied":true}"#.utf8)
        let fake = GridFakeListener()
        fake.enqueue(.success(HelperResponse(status: 200, body: applied)))
        fake.enqueue(.success(HelperResponse(status: 200, body: applied)))
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/bad-name"
        await browser.moveAllPhotos(to: "2010/good-name")
        XCTAssertEqual(try Data(contentsOf: kept), Data("kept".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("a-2.jpg")), Data("moving".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("b.jpg")), Data("other".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("clip.mov")), Data("clip".utf8))
        XCTAssertEqual(try Data(contentsOf: inside), Data("inside".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: moving.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: clip.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("bad-name").path))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("Thumbs.db")), Data("junk".utf8))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("notes.txt")), Data("note".utf8))
        let link = try source.appendingPathComponent("link.jpg").resourceValues(forKeys: [.isSymbolicLinkKey])
        XCTAssertEqual(link.isSymbolicLink, true)
        XCTAssertEqual(browser.displayFolder, "Photos/bad-name")
        XCTAssertEqual(browser.notice, "Moved 3 files to Photos/2010/good-name.")
        XCTAssertFalse(browser.moveBusy)
        XCTAssertNil(browser.moveMeter)
        XCTAssertFalse(fake.paths.contains("/v1/folders/rename"))
        XCTAssertEqual(fake.paths.filter { $0 == "/v1/folders/rescan-page" }.count, 2)
        browser.displayFolder = "Photos"
        await browser.moveAllPhotos(to: "2010/good-name")
        XCTAssertEqual(browser.notice, "Open the folder whose photos should move.")
        XCTAssertEqual(try Data(contentsOf: inside), Data("inside".utf8))
    }

    func testMoveCurrentFolderLeavesBothFoldersWhenMergeIsOff() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-folder-merge-off-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("Photos/2010-07-05", isDirectory: true)
        let destination = root.appendingPathComponent("Photos/2010/2010-07-05", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = source.appendingPathComponent("a.jpg")
        try Data("a".utf8).write(to: photo)
        try Data("kept".utf8).write(to: destination.appendingPathComponent("a.jpg"))
        let fake = GridFakeListener()
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2010-07-05"
        await browser.moveCurrentFolder(into: "2010")
        XCTAssertEqual(try Data(contentsOf: photo), Data("a".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("a.jpg")), Data("kept".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("a-2.jpg").path))
        XCTAssertEqual(browser.notice, "A folder named 2010-07-05 is already in Photos/2010.")
        XCTAssertTrue(fake.paths.isEmpty)
    }

    func testNextFolderMovesWhileTheCatalogIsStillFollowingThePreviousOne() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-folder-into-next-\(UUID().uuidString)", isDirectory: true)
        let first = root.appendingPathComponent("Photos/2010-05-05", isDirectory: true)
        let video = root.appendingPathComponent("Photos/2010-05-31 Video", isDirectory: true)
        let year = root.appendingPathComponent("Photos/2010", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: video, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: year, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("a".utf8).write(to: first.appendingPathComponent("a.jpg"))
        try Data("v".utf8).write(to: video.appendingPathComponent("clip.mov"))
        let hold = FolderRenameHold()
        let fake = GridFakeListener()
        enqueueEmptyFolderPages(fake)
        enqueueEmptyFolderPages(fake)
        let browser = LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
                if request.url?.path == "/v1/folders/rename" {
                    await hold.entered()
                    await hold.park()
                    return HelperResponse(status: 200, body: Data(#"{"renamed":1}"#.utf8))
                }
                return try await fake.send(request)
            },
            libraryRoot: root,
            openFile: { _, _ in }
        )
        browser.displayFolder = "Photos/2010-05-05"
        browser.moveOpenFolder = true
        browser.moveFolderText = "2010"
        let moving = Task { await browser.moveCurrentFolder(into: "2010") }
        await hold.waitForEntries(1)
        XCTAssertFalse(browser.moveBusy)
        XCTAssertTrue(browser.moveOpenFolder)
        XCTAssertEqual(browser.moveFolderText, "2010")
        let nested = root.appendingPathComponent("Photos/2010/2010-05-05/a.jpg")
        XCTAssertEqual(try Data(contentsOf: nested), Data("a".utf8))
        browser.displayFolder = "Photos/2010-05-31 Video"
        let movingVideo = Task { await browser.moveCurrentFolder(into: browser.moveFolderText) }
        await hold.waitForEntries(2)
        XCTAssertFalse(browser.moveBusy)
        let clip = root.appendingPathComponent("Photos/2010/2010-05-31 Video/clip.mov")
        XCTAssertEqual(try Data(contentsOf: clip), Data("v".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: video.path))
        await hold.release()
        await moving.value
        await movingVideo.value
        XCTAssertFalse(browser.moveBusy)
        XCTAssertEqual(browser.displayFolder, "Photos/2010/2010-05-31 Video")
        XCTAssertTrue(browser.moveOpenFolder)
        XCTAssertEqual(browser.moveFolderText, "2010")
    }
}

/// Parks catalog folder follows so the next folder can move while the first one is still waiting.
private actor FolderRenameHold {
    private var seen = 0
    private var open = false
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private var parked: [CheckedContinuation<Void, Never>] = []

    func entered() {
        seen += 1
        let waiting = arrivals
        arrivals.removeAll()
        waiting.forEach { $0.resume() }
    }

    func waitForEntries(_ count: Int) async {
        if seen >= count { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if seen >= count {
                cont.resume()
            } else {
                arrivals.append(cont)
            }
        }
    }

    func park() async {
        if open { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if open {
                cont.resume()
            } else {
                parked.append(cont)
            }
        }
    }

    func release() {
        open = true
        let waiting = parked
        parked.removeAll()
        waiting.forEach { $0.resume() }
    }
}

private struct RenameBody: Decodable {
    var from: String
    var to: String
}

private struct RemovalHarness {
    var root: URL
    var browser: LibraryBrowser
    var fake: GridFakeListener
}

@MainActor
private func removalHarness() throws -> RemovalHarness {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("zimage-folder-remove-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Photos/1999-03-24", isDirectory: true), withIntermediateDirectories: true)
    let fake = GridFakeListener()
    let browser = LibraryBrowser(
        client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", pin: Data([1]), token: "t")) { request in
            try await fake.send(request)
        },
        libraryRoot: root,
        openFile: { _, _ in }
    )
    browser.displayFolder = "Photos/1999-03-24"
    return RemovalHarness(root: root, browser: browser, fake: fake)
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
