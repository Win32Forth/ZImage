//
//  ZAI.swift
//  ZImager
//
//  Grok picture edits for the open photograph. The call is the image edits
//  route only. A readable flattened TIFF is the source. Otherwise the
//  selected file is the source. The reply is a new file beside that photo.
//

import CoreImage
import Foundation
import ImageIO
import Security
import UniformTypeIdentifiers

enum ZAIResolution: String, Codable, CaseIterable, Identifiable {
    case oneK = "1k"
    case onePointFiveK = "1.5k"
    case twoK = "2k"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneK: return "1K"
        case .onePointFiveK: return "1.5K"
        case .twoK: return "2K"
        }
    }
}

enum ZAIQuality: String, Codable, CaseIterable, Identifiable {
    case low
    case medium

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        }
    }
}

enum ZAIModelChoice {
    static let standard = "grok-imagine-image"
    static let two = "grok-imagine-image-2.0"
    static let known = [standard, two]
}

/// Prices copied from the Grok image list on 2026-12-21. The same rows ZChat shows.
enum ZAIPricing {
    static func resolutionToSend(model: String, selected: ZAIResolution) -> ZAIResolution {
        if model.contains("2.0") { return selected }
        return selected == .onePointFiveK ? .oneK : selected
    }

    static func choices(for model: String) -> [ZAIResolution] {
        model.contains("2.0") ? ZAIResolution.allCases : [.oneK, .twoK]
    }

    static func outputDollars(model: String, resolution: ZAIResolution, quality: ZAIQuality) -> String? {
        if model.contains("2.0") {
            switch (resolution, quality) {
            case (.oneK, .low): return "$0.04"
            case (.onePointFiveK, .low): return "$0.05"
            case (.twoK, .low): return "$0.06"
            case (.oneK, .medium): return "$0.06"
            case (.onePointFiveK, .medium): return "$0.07"
            case (.twoK, .medium): return "$0.08"
            }
        }
        if model == ZAIModelChoice.standard {
            return "$0.02"
        }
        return nil
    }

    static func inputDollars(model: String) -> String? {
        if model.contains("2.0") { return "$0.01" }
        if model == ZAIModelChoice.standard { return "$0.002" }
        return nil
    }

    static func caption(model: String, resolution: ZAIResolution, quality: ZAIQuality?) -> String {
        let qualityText = quality.map { ", \($0.title.lowercased()) quality" } ?? ""
        let lead = "Grok \(model) at \(resolution.title)\(qualityText)."
        let save = "A flattened TIFF is sent when this photo has one. Otherwise the selected file is sent. The new file is saved beside this photo. The original stays."
        guard let output = outputDollars(model: model, resolution: resolution, quality: quality ?? .low),
              let input = inputDollars(model: model) else {
            return "\(lead) This model is not on the saved price list. Check the Grok pricing page before a call. \(save)"
        }
        return "\(lead) A new picture is about \(output). An edit adds about \(input) for the source image. API credits. A chat subscription does not pay this. \(save)"
    }
}

/// Prompts the ZAI pull-down offers. The five starters are used until the list is saved.
/// A saved empty list stays empty. New Session does not clear this list.
nonisolated enum ZAIPromptList {
    static let storageKey = "ZImager.zai.prompts"
    static let starters = [
        "Correct color and contrast.",
        "Correct color and contrast. Do not change any facial features.",
        "Enhance image detail, correct color and contrast. Do not change any facial features.",
        "Remove dust and scratches, enhance image detail, correct color and contrast. Do not change any facial features.",
        "Remove <object> from the image.",
    ]

    static func load(_ defaults: UserDefaults) -> [String] {
        guard defaults.object(forKey: storageKey) != nil else { return starters }
        return (defaults.stringArray(forKey: storageKey) ?? []).compactMap { item in
            let text = item.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }

    static func save(_ prompts: [String], _ defaults: UserDefaults) {
        defaults.set(prompts, forKey: storageKey)
    }

    /// Adds the prompt text, including a copy of one already in the list.
    static func remember(_ text: String, in prompts: inout [String]) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        prompts.append(trimmed)
        return true
    }

    /// Puts a preset after the text already in the box, with one space between them.
    static func append(_ addition: String, to prompt: String) -> String {
        let next = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.isEmpty else { return prompt }
        let current = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return next }
        return current + " " + next
    }
}

struct ZAIPreferences: Equatable {
    nonisolated static let defaultServer = "https://api.x.ai/v1"
    static let modelKey = "ZImager.zai.model"
    static let resolutionKey = "ZImager.zai.resolution"
    static let qualityKey = "ZImager.zai.quality"
    static let serverKey = "ZImager.zai.server"

    var model: String
    var resolution: ZAIResolution
    var quality: ZAIQuality
    var server: String

    static let standard = ZAIPreferences(
        model: ZAIModelChoice.standard,
        resolution: .oneK,
        quality: .low,
        server: defaultServer
    )

    static func load(_ defaults: UserDefaults) -> ZAIPreferences {
        var prefs = standard
        if let model = defaults.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            prefs.model = model
        }
        if let raw = defaults.string(forKey: resolutionKey), let resolution = ZAIResolution(rawValue: raw) {
            prefs.resolution = resolution
        }
        if let raw = defaults.string(forKey: qualityKey), let quality = ZAIQuality(rawValue: raw) {
            prefs.quality = quality
        }
        if let server = defaults.string(forKey: serverKey)?.trimmingCharacters(in: .whitespacesAndNewlines), !server.isEmpty {
            prefs.server = server
        }
        prefs.resolution = ZAIPricing.resolutionToSend(model: prefs.model, selected: prefs.resolution)
        return prefs
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(model, forKey: Self.modelKey)
        defaults.set(resolution.rawValue, forKey: Self.resolutionKey)
        defaults.set(quality.rawValue, forKey: Self.qualityKey)
        defaults.set(server, forKey: Self.serverKey)
    }
}

/// The open photograph, and the flattened TIFF when that file is readable.
enum ZAISource {
    /// The library `.zflat` wins. Otherwise the TIFF Flatten Duplicate just wrote beside this photo.
    /// A different file name never receives either one.
    static func file(selected: URL, flattened: URL?, duplicate: URL? = nil) -> URL {
        if let flattened, FileManager.default.isReadableFile(atPath: flattened.path) {
            return flattened
        }
        if let duplicate, beside(selected, duplicate) {
            return duplicate
        }
        return selected
    }

    /// `<uid>.zflat` for this photograph. A catalog path that no longer matches
    /// the file still finds that one TIFF by walking up to `.zimage/edits`.
    /// This does not read the other sidecars. Image view calls it on the main thread.
    /// A different file name does not borrow another photograph's TIFF.
    static func flattenedTIFF(selected: URL, uid: String?, relativePath: String?) -> URL? {
        let file = selected.standardizedFileURL.resolvingSymlinksInPath()
        guard let uid, !uid.isEmpty, ZAIFile.sameFileName(file, relativePath: relativePath) else { return nil }
        var folders: [URL] = []
        if let relativePath, let direct = FlattenedMaster.editsDirectory(file: file, relativePath: relativePath) {
            folders.append(direct)
        }
        if let near = FlattenedMaster.editsFolder(near: file) {
            folders.append(near)
        }
        var seen = Set<String>()
        for folder in folders {
            let key = folder.standardizedFileURL.resolvingSymlinksInPath().path
            guard seen.insert(key).inserted else { continue }
            if let tiff = FlattenedMaster.tiffURL(uid: uid, editsFolder: folder) {
                return tiff
            }
        }
        return nil
    }

    private static func beside(_ selected: URL, _ duplicate: URL) -> Bool {
        guard FileManager.default.isReadableFile(atPath: duplicate.path) else { return false }
        let photo = selected.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path
        let folder = duplicate.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path
        return photo == folder
    }
}

struct ZAIApplyContext: Equatable {
    var selected: URL
    var send: URL
    var catalogFolder: String?
    var flattened: Bool
}

enum ZAIRequest {
    static func body(
        model: String,
        prompt: String,
        resolution: ZAIResolution,
        quality: ZAIQuality,
        jpegBase64: String
    ) -> [String: Any] {
        let sent = ZAIPricing.resolutionToSend(model: model, selected: resolution)
        var body: [String: Any] = [
            "model": model,
            "prompt": prompt,
            "response_format": "b64_json",
            "n": 1,
            "resolution": sent.rawValue,
            "image": [
                "url": "data:image/jpeg;base64,\(jpegBase64)",
                "type": "image_url",
            ],
        ]
        if model.contains("2.0") {
            let sentQuality = quality.rawValue.isEmpty ? ZAIQuality.low.rawValue : quality.rawValue
            body["quality"] = sentQuality
        }
        return body
    }

    nonisolated static func editsURL(server: String) -> URL? {
        guard let base = httpsBase(server) else { return nil }
        return URL(string: base + "/images/edits")
    }

    nonisolated static func httpsBase(_ server: String) -> String? {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = ZAIPreferences.defaultServer }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base), url.scheme == "https" else { return nil }
        return base
    }
}

/// Prepaid Grok credits. The balance ledger stores a purchase as a negative cent amount.
nonisolated enum ZAIBalance {
    static let consoleURL = URL(string: "https://console.x.ai")!
    static let managementHost = "https://management-api.x.ai"

    struct Reading: Equatable {
        var dollars: Decimal
        /// True when this month's unposted use was subtracted from the posted ledger.
        var live: Bool
    }

    static let validationURL = URL(string: "\(managementHost)/auth/management-keys/validation")!

    static func apiKeyURL(server: String) -> URL? {
        guard let base = ZAIRequest.httpsBase(server) else { return nil }
        return URL(string: base + "/api-key")
    }

    static func balanceURL(teamID: String) -> URL? {
        guard let team = pathTeam(teamID) else { return nil }
        return URL(string: "\(managementHost)/v1/billing/teams/\(team)/prepaid/balance")
    }

    static func previewURL(teamID: String) -> URL? {
        guard let team = pathTeam(teamID) else { return nil }
        return URL(string: "\(managementHost)/v1/billing/teams/\(team)/postpaid/invoice/preview")
    }

    static func teamID(json: Data) -> String? {
        guard let object = jsonObject(json) else { return nil }
        return text(object["team_id"]) ?? text(object["teamId"])
    }

    static func ownerUserID(json: Data) -> String? {
        guard let object = jsonObject(json) else { return nil }
        return text(object["ownerUserId"]) ?? text(object["owner_user_id"])
    }

    /// Team ids named by a Role & Team reply. A user id or an ACL string is not a team.
    static func teamIDs(json: Data) -> [String] {
        guard let value = try? JSONSerialization.jsonObject(with: json) else { return [] }
        var found: [String] = []
        collectTeamIDs(value, into: &found)
        return found
    }

    /// The team on a management-key validation reply. An organization id is not a team id.
    static func managementTeamID(json: Data) -> String? {
        guard let object = jsonObject(json) else { return nil }
        let scope = text(object["scope"])
        if scope == "SCOPE_TEAM", let scopeID = text(object["scopeId"]) { return scopeID }
        if let team = text(object["teamId"]) ?? text(object["team_id"]) { return team }
        if scope != "SCOPE_ORGANIZATION", let scopeID = text(object["scopeId"]) { return scopeID }
        return nil
    }

    /// True when every allowed address is this Mac talking to itself.
    static func loopbackOnly(json: Data) -> Bool {
        guard let object = jsonObject(json),
              let wrapper = object["ipRanges"] as? [String: Any],
              let rows = wrapper["ipRanges"] as? [[String: Any]],
              !rows.isEmpty else { return false }
        var saw = false
        for row in rows {
            let address = row["address"] as? [String: Any]
            let ipv4 = text(address?["ipv4"]) ?? ""
            let ipv6 = text(address?["ipv6"]) ?? ""
            if ipv4.isEmpty, ipv6.isEmpty { continue }
            saw = true
            let loop = ipv4 == "127.0.0.1" || ipv4.hasPrefix("127.") || ipv6 == "::1"
            if !loop { return false }
        }
        return saw
    }

    /// Posted credits on one team. `total.val` is an inverted cent string. A missing total is not zero.
    static func parse(balanceJSON: Data) -> Reading? {
        guard let object = jsonObject(balanceJSON),
              let total = (object["total"] as? [String: Any])?["val"],
              let dollars = cents(total, invert: true) else { return nil }
        return Reading(dollars: dollars, live: false)
    }

    /// API credits left. `prepaidCredits` is the API pool before this period's invoice,
    /// as an inverted cent string. The account ledger in `prepaid/balance` is a different wallet.
    static func parse(previewJSON: Data) -> Reading? {
        guard let preview = jsonObject(previewJSON),
              let invoice = preview["coreInvoice"] as? [String: Any],
              let poolValue = (invoice["prepaidCredits"] as? [String: Any])?["val"],
              let pool = cents(poolValue, invert: true) else { return nil }
        let usedValue = (invoice["prepaidCreditsUsed"] as? [String: Any])?["val"]
        let used = usedValue == nil ? Decimal(0) : cents(usedValue, invert: true)
        guard let used else { return nil }
        return Reading(dollars: pool - used, live: true)
    }

    static func format(dollars: Decimal) -> String {
        let negative = dollars < 0
        let magnitude = negative ? -dollars : dollars
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.usesGroupingSeparator = true
        let body = formatter.string(from: magnitude as NSDecimalNumber) ?? "0.00"
        return negative ? "-$\(body)" : "$\(body)"
    }

    private static func collectTeamIDs(_ value: Any, into found: inout [String]) {
        if let rows = value as? [Any] {
            for row in rows { collectTeamIDs(row, into: &found) }
            return
        }
        guard let object = value as? [String: Any] else { return }
        if let team = text(object["teamId"]) ?? text(object["team_id"]) {
            if !found.contains(team) { found.append(team) }
        } else if (object["name"] != nil || object["slug"] != nil), let id = text(object["id"]), !found.contains(id) {
            found.append(id)
        }
        for (key, child) in object where key != "ipRanges" && key != "acls" {
            collectTeamIDs(child, into: &found)
        }
    }

    private static func pathTeam(_ teamID: String) -> String? {
        let trimmed = teamID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(".."),
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return encoded
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func text(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func cents(_ value: Any?, invert: Bool) -> Decimal? {
        let text: String?
        if let raw = value as? String {
            text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let number = value as? NSNumber, number !== kCFBooleanTrue, number !== kCFBooleanFalse {
            text = number.stringValue
        } else {
            text = nil
        }
        guard let text, let whole = Int(text) else { return nil }
        let dollars = Decimal(whole) / 100
        return invert ? -dollars : dollars
    }
}

enum ZAIBalanceClient {
    static func read(
        apiKey: String,
        billingKey: String,
        server: String,
        session: URLSession = .shared
    ) async throws -> ZAIBalance.Reading {
        let pictureKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let creditKey = billingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pictureKey.isEmpty, !creditKey.isEmpty else { throw ZAIError.noKey }
        let target = try await billingTarget(
            pictureKey: pictureKey,
            billingKey: creditKey,
            server: server,
            session: session
        )
        guard let primary = target.apiTeam ?? target.managementTeam else {
            throw ZAIError.message("Grok did not return the team that owns this API key.")
        }
        let first = try await creditReading(team: primary, key: creditKey, session: session)
        if let reading = first.reading { return reading }
        if creditKey != pictureKey, refusedStatus(first.status) {
            let skip = Set([primary, target.managementTeam].compactMap { $0 })
            for team in try await discoveredTeams(ownerUserID: target.ownerUserID, key: creditKey, session: session)
            where !skip.contains(team) {
                let next = try await creditReading(team: team, key: creditKey, session: session)
                if let reading = next.reading { return reading }
            }
        }
        throw ZAIError.message(creditFailure(
            status: first.status,
            data: first.data,
            key: creditKey,
            apiTeam: target.apiTeam,
            managementTeam: target.managementTeam
        ))
    }

    private struct BillingTarget {
        var apiTeam: String?
        var managementTeam: String?
        var ownerUserID: String?
    }

    /// The picture key's team is the API billing team. A management key can belong to the Grok account instead.
    private static func billingTarget(
        pictureKey: String,
        billingKey: String,
        server: String,
        session: URLSession
    ) async throws -> BillingTarget {
        var target = BillingTarget()
        if billingKey != pictureKey {
            let reply = try await get(url: ZAIBalance.validationURL, key: billingKey, session: session)
            guard (200...299).contains(reply.status) else {
                throw ZAIError.message(managementFailure(status: reply.status, data: reply.data, key: billingKey))
            }
            if ZAIBalance.loopbackOnly(json: reply.data) {
                throw ZAIError.message(
                    "This management key only allows 127.0.0.1. Delete that address in console.x.ai, create the key again with Allowed IP Address empty, and paste the new key."
                )
            }
            target.managementTeam = ZAIBalance.managementTeamID(json: reply.data)
            target.ownerUserID = ZAIBalance.ownerUserID(json: reply.data)
        }
        if let keyURL = ZAIBalance.apiKeyURL(server: server) {
            let keyReply = try await get(url: keyURL, key: pictureKey, session: session)
            if (200...299).contains(keyReply.status) {
                target.apiTeam = ZAIBalance.teamID(json: keyReply.data)
            }
        }
        return target
    }

    /// Invoice preview first. A 403 there still allows the posted balance of that same team.
    private static func creditReading(
        team: String,
        key: String,
        session: URLSession
    ) async throws -> (reading: ZAIBalance.Reading?, status: Int, data: Data) {
        guard let previewURL = ZAIBalance.previewURL(teamID: team) else {
            throw ZAIError.message("Grok did not return a team id that can be used for the API credit balance.")
        }
        let previewReply = try await get(url: previewURL, key: key, session: session)
        if (200...299).contains(previewReply.status) {
            guard let reading = ZAIBalance.parse(previewJSON: previewReply.data) else {
                throw ZAIError.message("Grok returned an API credit balance that could not be read.")
            }
            return (reading, previewReply.status, previewReply.data)
        }
        guard refusedStatus(previewReply.status), let balanceURL = ZAIBalance.balanceURL(teamID: team) else {
            return (nil, previewReply.status, previewReply.data)
        }
        let balanceReply = try await get(url: balanceURL, key: key, session: session)
        if (200...299).contains(balanceReply.status), let reading = ZAIBalance.parse(balanceJSON: balanceReply.data) {
            return (reading, balanceReply.status, balanceReply.data)
        }
        let status = (200...299).contains(balanceReply.status) ? previewReply.status : balanceReply.status
        let data = (200...299).contains(balanceReply.status) ? previewReply.data : balanceReply.data
        return (nil, status, data)
    }

    /// Role & Team read has no documented list-all route. These reads are ignored unless they name a team.
    private static func discoveredTeams(
        ownerUserID: String?,
        key: String,
        session: URLSession
    ) async throws -> [String] {
        var urls = [
            URL(string: "\(ZAIBalance.managementHost)/auth/teams")!,
            URL(string: "\(ZAIBalance.managementHost)/v1/teams")!
        ]
        if let ownerUserID,
           !ownerUserID.isEmpty, !ownerUserID.contains("/"), !ownerUserID.contains(".."),
           let user = ownerUserID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let userURL = URL(string: "\(ZAIBalance.managementHost)/auth/users/\(user)/teams") {
            urls.append(userURL)
        }
        var found: [String] = []
        for url in urls {
            let reply = try await get(url: url, key: key, session: session)
            guard (200...299).contains(reply.status) else { continue }
            for team in ZAIBalance.teamIDs(json: reply.data) where !found.contains(team) {
                found.append(team)
                if found.count == 8 { return found }
            }
        }
        return found
    }

    private static func refusedStatus(_ status: Int) -> Bool {
        status == 401 || status == 403 || status == 404
    }

    private static func get(url: URL, key: String, session: URLSession) async throws -> (data: Data, status: Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? -1)
    }

    private static func managementFailure(status: Int, data: Data, key: String) -> String {
        if status == 401 || status == 403 {
            return "The management key was refused (HTTP \(status)). In console.x.ai set Billing to Read only, leave Allowed IP Address empty, and paste the new key."
        }
        return refused("the management key", status: status, data: data, key: key)
    }

    private static func creditFailure(
        status: Int,
        data: Data,
        key: String,
        apiTeam: String?,
        managementTeam: String?
    ) -> String {
        if let apiTeam, let managementTeam, apiTeam != managementTeam, status == 401 || status == 403 {
            return "This management key is on a different team from the API key (HTTP \(status)). In console.x.ai, switch to the team that owns the API key, create the management key there with Billing set to Read only, and paste it. Users & Teams read cannot list the other team."
        }
        return balanceFailure(status: status, data: data, key: key)
    }

    private static func balanceFailure(status: Int, data: Data, key: String) -> String {
        if status == 401 || status == 403 {
            return "The management key cannot read the API credit balance (HTTP \(status)). Set Billing to Read only, and leave Allowed IP Address empty."
        }
        return refused("the API credit balance", status: status, data: data, key: key)
    }

    private static func refused(_ what: String, status: Int, data: Data, key: String) -> String {
        var message = "Grok refused \(what) (HTTP \(status))."
        let raw = String(data: data, encoding: .utf8) ?? ""
        if !raw.isEmpty {
            message += " \(raw.count <= 180 ? raw : String(raw.prefix(180)))"
        }
        if !key.isEmpty { message = message.replacingOccurrences(of: key, with: "(key)") }
        return message
    }
}

enum ZAIResponse {
    static func imageData(json: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let rows = object["data"] as? [[String: Any]],
              let first = rows.first,
              let b64 = first["b64_json"] as? String,
              let bytes = Data(base64Encoded: b64),
              !bytes.isEmpty else { return nil }
        return bytes
    }

    static func remoteURL(json: Data) -> URL? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let rows = object["data"] as? [[String: Any]],
              let remote = rows.first?["url"] as? String else { return nil }
        return URL(string: remote)
    }
}

enum ZAIFile {
    static func stem(of filename: String) -> String {
        let base = (filename as NSString).lastPathComponent
        var stem = (base as NSString).deletingPathExtension
        stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        if stem.isEmpty || stem == "." || stem == ".." { return "ZAI" }
        if stem.count > 180 { stem = String(stem.prefix(180)) }
        return stem
    }

    static func fileExtension(for data: Data) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        return "jpg"
    }

    /// The catalog hint belongs to this file only when the file names match.
    static func sameFileName(_ file: URL, relativePath: String?) -> Bool {
        guard let relativePath, !relativePath.isEmpty else { return false }
        return file.lastPathComponent == (relativePath as NSString).lastPathComponent
    }

    /// `Day.jpg` becomes `Day-2.png`, then `Day-3.png`. The bare stem is never reused,
    /// including when only the extension would have changed.
    static func uniqueURL(directory: URL, stem: String, ext: String) -> URL {
        let fm = FileManager.default
        for number in 2...999 {
            let name = "\(stem)-\(number).\(ext)"
            let url = directory.appendingPathComponent(name)
            if !fm.fileExists(atPath: url.path) { return url }
        }
        return directory.appendingPathComponent("ZAI-\(timestamp()).\(ext)")
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

enum ZAIEncode {
    static let maxSide: CGFloat = 2048

    /// JPEG bytes for the edits call. A `.zflat` is read as a TIFF. The long side stops at 2048.
    static func jpegData(url: URL) throws -> Data {
        let image = try FlattenWriter.masterImage(url)
        let extent = image.extent.integral
        guard extent.width > 1, extent.height > 1 else {
            throw ZAIError.message("The picture has no size.")
        }
        let scale = min(1, maxSide / max(extent.width, extent.height))
        let width = max(1, floor(extent.width * scale))
        let height = max(1, floor(extent.height * scale))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any])
        guard let drawn = context.createCGImage(scaled, from: rect) else {
            throw ZAIError.message("Could not draw the picture.")
        }
        return try jpegData(drawn)
    }

    static func jpegData(_ image: CGImage, compression: CGFloat = 0.85) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ZAIError.message("Could not encode the picture.")
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: compression] as CFDictionary
        CGImageDestinationAddImage(dest, image, properties)
        guard CGImageDestinationFinalize(dest) else {
            throw ZAIError.message("Could not encode the picture.")
        }
        return data as Data
    }

    static func previewJPEG(_ data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return Data() }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return Data() }
        return (try? jpegData(image, compression: 0.8)) ?? Data()
    }
}

struct ZAIResult: Equatable {
    var file: URL
    var previewJPEG: Data
}

enum ZAIClient {
    static func edit(
        context: ZAIApplyContext,
        prompt: String,
        preferences: ZAIPreferences,
        apiKey: String,
        session: URLSession = .shared
    ) async throws -> ZAIResult {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ZAIError.noKey }
        let model = preferences.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw ZAIError.message("Set a Grok picture model. grok-imagine-image is the lower-priced default.")
        }
        guard let url = ZAIRequest.editsURL(server: preferences.server) else {
            throw ZAIError.message("The Grok picture server is not an https address.")
        }
        let jpeg = try ZAIEncode.jpegData(url: context.send)
        let body = ZAIRequest.body(
            model: model,
            prompt: prompt,
            resolution: preferences.resolution,
            quality: preferences.quality,
            jpegBase64: jpeg.base64EncodedString()
        )
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200...299).contains(status) else {
            throw ZAIError.message(failureText(data: data, status: status, server: preferences.server, key: key))
        }
        let bytes = try await imageBytes(json: data, session: session)
        let directory = context.selected.deletingLastPathComponent()
        let stem = ZAIFile.stem(of: context.selected.lastPathComponent)
        let ext = ZAIFile.fileExtension(for: bytes)
        let destination = ZAIFile.uniqueURL(directory: directory, stem: stem, ext: ext)
        let selectedPath = context.selected.standardizedFileURL.resolvingSymlinksInPath().path
        let savedPath = destination.standardizedFileURL.resolvingSymlinksInPath().path
        guard savedPath != selectedPath else {
            throw ZAIError.message("The new photo would replace the original, so it was not written.")
        }
        try Task.checkCancellation()
        try bytes.write(to: destination, options: .atomic)
        return ZAIResult(file: destination, previewJPEG: ZAIEncode.previewJPEG(bytes))
    }

    private static func imageBytes(json: Data, session: URLSession) async throws -> Data {
        if let bytes = ZAIResponse.imageData(json: json) { return bytes }
        if let remote = ZAIResponse.remoteURL(json: json) {
            let (downloaded, response) = try await session.data(from: remote)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200...299).contains(status), !downloaded.isEmpty else {
                throw ZAIError.message("Grok returned a picture URL that did not download (HTTP \(status)).")
            }
            return downloaded
        }
        throw ZAIError.message("Grok returned no picture.")
    }

    private static func failureText(data: Data, status: Int, server: String, key: String) -> String {
        let raw = String(data: data, encoding: .utf8) ?? ""
        var message = "Grok refused the picture (HTTP \(status))."
        if !raw.isEmpty { message += " \(clip(raw))" }
        if status == 404, server.contains("api.x.ai") {
            message += " If this host has no image route, set the Grok picture server to https://api.grok.com/v1."
        }
        if !key.isEmpty { message = message.replacingOccurrences(of: key, with: "(key)") }
        return message
    }

    private static func clip(_ text: String) -> String {
        if text.count <= 300 { return text }
        return String(text.prefix(300))
    }
}

enum ZAIError: LocalizedError, Equatable {
    case noKey
    case message(String)

    var errorDescription: String? {
        switch self {
        case .noKey:
            return "No Grok API key is saved for ZAI. Open the gear and paste a key. A chat subscription does not pay the image API."
        case .message(let text):
            return text
        }
    }
}

enum ZAIKeychain {
    static let service = "com.Win32Forth.ZImager"
    static let account = "zai"
    static let billingAccount = "zai-billing"

    static func load() -> String? { load(account: account) }

    static func loadBilling() -> String? { load(account: billingAccount) }

    static func save(_ raw: String) throws {
        try save(raw, account: account, failure: "The Grok API key could not be saved.")
    }

    static func saveBilling(_ raw: String) throws {
        try save(raw, account: billingAccount, failure: "The Grok management key could not be saved.")
    }

    static func clear() {
        SecItemDelete(base(account) as CFDictionary)
    }

    static func clearBilling() {
        SecItemDelete(base(billingAccount) as CFDictionary)
    }

    static func statusLine() -> String {
        load() == nil ? "No Grok API key is saved for ZAI." : "A key is saved for ZAI."
    }

    static func billingStatusLine() -> String {
        loadBilling() == nil ? "No management key is saved. The picture key is used to read the balance." : "A management key is saved for the credit balance."
    }

    private static func load(account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    private static func save(_ raw: String, account: String, failure: String) throws {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ZAIError.noKey }
        SecItemDelete(base(account) as CFDictionary)
        var add = base(account)
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw ZAIError.message(failure) }
    }

    private static func base(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

struct ZAIOperation: Identifiable, Equatable {
    var id = UUID()
    var prompt: String
    var savedName: String
}

@MainActor
@Observable
final class ZAISession {
    var operations: [ZAIOperation] = []
    var prompt = ""
    var busy = false
    var note = ""
    var model: String
    var resolution: ZAIResolution
    var quality: ZAIQuality
    var server: String
    var showsSettings = false
    var keyDraft = ""
    var keyStatus = ""
    var billingKeyDraft = ""
    var billingKeyStatus = ""
    var balanceText = "…"
    var balanceHelp = "Grok API credits remaining."
    var savedPrompts: [String]
    private var job: Task<Void, Never>?
    private var balanceTask: Task<Void, Never>?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let prefs = ZAIPreferences.load(defaults)
        model = prefs.model
        resolution = prefs.resolution
        quality = prefs.quality
        server = prefs.server
        savedPrompts = ZAIPromptList.load(defaults)
        keyStatus = ZAIKeychain.statusLine()
        billingKeyStatus = ZAIKeychain.billingStatusLine()
    }

    var preferences: ZAIPreferences {
        ZAIPreferences(model: model, resolution: resolution, quality: quality, server: server)
    }

    var modelOptions: [String] {
        var options = ZAIModelChoice.known
        if !options.contains(model) { options.append(model) }
        return options
    }

    var showsQuality: Bool { model.contains("2.0") }

    var caption: String {
        ZAIPricing.caption(
            model: model,
            resolution: ZAIPricing.resolutionToSend(model: model, selected: resolution),
            quality: showsQuality ? quality : nil
        )
    }

    func keepResolutionValid() {
        let choices = ZAIPricing.choices(for: model)
        if !choices.contains(resolution) {
            resolution = ZAIPricing.resolutionToSend(model: model, selected: resolution)
        }
    }

    func savePreferences() {
        keepResolutionValid()
        preferences.save(defaults)
    }

    func newSession() {
        guard !busy else { return }
        operations = []
        prompt = ""
        note = ""
    }

    func useSavedPrompt(_ text: String) {
        prompt = ZAIPromptList.append(text, to: prompt)
    }

    func removeSavedPrompt(_ text: String) {
        guard let index = savedPrompts.firstIndex(of: text) else { return }
        savedPrompts.remove(at: index)
        ZAIPromptList.save(savedPrompts, defaults)
    }

    /// Stores the text in the prompt box. A second click stores another copy.
    func addPreset() {
        guard ZAIPromptList.remember(prompt, in: &savedPrompts) else { return }
        ZAIPromptList.save(savedPrompts, defaults)
    }

    func refreshKeyStatus() {
        keyStatus = ZAIKeychain.statusLine()
        billingKeyStatus = ZAIKeychain.billingStatusLine()
    }

    func saveKey() {
        do {
            try ZAIKeychain.save(keyDraft)
            keyDraft = ""
            refreshKeyStatus()
            refreshBalance()
        } catch {
            keyStatus = error.localizedDescription
        }
    }

    func clearKey() {
        ZAIKeychain.clear()
        keyDraft = ""
        refreshKeyStatus()
        refreshBalance()
    }

    func saveBillingKey() {
        do {
            try ZAIKeychain.saveBilling(billingKeyDraft)
            billingKeyDraft = ""
            refreshKeyStatus()
            refreshBalance()
        } catch {
            billingKeyStatus = error.localizedDescription
        }
    }

    func clearBillingKey() {
        ZAIKeychain.clearBilling()
        billingKeyDraft = ""
        refreshKeyStatus()
        refreshBalance()
    }

    func refreshBalance() {
        balanceTask?.cancel()
        guard let pictureKey = ZAIKeychain.load() else {
            balanceText = "No key"
            balanceHelp = "Save a Grok API key to read the API credit balance."
            return
        }
        let creditKey = ZAIKeychain.loadBilling() ?? pictureKey
        let server = self.server
        if balanceText == "No key" { balanceText = "…" }
        balanceTask = Task {
            do {
                let reading = try await ZAIBalanceClient.read(
                    apiKey: pictureKey,
                    billingKey: creditKey,
                    server: server
                )
                guard !Task.isCancelled else { return }
                self.balanceText = ZAIBalance.format(dollars: reading.dollars)
                self.balanceHelp = reading.live
                    ? "Grok API credits remaining, after this month's use."
                    : "Grok API credits posted for this team. This month's use may not be included yet."
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.balanceText = "—"
                self.balanceHelp = error.localizedDescription
            }
        }
    }

    func stop() {
        job?.cancel()
        job = nil
        busy = false
        note = "Stopped."
    }

    func apply(
        context: ZAIApplyContext,
        receive: @escaping @MainActor (URL, Data, String?) -> Void
    ) {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        busy = true
        note = context.flattened ? "Sending the flattened TIFF." : "Sending this photo."
        let prefs = preferences
        job = Task {
            do {
                guard let key = ZAIKeychain.load() else { throw ZAIError.noKey }
                let result = try await ZAIClient.edit(
                    context: context,
                    prompt: text,
                    preferences: prefs,
                    apiKey: key
                )
                guard !Task.isCancelled else { return }
                self.operations.append(ZAIOperation(prompt: text, savedName: result.file.lastPathComponent))
                self.prompt = ""
                self.note = "Saved \(result.file.lastPathComponent) beside this photo."
                receive(result.file, result.previewJPEG, context.catalogFolder)
            } catch is CancellationError {
                if self.note != "Stopped." { self.note = "Stopped." }
            } catch {
                self.note = error.localizedDescription
            }
            self.busy = false
            self.job = nil
            self.refreshBalance()
        }
    }
}
