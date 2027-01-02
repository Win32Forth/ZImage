import XCTest
@testable import ZImager

@MainActor
final class SaveEditsTests: XCTestCase {
    func testSaveAsWritesFileRefWhileSaveEditsIsOff() throws {
        let original = Data("original-bytes".utf8)
        let bytes = try SaveEdits.fileRefBytes(
            log: HistoryLog(),
            original: original,
            pathHint: "/tmp/photo.jpg",
            bookmark: nil,
            uti: "public.jpeg",
            previewJPEG: Data([0xFF, 0xD8, 0xFF, 0xD9])
        )
        let document = try ZImgRaw.read(bytes)
        XCTAssertEqual(document.base.kind, .fileRef)
        XCTAssertNil(document.base.assetUID)
        XCTAssertFalse(document.sectionNames.contains("base-original"))
        XCTAssertFalse(SaveEdits.showsCommand(helperUp: false))
        XCTAssertFalse(SaveEdits.isEnabled(helperUp: false, assetUID: "keepuid"))
        XCTAssertFalse(SaveEdits.isEnabled(helperUp: true, assetUID: nil))
        XCTAssertFalse(EditorModel().helperUp)
    }

    func testSaveEditsRoundTripsTheCatalogRef() async throws {
        let log = HistoryLog()
        let bytes = try SaveEdits.catalogBytes(
            log: log,
            blake3: "abc",
            byteSize: 4,
            uti: "public.jpeg",
            assetUID: "keepuid",
            relativePathHint: "Photos/2020/2020-05-01/one.jpg",
            previewJPEG: Data([0xFF, 0xD8, 0xFF, 0xD9])
        )
        let document = try ZImgRaw.read(bytes)
        XCTAssertEqual(document.base.kind, .catalogRef)
        XCTAssertEqual(document.base.assetUID, "keepuid")
        XCTAssertFalse(document.sectionNames.contains("base-original"))
        XCTAssertTrue(SaveEdits.isEnabled(helperUp: true, assetUID: "keepuid"))

        let fake = EditStore()
        let client = HelperClient(credentials: HelperCredentials(host: "127.0.0.1", token: "token-value")) { request in
            fake.send(request)
        }
        try await client.putEdits(uid: "keepuid", body: bytes)
        let again = try await client.edits(uid: "keepuid")
        XCTAssertEqual(again, bytes)
        let stopped = HelperClient(credentials: HelperCredentials(host: "127.0.0.1")) { _ in
            throw HelperError.offline
        }
        do {
            try await stopped.putEdits(uid: "keepuid", body: bytes)
            XCTFail("saved while the helper was down")
        } catch HelperError.offline {
        }
    }

    func testCatalogMatchUsesTheLongestRelativePath() {
        let rows = [
            LibraryAsset(uid: "short", relPath: "one.jpg"),
            LibraryAsset(uid: "keepuid", relPath: "Photos/2020/2020-05-01/one.jpg"),
        ]
        let match = SaveEdits.matchingAsset(
            filePath: "/Volumes/BackupData/PhotoVideoAudio/Photos/2020/2020-05-01/one.jpg",
            rows: rows
        )
        XCTAssertEqual(match?.uid, "keepuid")
        XCTAssertNil(SaveEdits.matchingAsset(filePath: "/tmp/other.jpg", rows: rows))
    }

    /// `944.jpg` is a suffix of this file and of other photographs with the same name.
    /// The open view has to use the exact catalog path, or it shows the other photograph.
    func testASharedFileNameIsNotThisPhotograph() {
        let path = "/Volumes/photos/Photos/1964-11-24/944.jpg"
        let exact = "Photos/1964-11-24/944.jpg"
        let rows = [
            LibraryAsset(uid: "debbie", relPath: "944.jpg"),
            LibraryAsset(uid: "other", relPath: "Photos/1970/944.jpg"),
            LibraryAsset(uid: "chip", relPath: exact),
        ]
        XCTAssertEqual(LibraryFlattenAdmit.asset(relativePath: exact, rows: rows)?.uid, "chip")
        XCTAssertNil(LibraryFlattenAdmit.target(relativePath: "944.jpg"))
        XCTAssertTrue(SaveEdits.namesThisFile(filePath: path, fileName: "944.jpg", relativePath: exact))
        XCTAssertFalse(SaveEdits.namesThisFile(filePath: path, fileName: "944.jpg", relativePath: "Photos/1970/944.jpg"))
        let other = ZImgBase(
            kind: .catalogRef,
            blake3: "chip-hash",
            byteSize: 10,
            uti: "public.jpeg",
            pathHint: nil,
            bookmarkBase64: nil,
            assetUID: "debbie",
            relativePathHint: "Photos/1970/944.jpg"
        )
        XCTAssertFalse(FlattenAdopt.allows(
            filePath: path,
            fileName: "944.jpg",
            uid: "chip",
            relativePath: exact,
            fileDigest: "chip-hash",
            sidecar: other
        ))
        let same = ZImgBase(
            kind: .catalogRef,
            blake3: "chip-hash",
            byteSize: 10,
            uti: "public.jpeg",
            pathHint: nil,
            bookmarkBase64: nil,
            assetUID: "chip",
            relativePathHint: exact
        )
        XCTAssertTrue(FlattenAdopt.allows(
            filePath: path,
            fileName: "944.jpg",
            uid: "chip",
            relativePath: exact,
            fileDigest: "chip-hash",
            sidecar: same
        ))
        XCTAssertFalse(FlattenAdopt.allows(
            filePath: path,
            fileName: "944.jpg",
            uid: "chip",
            relativePath: exact,
            fileDigest: "chip-hash",
            sidecar: ZImgBase(
                kind: .catalogRef,
                blake3: "other-hash",
                byteSize: 10,
                uti: "public.jpeg",
                pathHint: nil,
                bookmarkBase64: nil,
                assetUID: "chip",
                relativePathHint: exact
            )
        ))
    }

    func testALibraryPhotographCanBeAdmittedForFlatten() {
        let day = LibraryFlattenAdmit.target(relativePath: "Photos/1964-11-24/Day-2.png")
        XCTAssertEqual(day?.folder, "Photos/1964-11-24")
        XCTAssertEqual(day?.fileName, "Day-2.png")
        XCTAssertEqual(LibraryFlattenAdmit.target(relativePath: "Photos/scan.png")?.folder, "Photos")
        XCTAssertNil(LibraryFlattenAdmit.target(relativePath: nil))
        XCTAssertNil(LibraryFlattenAdmit.target(relativePath: "Photos"))
        XCTAssertNil(LibraryFlattenAdmit.target(relativePath: "Photos/../secret.png"))
        XCTAssertNil(LibraryFlattenAdmit.target(relativePath: "/tmp/Day.png"))
        XCTAssertNil(LibraryFlattenAdmit.asset(
            relativePath: "Photos/1964-11-24/Day-2.png",
            rows: [LibraryAsset(uid: "folder-still:Photos/1964-11-24/Day-2.png", relPath: "Photos/1964-11-24/Day-2.png")]
        ))
        XCTAssertEqual(
            LibraryFlattenAdmit.asset(
                relativePath: "Photos/1964-11-24/Day-2.png",
                rows: [LibraryAsset(uid: "abc123", relPath: "Photos/1964-11-24/Day-2.png")]
            )?.uid,
            "abc123"
        )
    }

    func testAdmitUsesTheExistingRowWithoutARescan() async throws {
        let fake = AdmitStore(rowOnCall: 1)
        let client = HelperClient(credentials: HelperCredentials(host: "127.0.0.1", token: "token-value")) { request in
            fake.send(request)
        }
        let target = try XCTUnwrap(LibraryFlattenAdmit.target(relativePath: "Photos/1964-11-24/Day-2.png"))
        let record = await LibraryFlattenAdmit.record(
            client: client,
            file: URL(fileURLWithPath: "/tmp/Day-2.png"),
            target: target,
            digest: "abc",
            byteSize: 4
        )
        XCTAssertEqual(record?.uid, "abc123")
        XCTAssertEqual(record?.digest, "abc")
        XCTAssertEqual(record?.byteSize, 4)
        XCTAssertEqual(fake.posts, 0)
        XCTAssertEqual(fake.assetQueries.count, 1)
        XCTAssertTrue(fake.assetQueries[0].contains("limit=1"))
        XCTAssertTrue(fake.assetQueries[0].contains("path="))
        XCTAssertTrue(fake.assetQueries[0].contains("Day-2.png"))
        XCTAssertFalse(fake.assetQueries[0].contains("name="))
    }

    func testAdmitRescansTheOneFileWhenTheRowIsMissing() async throws {
        let fake = AdmitStore(rowOnCall: 2)
        let client = HelperClient(credentials: HelperCredentials(host: "127.0.0.1", token: "token-value")) { request in
            fake.send(request)
        }
        let target = try XCTUnwrap(LibraryFlattenAdmit.target(relativePath: "Photos/1964-11-24/Day-2.png"))
        let record = await LibraryFlattenAdmit.record(
            client: client,
            file: URL(fileURLWithPath: "/tmp/Day-2.png"),
            target: target,
            digest: "abc",
            byteSize: 9
        )
        XCTAssertEqual(record?.uid, "abc123")
        XCTAssertEqual(fake.posts, 1)
        let posted = try JSONDecoder().decode(AdmitPost.self, from: fake.body)
        XCTAssertEqual(posted.prefix, "Photos/1964-11-24")
        XCTAssertEqual(posted.paths, ["Photos/1964-11-24/Day-2.png"])
        XCTAssertEqual(fake.assetQueries.count, 2)
        XCTAssertTrue(fake.assetQueries.allSatisfy { $0.contains("limit=1") })
    }

    /// A catalog write can be busy while the helper walks the library. The row from the next read is kept.
    func testAdmitReadsTheRowAfterABusyRescan() async throws {
        let fake = AdmitStore(rowOnCall: 2, firstPostBusy: true)
        let client = HelperClient(credentials: HelperCredentials(host: "127.0.0.1", token: "token-value")) { request in
            fake.send(request)
        }
        let target = try XCTUnwrap(LibraryFlattenAdmit.target(relativePath: "Photos/1964-11-24/Day-2.png"))
        let record = await LibraryFlattenAdmit.record(
            client: client,
            file: URL(fileURLWithPath: "/tmp/Day-2.png"),
            target: target,
            digest: "abc",
            byteSize: 9
        )
        XCTAssertEqual(record?.uid, "abc123")
        XCTAssertEqual(fake.posts, 1)
        XCTAssertEqual(fake.assetQueries.count, 2)
    }
}

private struct AdmitPost: Decodable {
    var prefix: String
    var paths: [String]
}

private final class AdmitStore: @unchecked Sendable {
    private let lock = NSLock()
    private var gets = 0
    private let rowOnCall: Int
    private let firstPostBusy: Bool
    private(set) var posts = 0
    private(set) var body = Data()
    private(set) var assetQueries: [String] = []

    init(rowOnCall: Int, firstPostBusy: Bool = false) {
        self.rowOnCall = rowOnCall
        self.firstPostBusy = firstPostBusy
    }

    func send(_ request: URLRequest) -> HelperResponse {
        let path = request.url?.path ?? ""
        lock.lock()
        defer { lock.unlock() }
        if path == "/v1/folders/rescan-page" {
            posts += 1
            body = request.httpBody ?? Data()
            if firstPostBusy && posts == 1 {
                return HelperResponse(status: 503, body: Data(#"{"error":"busy"}"#.utf8))
            }
            let status = Data(#"{"prefix":"Photos/1964-11-24","runState":"completed","done":1,"total":1,"added":1,"removed":0,"applied":true}"#.utf8)
            return HelperResponse(status: 200, body: status)
        }
        guard path == "/v1/assets" else {
            return HelperResponse(status: 404, body: Data())
        }
        assetQueries.append(request.url?.query ?? "")
        gets += 1
        if gets < rowOnCall {
            return HelperResponse(status: 200, body: Data(#"{"rows":[],"nextCursor":""}"#.utf8))
        }
        let row = Data(#"{"rows":[{"uid":"abc123","relPath":"Photos/1964-11-24/Day-2.png"}],"nextCursor":""}"#.utf8)
        return HelperResponse(status: 200, body: row)
    }
}

private final class EditStore: @unchecked Sendable {
    var edits: [String: Data] = [:]

    func send(_ request: URLRequest) -> HelperResponse {
        let path = request.url?.path ?? ""
        if request.httpMethod == "PUT", path == "/v1/edits/keepuid" {
            edits[path] = request.httpBody ?? Data()
            return HelperResponse(status: 204, body: Data())
        }
        if request.httpMethod == "GET", path == "/v1/edits/keepuid" {
            guard let body = edits[path] else {
                return HelperResponse(status: 404, body: Data())
            }
            return HelperResponse(status: 200, body: body)
        }
        return HelperResponse(status: 404, body: Data())
    }
}
