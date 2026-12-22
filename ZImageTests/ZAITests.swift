import XCTest
@testable import ZImager

final class ZAITests: XCTestCase {
    func testAFlattenedTIFFIsFoundBesideAStaleCatalogPath() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zai-flat-\(UUID().uuidString)", isDirectory: true)
        let edits = root.appendingPathComponent(".zimage/edits", isDirectory: true)
        let day = root.appendingPathComponent("Photos/day", isDirectory: true)
        try FileManager.default.createDirectory(at: edits, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let selected = day.appendingPathComponent("Day.jpg")
        let tiff = edits.appendingPathComponent("uidflat.zflat")
        try Data("jpeg".utf8).write(to: selected)
        try Data("tiff".utf8).write(to: tiff)
        let found = ZAISource.flattenedTIFF(
            selected: selected,
            uid: "uidflat",
            relativePath: "Photos/elsewhere/Day.jpg"
        )
        XCTAssertEqual(found?.standardizedFileURL.path, tiff.standardizedFileURL.path)
        let other = day.appendingPathComponent("Day.png")
        try Data("png".utf8).write(to: other)
        XCTAssertNil(ZAISource.flattenedTIFF(selected: other, uid: "uidflat", relativePath: "Photos/day/Day.jpg"))
    }

    func testAReadableFlattenedTIFFIsSentInsteadOfTheSelectedFile() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("zai-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let selected = folder.appendingPathComponent("Day.jpg")
        let tiff = folder.appendingPathComponent("uid.zflat")
        try Data("jpeg".utf8).write(to: selected)
        try Data("tiff".utf8).write(to: tiff)
        XCTAssertEqual(ZAISource.file(selected: selected, flattened: tiff), tiff)
        let duplicate = folder.appendingPathComponent("Day-2.tiff")
        try Data("flat".utf8).write(to: duplicate)
        XCTAssertEqual(ZAISource.file(selected: selected, flattened: tiff, duplicate: duplicate), tiff)
        try FileManager.default.removeItem(at: tiff)
        XCTAssertEqual(ZAISource.file(selected: selected, flattened: nil, duplicate: duplicate), duplicate)
        let elsewhere = folder.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let foreign = elsewhere.appendingPathComponent("Day-2.tiff")
        try Data("other".utf8).write(to: foreign)
        XCTAssertEqual(ZAISource.file(selected: selected, flattened: nil, duplicate: foreign), selected)
        XCTAssertEqual(ZAISource.file(selected: selected, flattened: nil), selected)
    }

    func testOnePointFiveKIsSentOnlyForTheTwoPointZeroModel() {
        XCTAssertEqual(
            ZAIPricing.resolutionToSend(model: ZAIModelChoice.standard, selected: .onePointFiveK),
            .oneK
        )
        XCTAssertEqual(
            ZAIPricing.resolutionToSend(model: ZAIModelChoice.two, selected: .onePointFiveK),
            .onePointFiveK
        )
        XCTAssertEqual(ZAIPricing.choices(for: ZAIModelChoice.standard), [.oneK, .twoK])
        XCTAssertEqual(ZAIPricing.choices(for: ZAIModelChoice.two), ZAIResolution.allCases)
    }

    func testTheEditBodyCarriesResolutionAndQualityOnlyForTwoPointZero() throws {
        let older = ZAIRequest.body(
            model: ZAIModelChoice.standard,
            prompt: "Warm the light",
            resolution: .onePointFiveK,
            quality: .medium,
            jpegBase64: "abc"
        )
        let olderData = try JSONSerialization.data(withJSONObject: older)
        let olderJSON = try json(olderData)
        XCTAssertEqual(olderJSON["model"] as? String, "grok-imagine-image")
        XCTAssertEqual(olderJSON["resolution"] as? String, "1k")
        XCTAssertNil(olderJSON["quality"])
        XCTAssertEqual(olderJSON["response_format"] as? String, "b64_json")
        XCTAssertEqual(olderJSON["n"] as? Int, 1)
        let image = olderJSON["image"] as? [String: Any]
        XCTAssertEqual(image?["type"] as? String, "image_url")
        XCTAssertEqual(image?["url"] as? String, "data:image/jpeg;base64,abc")
        XCTAssertFalse(olderData.contains("sk-".data(using: .utf8)!))

        let newer = ZAIRequest.body(
            model: ZAIModelChoice.two,
            prompt: "Warm the light",
            resolution: .twoK,
            quality: .medium,
            jpegBase64: "abc"
        )
        let newerJSON = try json(try JSONSerialization.data(withJSONObject: newer))
        XCTAssertEqual(newerJSON["resolution"] as? String, "2k")
        XCTAssertEqual(newerJSON["quality"] as? String, "medium")
        XCTAssertEqual(
            ZAIRequest.editsURL(server: "https://api.x.ai/v1/")?.absoluteString,
            "https://api.x.ai/v1/images/edits"
        )
        XCTAssertNil(ZAIRequest.editsURL(server: "http://api.x.ai/v1"))
    }

    func testANewPhotoKeepsTheStemAndDoesNotReplaceTheOriginal() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("zai-name-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data([0xFF, 0xD8, 0xFF]).write(to: folder.appendingPathComponent("Day.jpg"))
        let png = ZAIFile.uniqueURL(directory: folder, stem: ZAIFile.stem(of: "Day.jpg"), ext: "png")
        XCTAssertEqual(png.lastPathComponent, "Day-2.png")
        try Data([0x89]).write(to: png)
        let next = ZAIFile.uniqueURL(directory: folder, stem: "Day", ext: "png")
        XCTAssertEqual(next.lastPathComponent, "Day-3.png")
        let jpeg = ZAIFile.uniqueURL(directory: folder, stem: ZAIFile.stem(of: "Day.jpg"), ext: "jpg")
        XCTAssertEqual(jpeg.lastPathComponent, "Day-2.jpg")
        let pngMagic = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        XCTAssertEqual(ZAIFile.fileExtension(for: pngMagic), "png")
        XCTAssertEqual(ZAIFile.fileExtension(for: Data([0xFF, 0xD8])), "jpg")
        XCTAssertEqual(ZAIFile.stem(of: "My Day.tif"), "My Day")
        let saved = try XCTUnwrap(ZAIResponse.imageData(json: Data(
            #"{"data":[{"b64_json":"aGVsbG8="}]}"#.utf8
        )))
        XCTAssertEqual(String(data: saved, encoding: .utf8), "hello")
    }

    func testPreferencesRoundTripWithoutTheStandardDefaults() {
        let suite = "zai-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let stored = ZAIPreferences(
            model: ZAIModelChoice.two,
            resolution: .twoK,
            quality: .medium,
            server: "https://api.grok.com/v1"
        )
        stored.save(defaults)
        XCTAssertEqual(ZAIPreferences.load(defaults), stored)
        defaults.set(ZAIResolution.onePointFiveK.rawValue, forKey: ZAIPreferences.resolutionKey)
        defaults.set(ZAIModelChoice.standard, forKey: ZAIPreferences.modelKey)
        XCTAssertEqual(ZAIPreferences.load(defaults).resolution, .oneK)
    }

    func testTheCaptionSaysTheNewFileIsSavedBesideThisPhoto() {
        let line = ZAIPricing.caption(model: ZAIModelChoice.standard, resolution: .oneK, quality: nil)
        XCTAssertTrue(line.contains("beside this photo"))
        XCTAssertTrue(line.contains("flattened TIFF"))
        XCTAssertTrue(line.contains("API credits"))
        XCTAssertTrue(line.contains("$0.02"))
        XCTAssertFalse(line.contains("photos folder"))
    }

    func testAnEditWritesANewFileAndLeavesTheOriginal() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("zai-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let selected = folder.appendingPathComponent("Day.jpg")
        let picture = try tinyJPEG()
        try picture.write(to: selected)
        let payload = picture.base64EncodedString()
        ZAIStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/images/edits")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer super-secret")
            let json = """
            {"data":[{"b64_json":"\(payload)"}]}
            """
            return (200, Data(json.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ZAIStub.self]
        let session = URLSession(configuration: configuration)
        let context = ZAIApplyContext(selected: selected, send: selected, catalogFolder: "Photos/day", flattened: false)
        let result = try await ZAIClient.edit(
            context: context,
            prompt: "Warm the light",
            preferences: .standard,
            apiKey: "super-secret",
            session: session
        )
        XCTAssertEqual(result.file.lastPathComponent, "Day-2.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: selected.path))
        XCTAssertEqual(try Data(contentsOf: selected), picture)
        XCTAssertFalse(try Data(contentsOf: result.file).isEmpty)
        XCTAssertFalse(result.previewJPEG.isEmpty)
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func tinyJPEG() throws -> Data {
        let color = CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: 2,
                height: 2,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let image = context.makeImage() else {
            throw ZAIError.message("no image")
        }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        guard let filled = context.makeImage() else { throw ZAIError.message("no image") }
        _ = image
        return try ZAIEncode.jpegData(filled)
    }
}

private final class ZAIStub: URLProtocol {
    static var handler: ((URLRequest) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let outcome = Self.handler?(request) ?? (500, Data())
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://api.x.ai/v1/images/edits")!,
            statusCode: outcome.0,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: outcome.1)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
