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

struct ZAIPreferences: Equatable {
    static let defaultServer = "https://api.x.ai/v1"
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

    static func editsURL(server: String) -> URL? {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = ZAIPreferences.defaultServer }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/images/edits"), url.scheme == "https" else { return nil }
        return url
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

    static func load() -> String? {
        var query = base()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    static func save(_ raw: String) throws {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ZAIError.noKey }
        SecItemDelete(base() as CFDictionary)
        var add = base()
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw ZAIError.message("The Grok API key could not be saved.")
        }
    }

    static func clear() {
        SecItemDelete(base() as CFDictionary)
    }

    static func statusLine() -> String {
        load() == nil ? "No Grok API key is saved for ZAI." : "A key is saved for ZAI."
    }

    private static func base() -> [String: Any] {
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
    private var job: Task<Void, Never>?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let prefs = ZAIPreferences.load(defaults)
        model = prefs.model
        resolution = prefs.resolution
        quality = prefs.quality
        server = prefs.server
        keyStatus = ZAIKeychain.statusLine()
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

    func refreshKeyStatus() {
        keyStatus = ZAIKeychain.statusLine()
    }

    func saveKey() {
        do {
            try ZAIKeychain.save(keyDraft)
            keyDraft = ""
            refreshKeyStatus()
        } catch {
            keyStatus = error.localizedDescription
        }
    }

    func clearKey() {
        ZAIKeychain.clear()
        keyDraft = ""
        refreshKeyStatus()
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
        }
    }
}
