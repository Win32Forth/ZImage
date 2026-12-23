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

    func testSavedPromptsStartWithTheFivePhrasesAndStayWhenSaved() {
        let suite = "zai-prompts-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ZAIPromptList.load(defaults), ZAIPromptList.starters)
        XCTAssertEqual(
            ZAIPromptList.starters,
            [
                "Correct color and contrast.",
                "Correct color and contrast. Do not change any facial features.",
                "Enhance image detail, correct color and contrast. Do not change any facial features.",
                "Remove dust and scratches, enhance image detail, correct color and contrast. Do not change any facial features.",
                "Remove <object> from the image.",
            ]
        )
        var prompts = ZAIPromptList.load(defaults)
        XCTAssertTrue(ZAIPromptList.remember(ZAIPromptList.starters[0], in: &prompts))
        XCTAssertEqual(prompts.filter { $0 == ZAIPromptList.starters[0] }.count, 2)
        XCTAssertFalse(ZAIPromptList.remember("   ", in: &prompts))
        XCTAssertTrue(ZAIPromptList.remember("  Make the sky clearer.  ", in: &prompts))
        XCTAssertEqual(prompts.last, "Make the sky clearer.")
        prompts.removeAll { $0 == ZAIPromptList.starters[0] }
        ZAIPromptList.save(prompts, defaults)
        let reloaded = ZAIPromptList.load(defaults)
        XCTAssertFalse(reloaded.contains(ZAIPromptList.starters[0]))
        XCTAssertTrue(reloaded.contains("Make the sky clearer."))
        ZAIPromptList.save([], defaults)
        XCTAssertEqual(ZAIPromptList.load(defaults), [])
        XCTAssertEqual(ZAIPromptList.append("  Second. ", to: "First."), "First. Second.")
        XCTAssertEqual(ZAIPromptList.append("Second.", to: "  "), "Second.")
        XCTAssertEqual(ZAIPromptList.append("   ", to: "First."), "First.")
    }

    @MainActor
    func testAddPresetStoresThePromptIncludingADuplicate() {
        let suite = "zai-append-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = ZAISession(defaults: defaults)
        session.prompt = ""
        session.useSavedPrompt(ZAIPromptList.starters[0])
        session.useSavedPrompt("Do not change any facial features.")
        XCTAssertEqual(
            session.prompt,
            "Correct color and contrast. Do not change any facial features."
        )
        let before = session.savedPrompts.count
        session.prompt = "   "
        session.addPreset()
        XCTAssertEqual(session.savedPrompts.count, before)
        session.prompt = "Leave the faces alone."
        session.addPreset()
        session.addPreset()
        XCTAssertEqual(session.savedPrompts.filter { $0 == "Leave the faces alone." }.count, 2)
        session.removeSavedPrompt("Leave the faces alone.")
        XCTAssertEqual(session.savedPrompts.filter { $0 == "Leave the faces alone." }.count, 1)
    }

    func testASavedPromptRowDrawsItsTextBesideTheTrashCan() {
        let row = ZAIPromptMenuRow(
            prompt: "Correct color and contrast.",
            onChoose: {},
            onRemove: {}
        )
        let label = row.subviews.compactMap { $0 as? NSTextField }.first
        XCTAssertEqual(label?.stringValue, "Correct color and contrast.")
        XCTAssertGreaterThan(label?.frame.width ?? 0, 100)
        XCTAssertGreaterThan(label?.frame.height ?? 0, 8)
        XCTAssertGreaterThan(row.frame.height, 16)
        XCTAssertTrue(row.subviews.contains { $0 is NSImageView })
    }

    func testALongPresetRowShowsEveryLine() {
        let prompt = String(repeating: "Keep every face exactly as photographed. ", count: 12)
        let row = ZAIPromptMenuRow(prompt: prompt, onChoose: {}, onRemove: {})
        let label = row.subviews.compactMap { $0 as? NSTextField }.first
        XCTAssertEqual(label?.stringValue, prompt)
        XCTAssertEqual(label?.maximumNumberOfLines, 0)
        XCTAssertEqual(label?.cell?.truncatesLastVisibleLine, false)
        XCTAssertGreaterThan(label?.frame.height ?? 0, 68)
        XCTAssertEqual(row.frame.height, (label?.frame.height ?? 0) + 10)
    }

    func testTheCreditBalanceNegatesTheLedgerAndSubtractsThisMonthsUse() throws {
        let preview = Data(
            #"{"coreInvoice":{"prepaidCredits":{"val":"-1000"},"prepaidCreditsUsed":{"val":"-70"},"amountAfterVat":"25"},"total":{"val":"-486"}}"#.utf8
        )
        let apiCredits = try XCTUnwrap(ZAIBalance.parse(previewJSON: preview))
        XCTAssertEqual(ZAIBalance.format(dollars: apiCredits.dollars), "$9.30")
        XCTAssertTrue(apiCredits.live)
        XCTAssertNil(ZAIBalance.parse(previewJSON: Data("{}".utf8)))
        XCTAssertNil(ZAIBalance.parse(previewJSON: Data(#"{"coreInvoice":{"prepaidCreditsUsed":{"val":"-70"}}}"#.utf8)))
        XCTAssertNil(ZAIBalance.parse(previewJSON: Data("not-json".utf8)))
        let unused = try XCTUnwrap(ZAIBalance.parse(previewJSON: Data(
            #"{"coreInvoice":{"prepaidCredits":{"val":"-250"}}}"#.utf8
        )))
        XCTAssertEqual(ZAIBalance.format(dollars: unused.dollars), "$2.50")
        XCTAssertEqual(ZAIBalance.teamID(json: Data(#"{"team_id":"team-1"}"#.utf8)), "team-1")
        let posted = try XCTUnwrap(ZAIBalance.parse(balanceJSON: Data(#"{"total":{"val":"-800"},"changes":[]}"#.utf8)))
        XCTAssertEqual(ZAIBalance.format(dollars: posted.dollars), "$8.00")
        XCTAssertFalse(posted.live)
        XCTAssertNil(ZAIBalance.parse(balanceJSON: Data(#"{"changes":[]}"#.utf8)))
        XCTAssertEqual(
            ZAIBalance.teamIDs(json: Data(#"{"teams":[{"id":"found-team","name":"API"},{"teamId":"account-team"}]}"#.utf8)),
            ["found-team", "account-team"]
        )
        XCTAssertEqual(ZAIBalance.teamIDs(json: Data(#"{"acls":["team-token:endpoint:BillingRead"]}"#.utf8)), [])
        XCTAssertEqual(
            ZAIBalance.apiKeyURL(server: "https://api.x.ai/v1/")?.absoluteString,
            "https://api.x.ai/v1/api-key"
        )
        XCTAssertNil(ZAIBalance.apiKeyURL(server: "http://api.x.ai/v1"))
        XCTAssertEqual(
            ZAIBalance.balanceURL(teamID: "team-1")?.absoluteString,
            "https://management-api.x.ai/v1/billing/teams/team-1/prepaid/balance"
        )
    }

    func testTheCreditBalanceReadUsesTheTeamFromThePictureKey() async throws {
        ZAIStub.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer picture-key")
            switch request.url?.path {
            case "/v1/api-key":
                return (200, Data(#"{"team_id":"team-1"}"#.utf8))
            case "/v1/billing/teams/team-1/prepaid/balance":
                return (200, Data(#"{"total":{"val":"-486"}}"#.utf8))
            case "/v1/billing/teams/team-1/postpaid/invoice/preview":
                return (200, Data(#"{"coreInvoice":{"prepaidCredits":{"val":"-250"},"prepaidCreditsUsed":{"val":"-50"},"amountAfterVat":"0"}}"#.utf8))
            default:
                return (404, Data())
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ZAIStub.self]
        let session = URLSession(configuration: configuration)
        let reading = try await ZAIBalanceClient.read(
            apiKey: "picture-key",
            billingKey: "picture-key",
            server: "https://api.x.ai/v1",
            session: session
        )
        XCTAssertEqual(ZAIBalance.format(dollars: reading.dollars), "$2.00")
        XCTAssertTrue(reading.live)
    }

    func testAManagementKeyNamesItsOwnTeam() throws {
        XCTAssertEqual(
            ZAIBalance.managementTeamID(json: Data(#"{"scope":"SCOPE_TEAM","scopeId":"team-9","teamId":"other"}"#.utf8)),
            "team-9"
        )
        XCTAssertEqual(
            ZAIBalance.managementTeamID(json: Data(#"{"teamId":"team-2"}"#.utf8)),
            "team-2"
        )
        XCTAssertNil(
            ZAIBalance.managementTeamID(json: Data(#"{"scope":"SCOPE_ORGANIZATION","scopeId":"org-1"}"#.utf8))
        )
        XCTAssertEqual(
            ZAIBalance.managementTeamID(json: Data(#"{"scope":"SCOPE_ORGANIZATION","scopeId":"org-1","team_id":"team-3"}"#.utf8)),
            "team-3"
        )
        XCTAssertFalse(ZAIBalance.loopbackOnly(json: Data(#"{"ipRanges":null}"#.utf8)))
        XCTAssertTrue(ZAIBalance.loopbackOnly(json: Data(
            #"{"ipRanges":{"ipRanges":[{"address":{"ipv4":"127.0.0.1"},"prefixLength":32}]}}"#.utf8
        )))
        XCTAssertFalse(ZAIBalance.loopbackOnly(json: Data(
            #"{"ipRanges":{"ipRanges":[{"address":{"ipv4":"203.0.113.4"},"prefixLength":32}]}}"#.utf8
        )))
    }

    func testTheCreditBalanceReadUsesTheApiKeyTeamNotTheAccountTeam() async throws {
        var paths: [String] = []
        ZAIStub.handler = { request in
            paths.append(request.url?.path ?? "")
            let auth = request.value(forHTTPHeaderField: "Authorization")
            switch request.url?.path {
            case "/auth/management-keys/validation":
                XCTAssertEqual(auth, "Bearer management-key")
                return (200, Data(#"{"scope":"SCOPE_TEAM","scopeId":"account-team"}"#.utf8))
            case "/v1/api-key":
                XCTAssertEqual(auth, "Bearer picture-key")
                return (200, Data(#"{"team_id":"api-team"}"#.utf8))
            case "/v1/billing/teams/api-team/postpaid/invoice/preview":
                XCTAssertEqual(auth, "Bearer management-key")
                return (200, Data(#"{"coreInvoice":{"prepaidCredits":{"val":"-1200"},"prepaidCreditsUsed":{"val":"-200"}}}"#.utf8))
            case "/v1/billing/teams/account-team/postpaid/invoice/preview":
                return (200, Data(#"{"coreInvoice":{"prepaidCredits":{"val":"-486"}}}"#.utf8))
            default:
                return (404, Data())
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ZAIStub.self]
        let session = URLSession(configuration: configuration)
        let reading = try await ZAIBalanceClient.read(
            apiKey: "picture-key",
            billingKey: "management-key",
            server: "https://api.x.ai/v1",
            session: session
        )
        XCTAssertEqual(ZAIBalance.format(dollars: reading.dollars), "$10.00")
        XCTAssertTrue(reading.live)
        XCTAssertTrue(paths.contains("/v1/api-key"))
        XCTAssertFalse(paths.contains { $0.contains("account-team") })
    }

    func testARefusedInvoiceUsesThePostedBalanceOfTheApiKeyTeam() async throws {
        var paths: [String] = []
        ZAIStub.handler = { request in
            paths.append(request.url?.path ?? "")
            switch request.url?.path {
            case "/auth/management-keys/validation":
                return (200, Data(#"{"scope":"SCOPE_TEAM","scopeId":"account-team","ownerUserId":"user-1"}"#.utf8))
            case "/v1/api-key":
                return (200, Data(#"{"team_id":"api-team"}"#.utf8))
            case "/v1/billing/teams/api-team/postpaid/invoice/preview":
                return (403, Data())
            case "/v1/billing/teams/api-team/prepaid/balance":
                return (200, Data(#"{"total":{"val":"-2500"}}"#.utf8))
            default:
                return (200, Data(#"{"coreInvoice":{"prepaidCredits":{"val":"-486"}}}"#.utf8))
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ZAIStub.self]
        let session = URLSession(configuration: configuration)
        let reading = try await ZAIBalanceClient.read(
            apiKey: "picture-key",
            billingKey: "management-key",
            server: "https://api.x.ai/v1",
            session: session
        )
        XCTAssertEqual(ZAIBalance.format(dollars: reading.dollars), "$25.00")
        XCTAssertFalse(reading.live)
        XCTAssertTrue(paths.contains("/v1/billing/teams/api-team/prepaid/balance"))
        XCTAssertFalse(paths.contains { $0.contains("account-team") && $0.contains("billing") })
        XCTAssertFalse(paths.contains("/auth/teams"))
    }

    func testARoleAndTeamReplyCanNameATeamTheManagementKeyCanBill() async throws {
        ZAIStub.handler = { request in
            switch request.url?.path {
            case "/auth/management-keys/validation":
                return (200, Data(#"{"scope":"SCOPE_TEAM","scopeId":"account-team","ownerUserId":"user-1"}"#.utf8))
            case "/v1/api-key":
                return (200, Data(#"{"team_id":"api-team"}"#.utf8))
            case "/v1/billing/teams/api-team/postpaid/invoice/preview",
                 "/v1/billing/teams/api-team/prepaid/balance",
                 "/v1/billing/teams/account-team/postpaid/invoice/preview",
                 "/v1/billing/teams/account-team/prepaid/balance":
                return (403, Data())
            case "/auth/teams":
                return (200, Data(#"{"teams":[{"id":"account-team","name":"Grok"},{"id":"found-team","name":"API"}]}"#.utf8))
            case "/v1/billing/teams/found-team/postpaid/invoice/preview":
                return (200, Data(#"{"coreInvoice":{"prepaidCredits":{"val":"-1500"},"prepaidCreditsUsed":{"val":"-100"}}}"#.utf8))
            default:
                return (404, Data())
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ZAIStub.self]
        let session = URLSession(configuration: configuration)
        let reading = try await ZAIBalanceClient.read(
            apiKey: "picture-key",
            billingKey: "management-key",
            server: "https://api.x.ai/v1",
            session: session
        )
        XCTAssertEqual(ZAIBalance.format(dollars: reading.dollars), "$14.00")
        XCTAssertTrue(reading.live)
    }

    func testAManagementKeyOnAnotherTeamDoesNotShowThatTeamsBalance() async throws {
        ZAIStub.handler = { request in
            switch request.url?.path {
            case "/auth/management-keys/validation":
                return (200, Data(#"{"scope":"SCOPE_TEAM","scopeId":"account-team","ownerUserId":"user-1"}"#.utf8))
            case "/v1/api-key":
                return (200, Data(#"{"team_id":"api-team"}"#.utf8))
            case "/auth/teams", "/v1/teams", "/auth/users/user-1/teams":
                return (404, Data())
            default:
                return (403, Data(#"{"coreInvoice":{"prepaidCredits":{"val":"-486"}}}"#.utf8))
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ZAIStub.self]
        let session = URLSession(configuration: configuration)
        do {
            _ = try await ZAIBalanceClient.read(
                apiKey: "picture-key",
                billingKey: "management-key",
                server: "https://api.x.ai/v1",
                session: session
            )
            XCTFail("A refused API team must not fall back to the management key's team.")
        } catch {
            let text = (error as? ZAIError)?.errorDescription ?? ""
            XCTAssertTrue(text.contains("different team"))
            XCTAssertTrue(text.contains("HTTP 403"))
            XCTAssertFalse(text.contains("4.86"))
        }
    }

    func testALoopbackManagementKeyIsRefusedBeforeTheBalanceIsRead() async throws {
        var paths: [String] = []
        ZAIStub.handler = { request in
            paths.append(request.url?.path ?? "")
            let body = #"{"scope":"SCOPE_TEAM","scopeId":"team-9","ipRanges":{"ipRanges":[{"address":{"ipv4":"127.0.0.1"},"prefixLength":32}]}}"#
            return (200, Data(body.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ZAIStub.self]
        let session = URLSession(configuration: configuration)
        do {
            _ = try await ZAIBalanceClient.read(
                apiKey: "picture-key",
                billingKey: "management-key",
                server: "https://api.x.ai/v1",
                session: session
            )
            XCTFail("A localhost-only management key must not be treated as a balance.")
        } catch {
            XCTAssertTrue((error as? ZAIError)?.errorDescription?.contains("127.0.0.1") == true)
        }
        XCTAssertEqual(paths, ["/auth/management-keys/validation"])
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
