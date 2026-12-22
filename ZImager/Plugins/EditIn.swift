import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One application that can edit a still ZImager hands it.
/// 16-bit is a Display P3 LZW TIFF. 8-bit is an sRGB LZW TIFF. GIMP uses 8-bit.
nonisolated struct EditInApp: Identifiable, Equatable, Hashable, Sendable {
    var bundleID: String
    var name: String
    var bitDepth: Int
    /// A checked application appears in the Edit In menu.
    var enabled: Bool = true

    var id: String { bundleID }

    static let known: [EditInApp] = [
        EditInApp(bundleID: "com.canva.affinity", name: "Affinity", bitDepth: 16),
        EditInApp(bundleID: "org.gimp.gimp-2.10", name: "GIMP", bitDepth: 8),
        EditInApp(bundleID: "org.photoscape.PhotoScapeX", name: "PhotoScape X", bitDepth: 16),
        EditInApp(bundleID: "co.polarr.ppeosx.lite", name: "Polarr Pro", bitDepth: 16),
        EditInApp(bundleID: "com.gentlemencoders.RAWPower", name: "RAW Power", bitDepth: 16),
        EditInApp(bundleID: EditInReturn.zchatBundleID, name: "ZChat", bitDepth: 16),
    ]

    /// A known application keeps its depth. Anything else is 16-bit unless `custom` is 8.
    static func depth(for bundleID: String, custom: Int = 16) -> Int {
        if let known = known.first(where: { $0.bundleID == bundleID }) {
            return known.bitDepth
        }
        return custom >= 16 ? 16 : 8
    }
}

/// Where the handed-off TIFF goes. The original photograph is never one of these URLs.
nonisolated enum EditInPlace: Equatable, Sendable {
    /// `handoff` is opened in the other application. `master` is the flattened TIFF, written only after that file changes.
    case library(handoff: URL, master: URL)
    /// The sibling beside the original is both the handoff and the stored copy.
    case disk(sibling: URL)

    var watched: URL {
        switch self {
        case .library(let handoff, _):
            return handoff
        case .disk(let sibling):
            return sibling
        }
    }

    var isLibrary: Bool {
        if case .library = self { return true }
        return false
    }

    /// A library photograph uses `.zimage/edits`. A disk photograph uses `{stem} edited.tiff`.
    /// A non-empty uid without a folder, or a uid that is not a single path component, is refused.
    static func make(source: URL, editsFolder: URL?, uid: String?) -> EditInPlace? {
        let trimmed = uid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            guard isSingleComponent(trimmed), let folder = editsFolder else { return nil }
            return .library(
                handoff: folder.appendingPathComponent(trimmed + ".zedit.tiff"),
                master: folder.appendingPathComponent(trimmed + ".zflat")
            )
        }
        guard let name = siblingName(for: source.lastPathComponent) else { return nil }
        return .disk(sibling: source.deletingLastPathComponent().appendingPathComponent(name))
    }

    /// `{stem} edited.tiff`. The stem stops at 180 characters. Empty, `.`, and `..` are refused.
    static func siblingName(for sourceName: String) -> String? {
        let stem = (sourceName as NSString).deletingPathExtension
        guard isSingleComponent(stem), stem != ".", stem != ".." else { return nil }
        let shortened = stem.count > 180 ? String(stem.prefix(180)) : stem
        guard isSingleComponent(shortened) else { return nil }
        return shortened + " edited.tiff"
    }

    static func isSingleComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":")
    }
}

/// Size and modification time of the handed-off file. A whole-file hash is not used.
nonisolated struct EditInStamp: Equatable, Sendable {
    var bytes: Int
    var modified: TimeInterval

    static func read(bytes: Int?, modified: Date?) -> EditInStamp? {
        guard let bytes, bytes >= 0, let modified else { return nil }
        return EditInStamp(bytes: bytes, modified: modified.timeIntervalSince1970)
    }

    static func read(_ url: URL) -> EditInStamp? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return read(bytes: values?.fileSize, modified: values?.contentModificationDate)
    }
}

/// ZChat saves a new picture in its photos folder. This matches that notice to the file Edit In opened.
/// The name is the same string ZChat posts.
nonisolated enum EditInReturn {
    static let zchatBundleID = "com.Win32Forth.ZChat"
    static let notification = Notification.Name("com.Win32Forth.ZChat.editedPicture")

    /// The saved file when `source` is the handed-off photograph. A different picture is ignored.
    static func savedFile(userInfo: [AnyHashable: Any]?, handoff: URL) -> URL? {
        guard let source = userInfo?["source"] as? String,
              let saved = userInfo?["saved"] as? String,
              sameFile(source, handoff.path) else { return nil }
        let url = URL(fileURLWithPath: saved)
        let handoffPath = handoff.standardizedFileURL.resolvingSymlinksInPath().path
        let savedPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard savedPath != handoffPath else { return nil }
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }

    static func sameFile(_ left: String, _ right: String) -> Bool {
        let a = URL(fileURLWithPath: left).standardizedFileURL.resolvingSymlinksInPath().path
        let b = URL(fileURLWithPath: right).standardizedFileURL.resolvingSymlinksInPath().path
        return a == b
    }
}

/// The watch waits, then accepts a change only when a second read matches the first.
nonisolated enum EditInWatch {
    static let pollNanoseconds: UInt64 = 1_000_000_000
    static let settleNanoseconds: UInt64 = 400_000_000

    static func settled(previous: EditInStamp, first: EditInStamp, second: EditInStamp) -> EditInStamp? {
        guard first != previous, second == first else { return nil }
        return second
    }
}

/// The saved Edit In list. A check controls the menu. The trash can removes an application.
nonisolated enum EditInRoster {
    static let defaultsKey = "ZImager.editInApps"
    /// First line of a complete roster. An empty list is this line alone, so the seeded editors are not put back.
    static let formatMark = "#1"

    static func isBundleID(_ id: String) -> Bool {
        isStoredID(id) && id.contains(".")
    }

    /// A missing key, or the older custom-only lines, becomes the installed known editors plus those custom applications.
    /// A roster that already starts with `#1` is kept, including an empty list.
    static func resolved(
        stored: String?,
        known: [EditInApp] = EditInApp.known,
        isInstalled: (String) -> Bool
    ) -> (roster: [EditInApp], save: Bool) {
        if let stored, isSavedRoster(stored) {
            return (parseLines(stored), false)
        }
        var roster: [EditInApp] = []
        var seen = Set<String>()
        for app in known where isInstalled(app.bundleID) {
            roster.append(EditInApp(bundleID: app.bundleID, name: app.name, bitDepth: app.bitDepth, enabled: true))
            seen.insert(app.bundleID)
        }
        for app in parseLines(stored ?? "") where !seen.contains(app.bundleID) {
            roster.append(app)
            seen.insert(app.bundleID)
        }
        return (roster, true)
    }

    /// Reads the saved roster. The first read of a missing or older list saves the seeded roster. Later reads do not.
    /// ZChat is added once when it is installed and the list does not already contain it.
    static func load(defaults: UserDefaults = .standard, isInstalled: (String) -> Bool) -> [EditInApp] {
        var outcome = resolved(stored: defaults.string(forKey: defaultsKey), isInstalled: isInstalled)
        if offerZChat(into: &outcome.roster, defaults: defaults, isInstalled: isInstalled) {
            outcome.save = true
        }
        if outcome.save {
            store(outcome.roster, defaults: defaults)
        }
        return outcome.roster
    }

    /// Appends ZChat when this Mac has it and the list has never been offered it.
    /// A later removal stays removed. An absent ZChat waits until the app is installed.
    static func offerZChat(
        into roster: inout [EditInApp],
        defaults: UserDefaults,
        isInstalled: (String) -> Bool
    ) -> Bool {
        let id = EditInReturn.zchatBundleID
        if roster.contains(where: { $0.bundleID == id }) {
            defaults.set(true, forKey: zchatOfferKey)
            return false
        }
        if defaults.bool(forKey: zchatOfferKey) { return false }
        guard isInstalled(id) else { return false }
        roster.append(EditInApp(bundleID: id, name: "ZChat", bitDepth: 16, enabled: true))
        defaults.set(true, forKey: zchatOfferKey)
        return true
    }

    private static let zchatOfferKey = "ZImager.editInOffered.com.Win32Forth.ZChat"

    /// Checked applications that are installed, in the saved order.
    static func menu(roster: [EditInApp], isInstalled: (String) -> Bool) -> [EditInApp] {
        roster.filter { $0.enabled && isInstalled($0.bundleID) }
    }

    /// Puts an application on the list and checks it. An application already there stays where it is.
    static func adding(_ app: EditInApp, to roster: [EditInApp]) -> [EditInApp] {
        guard isBundleID(app.bundleID) else { return roster }
        let name = cleanName(app.name)
        if let index = roster.firstIndex(where: { $0.bundleID == app.bundleID }) {
            var next = roster
            next[index].enabled = true
            next[index].name = name
            next[index].bitDepth = EditInApp.depth(for: app.bundleID, custom: next[index].bitDepth)
            return next
        }
        return roster + [
            EditInApp(
                bundleID: app.bundleID,
                name: name,
                bitDepth: EditInApp.depth(for: app.bundleID, custom: app.bitDepth),
                enabled: true
            ),
        ]
    }

    static func toggling(_ bundleID: String, enabled: Bool, in roster: [EditInApp]) -> [EditInApp] {
        roster.map { app in
            guard app.bundleID == bundleID else { return app }
            var copy = app
            copy.enabled = enabled
            return copy
        }
    }

    static func removing(_ bundleID: String, from roster: [EditInApp]) -> [EditInApp] {
        roster.filter { $0.bundleID != bundleID }
    }

    static func serialize(_ apps: [EditInApp]) -> String {
        let lines = apps.map { "\($0.bundleID)\t\(cleanName($0.name))\t\($0.bitDepth)\t\($0.enabled ? "1" : "0")" }
        return ([formatMark] + lines).joined(separator: "\n")
    }

    static func store(_ apps: [EditInApp], defaults: UserDefaults = .standard) {
        defaults.set(serialize(apps), forKey: defaultsKey)
    }

    static func cleanName(_ name: String) -> String {
        let flat = name
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return flat.isEmpty ? "Application" : flat
    }

    /// `#1` on the first line, or every line already carrying a check column, is a complete roster.
    private static func isSavedRoster(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        if lines.first == formatMark { return true }
        return !lines.isEmpty && lines.allSatisfy { line in
            line.split(separator: "\t", omittingEmptySubsequences: false).count >= 4
        }
    }

    private static func parseLines(_ text: String) -> [EditInApp] {
        var apps: [EditInApp] = []
        var seen = Set<String>()
        for raw in text.split(whereSeparator: \.isNewline) {
            let parts = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { continue }
            let id = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard id != formatMark, isStoredID(id), !seen.contains(id) else { continue }
            let custom = parts.count >= 3 ? Int(parts[2].trimmingCharacters(in: .whitespaces)) ?? 16 : 16
            let enabled = parts.count < 4 || parts[3].trimmingCharacters(in: .whitespaces) != "0"
            seen.insert(id)
            apps.append(EditInApp(
                bundleID: id,
                name: cleanName(parts[1]),
                bitDepth: EditInApp.depth(for: id, custom: custom),
                enabled: enabled
            ))
        }
        return apps
    }

    private static func isStoredID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains(":") && !id.contains("\t")
            && !id.contains(" ")
    }
}

nonisolated enum EditInError: Error, LocalizedError {
    case stillWriting
    case cannotRead(String)

    var errorDescription: String? {
        switch self {
        case .stillWriting:
            return "That TIFF is still being saved."
        case .cannotRead(let name):
            return "Could not read \(name)."
        }
    }
}

/// File checks and the copy onto the flattened master. A TIFF is copied. Any other still is written as an LZW TIFF.
nonisolated enum EditInFile {
    static let importTypes: [UTType] = [.tiff, .jpeg, .png, .heic]

    static func isTIFF(_ url: URL) -> Bool {
        guard let type = imageType(of: url) else { return false }
        return type.conforms(to: .tiff)
    }

    static func isImage(_ url: URL) -> Bool {
        imageType(of: url) != nil
    }

    /// Copies `source` onto `destination`. The bytes are not opened as an image.
    static func copyReplacing(_ source: URL, onto destination: URL) throws {
        let from = source.standardizedFileURL.resolvingSymlinksInPath().path
        let to = destination.standardizedFileURL.resolvingSymlinksInPath().path
        if from == to { return }
        let temp = destination.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: temp)
        do {
            try FileManager.default.copyItem(at: source, to: temp)
            try replace(temp, with: destination)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// Reads `source` and writes an LZW TIFF. 16-bit files stay 16-bit Display P3. 8-bit files stay 8-bit sRGB.
    static func rewriteAsTIFF(_ source: URL, onto destination: URL) throws {
        let image = try FlattenWriter.masterImage(source)
        var request = ExportRequest.standard(.tiff)
        request.bitDepth = FlattenWriter.bitDepth(of: source)
        request.tiffCompression = .lzw
        let context = TonePipeline.makeContext()
        let rendered = try StillExporter.rendered(image: image, request: request, context: context)
        let temp = destination.appendingPathExtension("partial")
        defer { try? FileManager.default.removeItem(at: temp) }
        try StillExporter.write(rendered, request: request, to: temp)
        try replace(temp, with: destination)
    }

    /// Puts the other application's file on `master` only after the staged TIFF can be read.
    /// A failed read leaves an existing master in place.
    static func libraryMaster(handoff: URL, master: URL) throws -> FlattenWriter.Product {
        let staged = master.appendingPathExtension("incoming.tiff")
        defer { try? FileManager.default.removeItem(at: staged) }
        try? FileManager.default.removeItem(at: staged)
        if isTIFF(handoff) {
            try FileManager.default.copyItem(at: handoff, to: staged)
        } else if isImage(handoff) {
            try rewriteAsTIFF(handoff, onto: staged)
        } else {
            throw EditInError.stillWriting
        }
        let product = try previews(of: staged)
        try copyReplacing(staged, onto: master)
        return product
    }

    /// The sibling beside a disk photograph. A TIFF is copied. Another still is written as a TIFF.
    static func storeDisk(imported: URL, sibling: URL) throws {
        let from = imported.standardizedFileURL.resolvingSymlinksInPath().path
        let to = sibling.standardizedFileURL.resolvingSymlinksInPath().path
        if from == to {
            guard isImage(imported) else { throw EditInError.cannotRead(imported.lastPathComponent) }
            return
        }
        if isTIFF(imported) {
            try copyReplacing(imported, onto: sibling)
        } else if isImage(imported) {
            try rewriteAsTIFF(imported, onto: sibling)
        } else {
            throw EditInError.cannotRead(imported.lastPathComponent)
        }
    }

    static func previews(of tiff: URL) throws -> FlattenWriter.Product {
        let loaded: (image: CGImage, orientation: Int32)
        do {
            loaded = try FlattenWriter.masterCGImage(tiff)
        } catch {
            throw EditInError.stillWriting
        }
        let image: CGImage
        if loaded.orientation > 1 {
            let oriented = try FlattenWriter.masterImage(tiff)
            var request = ExportRequest.standard(.tiff)
            request.bitDepth = FlattenWriter.bitDepth(of: tiff)
            request.tiffCompression = .lzw
            image = try StillExporter.rendered(
                image: oriented,
                request: request,
                context: TonePipeline.makeContext()
            )
        } else {
            image = loaded.image
        }
        guard let previewJPEG = ZImgRaw.jpegPreview(from: image),
              let workingJPEG = ZImgRaw.jpegPreview(from: image, maxLongEdge: ProxyRenderer.maxLongEdge) else {
            throw FlattenError.cannotWrite(tiff.lastPathComponent)
        }
        return FlattenWriter.Product(
            previewJPEG: previewJPEG,
            workingJPEG: workingJPEG,
            bitDepth: FlattenWriter.bitDepth(of: tiff),
            pixelWidth: image.width,
            pixelHeight: image.height
        )
    }

    private static func imageType(of url: URL) -> UTType? {
        var options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if url.pathExtension.lowercased() == "zflat" {
            options[kCGImageSourceTypeIdentifierHint] = UTType.tiff.identifier as CFString
        }
        guard FileManager.default.isReadableFile(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source) as String? else {
            return nil
        }
        return UTType(identifier)
    }

    private static func replace(_ temp: URL, with destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
    }
}
