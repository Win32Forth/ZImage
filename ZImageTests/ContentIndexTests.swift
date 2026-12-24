import XCTest
@testable import ZImager

@MainActor
final class ContentIndexTests: XCTestCase {
    func testPackIsLittleEndianFloat32() {
        XCTAssertEqual(IndexVector.pack([1, 0]), "AACAPwAAAAA=")
    }

    func testTextUsesTheMatchingLabelAxis() {
        let labels = ["beach", "red_car", "sunset"]
        let sunset = ContentQuery.vector(labels: labels, text: "sunset")
        XCTAssertEqual(sunset, [0, 0, 1])
        let car = ContentQuery.vector(labels: labels, text: "red car")
        XCTAssertEqual(car?.map { $0 > 0.9 }, [false, true, false])
        XCTAssertNil(ContentQuery.vector(labels: labels, text: "a"))
        XCTAssertNil(ContentQuery.vector(labels: labels, text: "castle"))
    }

    func testWeakScoresStayOffTheGrid() {
        XCTAssertEqual(
            ContentQuery.visible([("strong", 0.9), ("edge", 0.2), ("weak", 0.19)]),
            ["strong", "edge"]
        )
    }

    func testSuggestionsCompleteAStartedWord() {
        let labels = ["beach", "car", "caramel", "cardboard_box", "toolbox", "red_wine", "red_envelope", "unclassified"]
        XCTAssertEqual(
            ContentSuggest.matches(labels: labels, typed: "car"),
            ["car", "caramel", "cardboard box"]
        )
        XCTAssertEqual(ContentSuggest.matches(labels: labels, typed: "box"), ["cardboard box"])
        XCTAssertEqual(ContentSuggest.matches(labels: labels, typed: "red w"), ["red wine"])
        XCTAssertEqual(ContentSuggest.matches(labels: labels, typed: ""), [])
        XCTAssertEqual(ContentSuggest.matches(labels: labels, typed: "castle"), [])
    }

    func testOpenFolderIsIndexedBeforeTheLibrary() {
        XCTAssertEqual(ContentIndexPlan.folder(displayFolder: "Photos/2024", caughtUp: ""), "Photos/2024")
        XCTAssertEqual(ContentIndexPlan.folder(displayFolder: "Photos/2024", caughtUp: "Photos/2024"), "")
        XCTAssertEqual(ContentIndexPlan.folder(displayFolder: "Photos/2020", caughtUp: "Photos/2024"), "Photos/2020")
    }

    func testVisionLabelsFitTheHelper() throws {
        let space = try XCTUnwrap(VisionTaxonomy.load())
        XCTAssertLessThanOrEqual(space.labels.count, IndexVector.maxDim)
        XCTAssertGreaterThan(space.labels.count, 1)
        XCTAssertTrue(space.model.hasPrefix("vision-"))
        XCTAssertEqual(space.model.count, "vision-".count + 12)
        XCTAssertEqual(space.labels.last, VisionTaxonomy.unclassified)
    }

    func testPendingRouteReportsAnOldHelper() async throws {
        let fake = ContentFake()
        fake.enqueue(HelperResponse(status: 404, body: Data("nope".utf8)))
        let client = HelperClient(credentials: HelperCredentials(host: "192.168.1.20", token: "t"), send: fake.send)
        let pending = try await client.indexPending(model: "vision-aabbcc", folder: "Photos/2024", limit: 16)
        XCTAssertEqual(pending, .missing)
        XCTAssertEqual(fake.paths, ["/v1/index/pending"])
        let url = try XCTUnwrap(fake.urls.first)
        XCTAssertEqual(queryValue("model", url), "vision-aabbcc")
        XCTAssertEqual(queryValue("folder", url), "Photos/2024")
        XCTAssertEqual(queryValue("limit", url), "16")
    }

    func testPendingRouteListsUids() async throws {
        let body = Data(#"{"model":"vision-aabbcc","uids":["raw","near"]}"#.utf8)
        let fake = ContentFake()
        fake.enqueue(HelperResponse(status: 200, body: body))
        let client = HelperClient(credentials: HelperCredentials(host: "192.168.1.20", token: "t"), send: fake.send)
        let pending = try await client.indexPending(model: "vision-aabbcc", folder: "", limit: 16)
        XCTAssertEqual(pending, .value(IndexPendingPage(model: "vision-aabbcc", uids: ["raw", "near"])))
    }

    func testPutVectorSendsThePackedFloats() async throws {
        let fake = ContentFake()
        fake.enqueue(HelperResponse(status: 200, body: Data(#"{"uid":"sun","model":"vision-test","dim":2}"#.utf8)))
        let client = HelperClient(credentials: HelperCredentials(host: "192.168.1.20", token: "t"), send: fake.send)
        let stored = try await client.putVector(uid: "sun", model: "vision-test", values: [1, 0])
        XCTAssertEqual(stored, .value(2))
        let body = try XCTUnwrap(fake.bodies.first)
        let json = try XCTUnwrap(String(data: body, encoding: .utf8))
        XCTAssertTrue(json.contains("AACAPwAAAAA="))
        XCTAssertTrue(json.contains("vision-test"))
    }
}

@MainActor
final class ContentSearchTests: XCTestCase {
    func testSearchKeepsAStrongLabelMatch() async throws {
        let search = Data(#"{"model":"vision-test","matches":[{"uid":"sun","score":0.9},{"uid":"weak","score":0.1}]}"#.utf8)
        let asset = Data(#"{"uid":"sun","relPath":"Photos/2024/sun.jpg","ext":"jpg","mediaClass":"image","thumbRel":".zimage/cache/sun.jpg","isKeeper":false,"pinned":false}"#.utf8)
        let fake = ContentFake()
        fake.enqueue(HelperResponse(status: 200, body: search))
        fake.enqueue(HelperResponse(status: 200, body: asset))
        fake.enqueue(HelperResponse(status: 200, body: Data([0xFF, 0xD8])))
        let browser = browser(fake)
        browser.prepareContentSpace(ContentSpace(model: "vision-test", labels: ["beach", "sunset", "unclassified"]))
        browser.displayFolder = "Photos/2024"
        browser.contentQuery = "sunset"
        await browser.searchContent()
        XCTAssertFalse(browser.contentSearchBusy)
        XCTAssertEqual(browser.contentHits?.map(\.uid), ["sun"])
        XCTAssertEqual(browser.listedAssets.map(\.uid), ["sun"])
        XCTAssertNil(browser.notice)
        XCTAssertEqual(fake.paths, ["/v1/index/search", "/v1/assets/sun", "/v1/assets/sun/thumbnail"])
    }

    func testSearchTellsTheUserWhenTheHelperHasNoRoute() async throws {
        let fake = ContentFake()
        fake.enqueue(HelperResponse(status: 404, body: Data()))
        let browser = browser(fake)
        browser.prepareContentSpace(ContentSpace(model: "vision-test", labels: ["sunset", "unclassified"]))
        browser.contentQuery = "sunset"
        await browser.searchContent()
        XCTAssertFalse(browser.contentSearchBusy)
        XCTAssertNil(browser.contentHits)
        XCTAssertEqual(browser.notice, ContentIndexCopy.helperUpdate)
        XCTAssertTrue(browser.notice?.contains(HelperRelease.version) == true)
    }

    func testUnknownWordsDoNotCallTheHelper() async throws {
        let fake = ContentFake()
        let browser = browser(fake)
        browser.prepareContentSpace(ContentSpace(model: "vision-test", labels: ["sunset", "unclassified"]))
        browser.contentQuery = "castle"
        await browser.searchContent()
        XCTAssertFalse(browser.contentSearchBusy)
        XCTAssertEqual(browser.contentHits, [])
        XCTAssertEqual(browser.notice, ContentIndexCopy.labelMiss)
    }

    func testChoosingASuggestionFillsTheFieldAndClosesTheList() {
        let fake = ContentFake()
        let browser = browser(fake)
        browser.prepareContentSpace(ContentSpace(
            model: "vision-test",
            labels: ["car", "cardboard_box", "toolbox", "unclassified"]
        ))
        browser.contentQuery = "box"
        browser.refreshContentSuggestions()
        XCTAssertEqual(browser.contentSuggestions, ["cardboard box"])
        browser.chooseContentSuggestion("cardboard box")
        XCTAssertEqual(browser.contentQuery, "cardboard box")
        XCTAssertEqual(browser.contentSuggestions, [])
        browser.refreshContentSuggestions()
        XCTAssertEqual(browser.contentSuggestions, [])
        browser.contentQuery = "car"
        browser.refreshContentSuggestions()
        XCTAssertEqual(browser.contentSuggestions, ["car", "cardboard box"])
        XCTAssertEqual(fake.paths, [])
    }

    private func browser(_ fake: ContentFake) -> LibraryBrowser {
        LibraryBrowser(
            client: HelperClient(credentials: HelperCredentials(host: "192.168.1.20", token: "t"), send: fake.send),
            libraryRoot: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            openFile: { _, _ in }
        )
    }
}

private func queryValue(_ name: String, _ url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

private final class ContentFake: @unchecked Sendable {
    private let lock = NSLock()
    private var script: [HelperResponse] = []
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

    var bodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return seenBodies
    }

    func enqueue(_ response: HelperResponse) {
        lock.lock()
        script.append(response)
        lock.unlock()
    }

    func send(_ request: URLRequest) async throws -> HelperResponse {
        lock.lock()
        defer { lock.unlock() }
        if let url = request.url { seen.append(url) }
        seenBodies.append(request.httpBody ?? Data())
        guard !script.isEmpty else { throw URLError(.cannotConnectToHost) }
        return script.removeFirst()
    }
}
