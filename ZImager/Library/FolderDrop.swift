import Foundation
import UniformTypeIdentifiers

/// Copies dropped photos and PDFs into the folder on screen. The original stays where it was.
nonisolated enum FolderDrop {
    static let mirrorNotice = "Drop files while the main server is selected."
    static let busyNotice = "The files stayed. A folder change is already running."
    static let missingFolderNotice = "That folder is not on the server."
    static let catalogNotice = "The catalog was not updated."
    /// Matches `FolderScanLimit.cap`. One drop lists at most this many files.
    static let cap = 2000

    /// Still photographs, camera raw files, and PDF. Video and other files stay out.
    static let extensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "bmp", "tif", "tiff", "webp", "heic", "heif", "pict", "psd",
        "raf", "arw", "dng", "cr2", "cr3", "nef", "nrw", "orf", "rw2", "pef", "srw",
        "erf", "raw", "rwl", "3fr", "fff", "iiq", "mos", "sr2", "x3f",
        "hdr", "exr",
        "pdf",
    ]

    struct Outcome: Equatable, Sendable {
        var copied: [String] = []
        var skipped = 0
        var failed = 0
        var already = 0
        var missingFolder = false
        /// Folders that received a file. The folder tree rereads their parents.
        var directories: [String] = []
    }

    static func merge(_ base: inout Outcome, _ step: Outcome) {
        base.copied.append(contentsOf: step.copied)
        base.skipped += step.skipped
        base.failed += step.failed
        base.already += step.already
        base.missingFolder = base.missingFolder || step.missingFolder
        for folder in step.directories where !base.directories.contains(folder) {
            base.directories.append(folder)
        }
    }

    /// Copies into a folder that is already open, such as a Disk folder. The original stays.
    static func copy(urls: [URL], into directory: URL, fileManager: FileManager = .default) -> Outcome {
        var outcome = Outcome()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            outcome.missingFolder = true
            return outcome
        }
        let openedRoot = directory.startAccessingSecurityScopedResource()
        defer {
            if openedRoot { directory.stopAccessingSecurityScopedResource() }
        }
        var reserved: Set<String> = []
        let limit = min(urls.count, cap)
        if urls.count > limit {
            outcome.failed += urls.count - limit
        }
        for url in urls.prefix(limit) {
            copyFile(url, into: directory, relativeFolder: nil, reserved: &reserved, fileManager: fileManager, outcome: &outcome)
        }
        return outcome
    }

    static func accepts(_ fileName: String) -> Bool {
        extensions.contains(fileExtension(fileName))
    }

    static func fileExtension(_ fileName: String) -> String {
        let dot = fileName.range(of: ".", options: .backwards)
        guard let dot, dot.upperBound < fileName.endIndex else { return "" }
        return String(fileName[dot.upperBound...]).lowercased()
    }

    static func finished(folder: String, outcome: Outcome) -> String {
        if outcome.missingFolder {
            return missingFolderNotice
        }
        if outcome.copied.isEmpty && outcome.skipped == 0 && outcome.failed == 0 && outcome.already == 0 {
            return "Nothing was dropped."
        }
        if outcome.copied.isEmpty && outcome.failed == 0 && outcome.skipped == 0 {
            return outcome.already == 1
                ? "That file is already in \(folder)."
                : "Those files are already in \(folder)."
        }
        var parts: [String] = []
        if outcome.copied.count == 1 {
            let name = (outcome.copied[0] as NSString).lastPathComponent
            parts.append("Copied \(name) into \(folder).")
        } else if outcome.copied.count > 1 {
            parts.append("Copied \(outcome.copied.count) files into \(folder).")
        }
        if outcome.already == 1 {
            parts.append("1 was already there.")
        } else if outcome.already > 1 {
            parts.append("\(outcome.already) were already there.")
        }
        if outcome.skipped == 1 {
            parts.append("1 was not a photo or a PDF.")
        } else if outcome.skipped > 1 {
            parts.append("\(outcome.skipped) were not photos or PDFs.")
        }
        if outcome.failed == 1 {
            parts.append("1 could not be copied.")
        } else if outcome.failed > 1 {
            parts.append("\(outcome.failed) could not be copied.")
        }
        if parts.isEmpty {
            return "Nothing was copied."
        }
        return parts.joined(separator: " ")
    }

    /// File URLs from a Finder drop. A provider that is not a file is left out.
    @MainActor
    static func fileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            if let url = await fileURL(from: provider) {
                urls.append(url)
            }
        }
        return urls
    }

    static func copy(
        urls: [URL],
        libraryRoot: URL,
        folder: String,
        createMissing: Bool = false,
        fileManager: FileManager = .default
    ) -> Outcome {
        var outcome = Outcome()
        guard let directory = directoryInsideLibrary(
            libraryRoot: libraryRoot,
            folder: folder,
            createMissing: createMissing,
            fileManager: fileManager
        ) else {
            outcome.missingFolder = true
            return outcome
        }
        let openedRoot = libraryRoot.startAccessingSecurityScopedResource()
        defer {
            if openedRoot { libraryRoot.stopAccessingSecurityScopedResource() }
        }
        var reserved: Set<String> = []
        let limit = min(urls.count, cap)
        if urls.count > limit {
            outcome.failed += urls.count - limit
        }
        for url in urls.prefix(limit) {
            copyFile(url, into: directory, relativeFolder: folder, reserved: &reserved, fileManager: fileManager, outcome: &outcome)
        }
        return outcome
    }

    private static func copyFile(
        _ url: URL,
        into directory: URL,
        relativeFolder: String?,
        reserved: inout Set<String>,
        fileManager: FileManager,
        outcome: inout Outcome
    ) {
        let opened = url.startAccessingSecurityScopedResource()
        defer {
            if opened { url.stopAccessingSecurityScopedResource() }
        }
        let source = url.standardizedFileURL.resolvingSymlinksInPath()
        let fileName = source.lastPathComponent
        guard accepts(fileName) else {
            outcome.skipped += 1
            return
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            outcome.failed += 1
            return
        }
        let same = directory.appendingPathComponent(fileName).standardizedFileURL.resolvingSymlinksInPath()
        if source.path == same.path {
            outcome.already += 1
            return
        }
        guard let claimed = claim(fileName: fileName, in: directory, reserved: &reserved, fileManager: fileManager) else {
            outcome.failed += 1
            return
        }
        let destination = directory.appendingPathComponent(claimed)
        do {
            try fileManager.copyItem(at: source, to: destination)
            if let relativeFolder {
                outcome.copied.append(relativeFolder + "/" + claimed)
                if !outcome.directories.contains(relativeFolder) {
                    outcome.directories.append(relativeFolder)
                }
            } else {
                outcome.copied.append(claimed)
            }
        } catch {
            reserved.remove(claimed.lowercased())
            outcome.failed += 1
        }
    }

    private static func claim(
        fileName: String,
        in directory: URL,
        reserved: inout Set<String>,
        fileManager: FileManager
    ) -> String? {
        guard fileName != ".", fileName != "..", !fileName.contains("/"), !fileName.contains("\0") else { return nil }
        let ext = (fileName as NSString).pathExtension
        let stem = (fileName as NSString).deletingPathExtension
        guard !stem.isEmpty else { return nil }
        for number in 1..<1000 {
            let name: String
            if number == 1 {
                name = fileName
            } else if ext.isEmpty {
                name = "\(stem)-\(number)"
            } else {
                name = "\(stem)-\(number).\(ext)"
            }
            let key = name.lowercased()
            if reserved.contains(key) { continue }
            if fileManager.fileExists(atPath: directory.appendingPathComponent(name).path) { continue }
            reserved.insert(key)
            return name
        }
        return nil
    }

    private static func directoryInsideLibrary(
        libraryRoot: URL,
        folder: String,
        createMissing: Bool,
        fileManager: FileManager
    ) -> URL? {
        let parts = folder.split(separator: "/").map(String.init)
        guard parts.first == "Photos", parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            return nil
        }
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var url = root
        for part in parts {
            url = url.appendingPathComponent(part, isDirectory: true)
            var isDirectory: ObjCBool = false
            if !fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                guard createMissing else { return nil }
                do {
                    try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
                } catch {
                    return nil
                }
                isDirectory = true
            }
            guard isDirectory.boolValue else { return nil }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path == root.path || resolved.path.hasPrefix(rootPrefix) else { return nil }
            url = resolved
        }
        return url
    }

    @MainActor
    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        let type = UTType.fileURL.identifier
        guard provider.hasItemConformingToTypeIdentifier(type) else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                continuation.resume(returning: url(from: item))
            }
        }
    }

    private static func url(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL {
            return url.isFileURL ? url : nil
        }
        guard let data = item as? Data else { return nil }
        if let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
            return url
        }
        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: text), url.isFileURL {
            return url
        }
        return nil
    }
}
