import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// One immediate child of an opened folder. Listing does not recurse.
nonisolated struct FolderEntry: Equatable, Identifiable, Sendable {
    var url: URL
    var name: String
    var isDirectory: Bool
    var isVideo: Bool = false

    var id: String { Self.cacheKey(for: url) }

    static func cacheKey(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// A file name or a folder path contains the typed text. An empty query matches every name.
nonisolated enum FolderNameFilter {
    static func matches(_ name: String, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return true }
        return name.range(of: needle, options: .caseInsensitive) != nil
    }

    /// The path under Photos. The leading `Photos` segment is on every library file, so it is not part of the match.
    static func matchesPath(_ relative: String, query: String) -> Bool {
        matches(searchablePath(relative), query: query)
    }

    static func searchablePath(_ relative: String) -> String {
        if relative.caseInsensitiveCompare("Photos") == .orderedSame { return "" }
        let prefix = "Photos/"
        if relative.lowercased().hasPrefix(prefix.lowercased()) {
            return String(relative.dropFirst(prefix.count))
        }
        return relative
    }

    /// The last path component.
    static func fileName(in path: String) -> String {
        (path as NSString).lastPathComponent
    }
}

/// One screen of a folder. The catalog and the disk grid both stop at this many photos.
enum FolderPage {
    static let limit = 200

    static func pageCount(total: Int) -> Int {
        guard total > 0 else { return 1 }
        return (total + limit - 1) / limit
    }

    /// `Photos/Trips (12345)`. The count is omitted until every still in the folder has been counted.
    static func heading(folder: String, photoCount: Int?) -> String {
        guard let photoCount else { return folder }
        return "\(folder) (\(photoCount))"
    }

    /// `201–400 of 1,842`. The total is omitted while a folder is still being counted.
    static func range(page: Int, countOnPage: Int, total: Int?) -> String {
        guard countOnPage > 0 else { return "" }
        let start = page * limit + 1
        let end = start + countOnPage - 1
        let span = "\(start.formatted())–\(end.formatted())"
        guard let total else { return span }
        return "\(span) of \(total.formatted())"
    }
}

/// A folder scan reads the page on screen. It stops at 2,000 photos when that page is larger.
enum FolderScanLimit {
    static let cap = 2000

    static func count(onPage: Int) -> Int {
        min(max(onPage, 0), cap)
    }
}

/// The Rescan button checks these photos and does not walk the rest of the folder.
enum FolderPageRescan {
    static let emptyNotice = "This page has no photos to rescan."
    static let outsideNotice = "The photos on this page are not in the selected folder."
    static let helperNotice = "This helper cannot rescan one page. The folder was not walked."

    /// What Rescan does with the page on screen.
    enum Decision: Equatable {
        /// Ask the helper to check these catalog paths. `prefix` is that folder in the catalog's spelling.
        case scan(prefix: String, paths: [String])
        /// The folder list is still loading and this page has no paths yet.
        case wait
        /// The page has no catalog paths.
        case empty
        /// The page has paths, and none of them are inside the selected folder.
        case outside
    }

    /// Photos on the open page, at most 2,000. A path outside the folder is left out.
    /// Paths past the cap are not pulled in to replace one that was left out.
    static func paths(folder: String, relPaths: [String]) -> [String] {
        guard case .scan(_, let paths) = decide(folder: folder, relPaths: relPaths, counting: false) else {
            return []
        }
        return paths
    }

    /// `counting` is true while the folder list is still being read.
    /// An empty list then waits. It does not say the page has no photos.
    static func decide(folder: String, relPaths: [String], counting: Bool) -> Decision {
        let limit = FolderScanLimit.count(onPage: relPaths.count)
        guard limit > 0, safe(folder) != nil else {
            return counting ? .wait : .empty
        }
        var chosen: [String] = []
        var prefix = folder
        for rel in relPaths.prefix(limit) {
            guard let matched = matchedPrefix(folder: folder, path: rel) else { continue }
            if chosen.isEmpty {
                prefix = matched
            } else if matched.caseInsensitiveCompare(prefix) != .orderedSame {
                continue
            }
            chosen.append(rel)
        }
        if !chosen.isEmpty {
            return .scan(prefix: prefix, paths: chosen)
        }
        if relPaths.contains(where: { !$0.isEmpty }) {
            return .outside
        }
        return counting ? .wait : .empty
    }

    static func contains(folder: String, path: String) -> Bool {
        matchedPrefix(folder: folder, path: path) != nil
    }

    /// The catalog spelling of `folder` when `path` is a file inside it.
    /// A `..` segment is refused. Two dots inside a file name are kept.
    static func matchedPrefix(folder: String, path: String) -> String? {
        guard safe(folder) != nil, safe(path) != nil else { return nil }
        let needle = folder + "/"
        guard path.count >= needle.count else { return nil }
        let head = String(path.prefix(needle.count))
        guard head.caseInsensitiveCompare(needle) == .orderedSame else { return nil }
        return String(path.prefix(folder.count))
    }

    /// A Photos path with no empty, `.`, or `..` segment. A name may contain `..`.
    static func safe(_ raw: String) -> String? {
        if raw.isEmpty || raw.contains("\\") || raw.contains("\0") { return nil }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        for part in parts where part.isEmpty || part == "." || part == ".." {
            return nil
        }
        return raw
    }
}

/// Previews are made for the page on screen. The rest of the folder waits until that page is shown.
enum FolderPreviewQueue {
    static func nextURL(visible: [URL], done: Set<String>) -> URL? {
        let count = FolderScanLimit.count(onPage: visible.count)
        return visible.prefix(count).first { !done.contains(FolderEntry.cacheKey(for: $0)) }
    }
}

/// Stored open or folded state for the Folder column. Disk and Server share these.
enum FolderPanelStore {
    static let page = "ZImage.folderPageCollapsed"
    static let preview = "ZImage.folderPreviewCollapsed"
    static let date = "ZImage.folderDateCollapsed"
    static let move = "ZImage.folderMoveCollapsed"
    static let geometry = "ZImage.folderGeometryCollapsed"
    static let merge = "ZImage.folderMergeCollapsed"
    static let build = "ZImage.folderBuildPreviewsCollapsed"
}

/// The line above the folder grid while the page on screen is getting its previews.
enum FolderPreviewPrepare {
    static func progress(done: Int, total: Int) -> String {
        "Reading previews. \(done.formatted()) of \(total.formatted())."
    }

    /// Stills and videos on this page, in grid order. Folders are left out.
    /// At most 2,000. The rest of a larger page waits.
    static func targets(onPage entries: [FolderEntry]) -> [URL] {
        let files = entries.filter { !$0.isDirectory }
        let count = FolderScanLimit.count(onPage: files.count)
        return files.prefix(count).map(\.url)
    }
}

/// Words under Build previews. A photo that already has a preview is left as it is.
enum FolderPreviewBuild {
    static let intro = "Builds a preview for each photo in this folder that does not have one."
    static let filterNote = "Clear the name filter before building previews."
    static let reading = "Reading this folder."

    static func progress(done: Int, total: Int) -> String {
        "Building previews. \(done.formatted()) of \(total.formatted())."
    }

    static func finished(photos: Int, built: Int, missed: Int) -> String {
        if photos == 0 { return "This folder has no photos." }
        if built == 0, missed == 0 { return "Every photo in this folder already has a preview." }
        if built == 0 { return "No preview could be read." }
        let noun = built == 1 ? "preview" : "previews"
        if missed == 0 { return "Built \(built.formatted()) \(noun)." }
        let unread = missed == 1 ? "1 photo could not be read." : "\(missed.formatted()) photos could not be read."
        return "Built \(built.formatted()) \(noun). \(unread)"
    }
}

/// Facts for one missing server preview. ImageIO is used when it can reduce the file.
/// Otherwise the folder-preview JPEG is sent, including an X3F embedded preview.
/// The sensor converter is not run.
nonisolated enum FolderPreviewFacts {
    static func body(for url: URL) -> Data? {
        if let facts = try? MacCheckpoint.payloads(for: url).facts {
            return facts
        }
        guard let jpegURL = try? FolderPreviewCache.ensureJPEG(for: url),
              let jpeg = try? Data(contentsOf: jpegURL),
              !jpeg.isEmpty,
              jpeg.count <= 2_000_000 else { return nil }
        return MacCheckpoint.thumbnailOnlyBody(jpeg)
    }
}

/// Count and page controls for a folder with more than 200 photos. Sits above Preview.
struct FolderPagePanel: View {
    var title: String
    var range: String
    var canGoBack: Bool
    var canGoForward: Bool
    var first: () -> Void
    var previous: () -> Void
    var next: () -> Void
    var last: () -> Void
    @AppStorage(FolderPanelStore.page) private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorPanelHeader(title: title, collapsed: collapsed) { collapsed.toggle() }
                .accessibilityIdentifier("Folder page count")
            if !collapsed {
                Text(range)
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.ink)
                    .accessibilityIdentifier("Folder page range")
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        libraryPushButton("First", identifier: "First page", action: first)
                            .disabled(!canGoBack)
                        libraryPushButton("Prev 200", identifier: "Prev 200", action: previous)
                            .disabled(!canGoBack)
                    }
                    GridRow {
                        libraryPushButton("Next 200", identifier: "Next 200", action: next)
                            .disabled(!canGoForward)
                        libraryPushButton("Last", identifier: "Last page", action: last)
                            .disabled(!canGoForward)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ChromePalette.panel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("Folder page")
    }
}

/// Name field, Find, and Clear filter. Disk and Server folder views share this row.
struct FolderNameFilterBar: View {
    @Binding var query: String
    var filterActive: Bool
    var prefix: String
    var find: () -> Void
    var clear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField("Name", text: $query)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
                .frame(width: 168)
                .onSubmit(find)
                .accessibilityIdentifier("\(prefix) name filter")
                .help("Shows photos and videos whose file name or folder path contains this text. Press Return or Find.")
            libraryPushButton("Find", identifier: "\(prefix) find", action: find)
                .help("Shows photos and videos whose file name or folder path contains this text.")
            libraryPushButton("Clear filter", identifier: "\(prefix) clear filter", action: clear)
                .disabled(!filterActive && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Shows every photo and video in this folder.")
        }
    }
}

/// The Open Folder root and the folder selected in that tree, kept for the next launch.
/// A security-scoped bookmark is used when one can be made. Otherwise a plain bookmark is kept.
enum EditorFolderBookmark {
    static let rootKey = "ZImage.lastFolderRootBookmark"
    static let selectionKey = "ZImage.lastFolderSelectionBookmark"
    static let unavailableMessage = "The last folder could not be opened."

    struct Restored: Equatable {
        var root: URL
        var selection: URL
        var stale: Bool
    }

    static func contains(_ root: URL, _ child: URL) -> Bool {
        let rootPath = FolderEntry.cacheKey(for: root)
        let childPath = FolderEntry.cacheKey(for: child)
        if childPath == rootPath { return true }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return childPath.hasPrefix(prefix)
    }

    static func store(root: URL, selection: URL, defaults: UserDefaults) {
        guard let rootData = try? bookmarkData(for: root) else { return }
        defaults.set(rootData, forKey: rootKey)
        let chosen = contains(root, selection) ? selection : root
        let selectionData = (try? bookmarkData(for: chosen)) ?? rootData
        defaults.set(selectionData, forKey: selectionKey)
    }

    static func resolve(defaults: UserDefaults) -> Restored? {
        guard let rootData = defaults.data(forKey: rootKey),
              let rootBookmark = resolveBookmark(rootData),
              isDirectory(rootBookmark.url) else { return nil }
        var selection = rootBookmark.url
        var stale = rootBookmark.stale
        if let data = defaults.data(forKey: selectionKey),
           let selectionBookmark = resolveBookmark(data),
           isDirectory(selectionBookmark.url),
           contains(rootBookmark.url, selectionBookmark.url) {
            selection = selectionBookmark.url
            stale = stale || selectionBookmark.stale
        }
        return Restored(root: rootBookmark.url, selection: selection, stale: stale)
    }

    static func hasStoredRoot(defaults: UserDefaults) -> Bool {
        defaults.data(forKey: rootKey) != nil
    }

    private struct BookmarkURL {
        var url: URL
        var stale: Bool
    }

    private static func bookmarkData(for url: URL) throws -> Data {
        if let scoped = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return scoped
        }
        return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func resolveBookmark(_ data: Data) -> BookmarkURL? {
        var stale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            return BookmarkURL(url: url, stale: stale)
        }
        stale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else { return nil }
        return BookmarkURL(url: url, stale: stale)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}

/// Immediate child folders, stills the editor can open, and video files.
/// A still or a video is recognized by its extension. The file is not opened.
/// PDF and sidecars stay off this grid. X3F is listed. Its cell uses the embedded preview.
/// With `includeSubfolders`, stills and videos in nested folders are included.
nonisolated enum FolderListing {
    /// JPEG, PNG, GIF, BMP, TIFF, WebP, HEIC, PICT, PSD, Radiance, OpenEXR, and X3F. Camera raw extensions are on `ProxyRenderer`.
    static let stillExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "bmp", "tif", "tiff", "webp", "heic", "heif", "pict", "psd", "hdr", "exr", "x3f",
    ]

    static func list(folder: URL, includeSubfolders: Bool = false) throws -> [FolderEntry] {
        if includeSubfolders {
            var entries: [FolderEntry] = []
            try collect(folder: folder, root: folder, into: &entries)
            entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return entries
        }
        let children = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        var entries: [FolderEntry] = []
        for url in children {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values.isDirectory == true {
                entries.append(FolderEntry(url: url, name: url.lastPathComponent, isDirectory: true))
                continue
            }
            guard values.isRegularFile == true else { continue }
            if let entry = mediaEntry(url: url, name: url.lastPathComponent) {
                entries.append(entry)
            }
        }
        entries.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return entries
    }

    /// Stills and videos under `folder` whose path from `root` contains `query`.
    /// The stored name is the path under `folder`. `_Duplicates` and `_Removed` are not entered.
    /// Symbolic links are skipped.
    static func matching(folder: URL, root: URL, query: String) throws -> [FolderEntry] {
        var entries: [FolderEntry] = []
        try collectMatching(folder: folder, displayRoot: folder, matchRoot: root, query: query, into: &entries)
        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return entries
    }

    private static func collectMatching(
        folder: URL,
        displayRoot: URL,
        matchRoot: URL,
        query: String,
        into entries: inout [FolderEntry]
    ) throws {
        let children = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        for url in children {
            if url.lastPathComponent.hasPrefix(".") { continue }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                let name = url.lastPathComponent
                if name == "_Duplicates" || name == "_Removed" { continue }
                try collectMatching(folder: url, displayRoot: displayRoot, matchRoot: matchRoot, query: query, into: &entries)
                continue
            }
            guard values.isRegularFile == true else { continue }
            let match = relativeName(file: url, root: matchRoot)
            guard FolderNameFilter.matches(match, query: query) else { continue }
            if let entry = mediaEntry(url: url, name: relativeName(file: url, root: displayRoot)) {
                entries.append(entry)
            }
        }
    }

    /// Stills and videos under `folder`, named relative to `root`. Directories are not returned.
    /// Symbolic links are skipped.
    private static func collect(folder: URL, root: URL, into entries: inout [FolderEntry]) throws {
        let children = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        for url in children {
            if url.lastPathComponent.hasPrefix(".") { continue }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                try collect(folder: url, root: root, into: &entries)
                continue
            }
            guard values.isRegularFile == true else { continue }
            if let entry = mediaEntry(url: url, name: relativeName(file: url, root: root)) {
                entries.append(entry)
            }
        }
    }

    private static func relativeName(file: URL, root: URL) -> String {
        let filePath = file.standardizedFileURL.resolvingSymlinksInPath().path
        var rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        if !rootPath.hasSuffix("/") {
            rootPath += "/"
        }
        if filePath.hasPrefix(rootPath) {
            return String(filePath.dropFirst(rootPath.count))
        }
        return file.lastPathComponent
    }

    private static func mediaEntry(url: URL, name: String) -> FolderEntry? {
        if isVideo(url) {
            return FolderEntry(url: url, name: name, isDirectory: false, isVideo: true)
        }
        guard isStill(url) else { return nil }
        return FolderEntry(url: url, name: name, isDirectory: false)
    }

    /// Same extensions as the library video list. One directory level only.
    static func isVideo(_ url: URL) -> Bool {
        LibraryItemMenu.videoExtensions.contains(url.pathExtension.lowercased())
    }

    /// A still the folder grid shows. The file is not opened.
    static func isStill(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty || ext == "pdf" { return false }
        if stillExtensions.contains(ext) { return true }
        return ProxyRenderer.rawExtensions.contains(ext)
    }
}

/// One JPEG per source file under `temporaryDirectory/ZImage/folder-previews/`.
/// Long edge at most 250. JPEG quality is 70%. The cap starts at 200 MB and is kept across launches.
/// Quitting and opening another folder leave these files in place.
nonisolated enum FolderPreviewCache {
    static let maxLongEdge = 250
    /// `kCGImageDestinationLossyCompressionQuality`. 0.7 is 70%.
    static let jpegQuality = 0.7
    static let defaultMegabytes = 200
    static let defaultsKey = "ZImage.previewCacheMegabytes"
    static let defaultByteCap: Int64 = 200 * 1024 * 1024
    static var byteCap: Int64 = defaultByteCap

    /// A whole number of megabytes from 1 through 100000. Blank and zero are refused.
    static func megabytes(from text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), (1...100_000).contains(value) else { return nil }
        return value
    }

    static func bytes(forMegabytes megabytes: Int) -> Int64 {
        Int64(megabytes) * 1024 * 1024
    }

    static func storedMegabytes() -> Int {
        let stored = UserDefaults.standard.object(forKey: defaultsKey) as? Int
        guard let stored, (1...100_000).contains(stored) else { return defaultMegabytes }
        return stored
    }

    /// Uses the saved size, or 200 MB when none has been set.
    static func loadStoredCap() {
        applyMegabytes(storedMegabytes(), persist: false)
    }

    static func applyMegabytes(_ megabytes: Int, persist: Bool) {
        byteCap = bytes(forMegabytes: megabytes)
        if persist {
            UserDefaults.standard.set(megabytes, forKey: defaultsKey)
        }
        gate.sync { evictOldestLocked() }
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        func sync<T>(_ body: () throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try body()
        }
    }

    private static let gate = Gate()

    static var directory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ZImage", isDirectory: true)
            .appendingPathComponent("folder-previews", isDirectory: true)
    }

    static func wipe() {
        gate.sync {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Returns the existing JPEG when this source already has one.
    static func ensureJPEG(for source: URL) throws -> URL {
        let destination = directory.appendingPathComponent(fileName(for: source), isDirectory: false)
        let exists = gate.sync { FileManager.default.fileExists(atPath: destination.path) }
        if exists {
            gate.sync {
                touch(destination)
                evictOldestLocked()
            }
            return destination
        }
        let image = try thumbnail(for: source)
        try gate.sync {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                touch(destination)
            } else {
                try writeJPEG(image, to: destination)
            }
            evictOldestLocked()
        }
        return destination
    }

    /// The folder JPEG that shows saved edits. The original thumbnail is left in place.
    static func editedURL(for source: URL) -> URL {
        let stem = (fileName(for: source) as NSString).deletingPathExtension
        return directory.appendingPathComponent(stem + "-edited.jpg")
    }

    static func readEditedJPEG(for source: URL) -> Data? {
        let url = editedURL(for: source)
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return try? Data(contentsOf: url)
    }

    static func writeEditedJPEG(_ data: Data, for source: URL) throws {
        let url = editedURL(for: source)
        try gate.sync {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }

    /// Folder-sized JPEG of a flattened working file. The full TIFF is left unread.
    static func storeEditedJPEG(fromWorkingFile working: URL, for source: URL) -> Data? {
        guard let image = try? thumbnail(for: working) else { return nil }
        let url = editedURL(for: source)
        do {
            try gate.sync {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try writeJPEG(image, to: url)
            }
        } catch {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    static func removeEditedJPEG(for source: URL) {
        try? FileManager.default.removeItem(at: editedURL(for: source))
    }

    static func stamps() -> [FolderPreviewStamp] {
        gate.sync { stampsLocked() }
    }

    /// Drops the stored JPEG for one source so the next pass reads the file again.
    static func forgetJPEG(for source: URL) {
        let destination = directory.appendingPathComponent(fileName(for: source), isDirectory: false)
        gate.sync {
            try? FileManager.default.removeItem(at: destination)
        }
    }

    /// A JPEG already on disk for this source. Nil when the next pass still has to read the file.
    struct StoredPreview: Sendable {
        var key: String
        var jpeg: URL
        var edited: Data?
    }

    /// The cached JPEG for this source, when one is already stored. The file is not rewritten.
    static func existingJPEG(for source: URL) -> URL? {
        let destination = directory.appendingPathComponent(fileName(for: source), isDirectory: false)
        guard FileManager.default.fileExists(atPath: destination.path) else { return nil }
        return destination
    }

    /// True when this source already has a folder JPEG. The file is not rewritten.
    static func hasJPEG(for source: URL) -> Bool {
        existingJPEG(for: source) != nil
    }

    /// Stable per source path. The preview size is not part of the name.
    /// Hashes the path string only. Resolving the URL states the file, and on a network volume that beachballs the window.
    static func fileName(for source: URL) -> String {
        let digest = SHA256.hash(data: Data(source.path.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return hex + ".jpg"
    }

    private static func thumbnail(for source: URL) throws -> CGImage {
        if source.pathExtension.lowercased() == "x3f" {
            return try X3FPreview.fittedImage(url: source, maxLongEdge: maxLongEdge).image
        }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, sourceOptions) else {
            throw FolderPreviewError.unreadable(source.lastPathComponent)
        }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            throw FolderPreviewError.unreadable(source.lastPathComponent)
        }
        if max(image.width, image.height) > maxLongEdge {
            guard let fitted = scale(image, longEdge: maxLongEdge) else {
                throw FolderPreviewError.unreadable(source.lastPathComponent)
            }
            image = fitted
        }
        guard max(image.width, image.height) <= maxLongEdge else {
            throw FolderPreviewError.unreadable(source.lastPathComponent)
        }
        let uti = (CGImageSourceGetType(imageSource) as String?) ?? ""
        if let shown = ProxyRenderer.displayReferred(image, uti: uti) {
            image = shown
        }
        return image
    }

    private static func scale(_ image: CGImage, longEdge: Int) -> CGImage? {
        let width = image.width
        let height = image.height
        let edge = max(width, height)
        guard edge > longEdge, edge > 0 else { return image }
        let factor = Double(longEdge) / Double(edge)
        let fittedWidth = max(1, Int((Double(width) * factor).rounded(.down)))
        let fittedHeight = max(1, Int((Double(height) * factor).rounded(.down)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: fittedWidth,
                height: fittedHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: fittedWidth, height: fittedHeight))
        return context.makeImage()
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw FolderPreviewError.writeFailed(url.lastPathComponent)
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else {
            throw FolderPreviewError.writeFailed(url.lastPathComponent)
        }
    }

    /// Drops the oldest JPEGs until the directory is within `byteCap`. The newest file stays.
    private static func evictOldestLocked() {
        let manager = FileManager.default
        guard let urls = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        var records: [(url: URL, size: Int64, date: Date)] = []
        for url in urls where url.pathExtension.lowercased() == "jpg" {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            records.append((
                url,
                Int64(values?.fileSize ?? 0),
                values?.contentModificationDate ?? .distantPast
            ))
        }
        records.sort { $0.date < $1.date }
        var total = records.reduce(Int64(0)) { $0 + $1.size }
        var index = 0
        while total > byteCap, index < records.count - 1 {
            try? manager.removeItem(at: records[index].url)
            total -= records[index].size
            index += 1
        }
    }

    private static func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private static func stampsLocked() -> [FolderPreviewStamp] {
        let manager = FileManager.default
        guard let urls = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "jpg" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                let bytes = (try? Data(contentsOf: url)) ?? Data()
                return FolderPreviewStamp(
                    name: url.lastPathComponent,
                    bytes: bytes,
                    modifiedAt: values?.contentModificationDate ?? .distantPast
                )
            }
    }
}

nonisolated struct FolderPreviewStamp: Equatable, Sendable {
    var name: String
    var bytes: Data
    var modifiedAt: Date
}

nonisolated enum FolderPreviewError: Error, Equatable {
    case unreadable(String)
    case writeFailed(String)
}

/// One scroll-geometry sample for the folder grid.
struct FolderScrollSample: Equatable {
    var y: CGFloat
    var contentHeight: CGFloat
    var containerHeight: CGFloat
}

/// Saved folder-grid offsets. Field writes do not refresh the editor.
final class FolderScrollMemory {
    var yByFolder: [String: CGFloat] = [:]
    /// Folder that should return to its saved offset before new scrolling is recorded.
    var holding: String?
    /// Folder whose list should open at the top. A newly selected folder uses this.
    var resetting: String?
    /// Last folder the grid actually showed. Hiding the grid leaves this in place.
    var shownKey: String?
    var wasVisible = false
    var visibleKey: String?
    /// True while a same-folder reload must not adopt a jump back to the top.
    var pinning = false
    var holdWasOn = false
    /// Content height when the hold began. The hold stays until that height changes and the offset returns.
    var pinnedContentHeight: CGFloat?
    var pinSawContentChange = false
}

struct FolderScrollDecision: Equatable {
    var rememberY: CGFloat?
    var scrollTo: CGFloat?
    var clearHold: Bool
}

/// Keeps a vertical offset while a preview grid is off screen, then puts it back.
struct KeptScroll: ViewModifier {
    var visible: Bool
    var key: String
    /// Same folder, new rows. Hold the offset until the list settles at that place.
    var holdOffset = false
    @State private var scrollPosition = ScrollPosition(y: 0)
    @State private var memory = FolderScrollMemory()

    func body(content: Content) -> some View {
        let _ = pin()
        content
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: FolderScrollSample.self) { geometry in
                FolderScrollSample(
                    y: geometry.contentOffset.y,
                    contentHeight: geometry.contentSize.height,
                    containerHeight: geometry.containerSize.height
                )
            } action: { _, sample in
                follow(sample)
            }
    }

    /// Runs before layout so hiding the grid cannot record the reset-to-top offset.
    /// A different folder opens at the top. Showing the same folder again restores its offset.
    private func pin() {
        if holdOffset && !memory.holdWasOn {
            memory.pinning = true
            memory.pinnedContentHeight = nil
            memory.pinSawContentChange = false
        } else if holdOffset {
            memory.pinning = true
        }
        memory.holdWasOn = holdOffset
        let becameVisible = visible && !memory.wasVisible
        let changedWhileShown = visible && memory.visibleKey != nil && key != memory.visibleKey
        let openedAnotherFolder = becameVisible && memory.shownKey != nil && key != memory.shownKey
        if changedWhileShown || openedAnotherFolder {
            memory.holding = nil
            memory.pinning = false
            memory.pinnedContentHeight = nil
            memory.pinSawContentChange = false
            memory.yByFolder[key] = 0
            memory.resetting = key
        } else if becameVisible {
            memory.resetting = nil
            memory.holding = key
        }
        if visible {
            memory.shownKey = key
        }
        memory.wasVisible = visible
        memory.visibleKey = visible ? key : nil
    }

    private func follow(_ sample: FolderScrollSample) {
        let resetting = memory.resetting == key
        if holdOffset, !resetting {
            memory.pinning = true
        }
        if memory.pinning, !resetting, keepPinnedPlace(sample) {
            return
        }
        let saved = memory.yByFolder[key] ?? 0
        let decision = FolderScrollKeep.decide(
            sample: sample,
            saved: saved,
            holding: !resetting && memory.holding == key,
            folderVisible: visible,
            userMoved: scrollPosition.isPositionedByUser,
            resetToTop: resetting
        )
        if let y = decision.rememberY {
            memory.yByFolder[key] = y
        }
        if decision.clearHold {
            if memory.holding == key {
                memory.holding = nil
            }
            if memory.resetting == key {
                memory.resetting = nil
            }
        }
        if let y = decision.scrollTo {
            scrollPosition.scrollTo(y: y)
        }
    }

    /// A reload can publish offset 0 for the same folder. Put the saved offset back.
    /// A real drag still updates the saved place. Returns true when the sample was handled.
    private func keepPinnedPlace(_ sample: FolderScrollSample) -> Bool {
        if holdOffset, memory.pinnedContentHeight == nil, sample.contentHeight > FolderScrollKeep.minimumSpan {
            memory.pinnedContentHeight = sample.contentHeight
        }
        if let baseline = memory.pinnedContentHeight, abs(sample.contentHeight - baseline) > 1 {
            memory.pinSawContentChange = true
        }
        let saved = memory.yByFolder[key] ?? 0
        guard let target = FolderScrollKeep.restoreTarget(saved: saved, sample: sample) else {
            return true
        }
        let snappedToTop = sample.y < 1 && saved - sample.y > 80
        if snappedToTop || (!scrollPosition.isPositionedByUser && abs(sample.y - target) > 1) {
            scrollPosition.scrollTo(y: target)
            return true
        }
        if abs(sample.y - target) > 1 {
            memory.yByFolder[key] = max(0, sample.y)
            if !holdOffset && scrollPosition.isPositionedByUser {
                memory.pinning = false
                memory.pinnedContentHeight = nil
                memory.pinSawContentChange = false
            }
            return true
        }
        memory.yByFolder[key] = target
        if !holdOffset && memory.pinSawContentChange {
            memory.pinning = false
            memory.pinnedContentHeight = nil
            memory.pinSawContentChange = false
        }
        return true
    }
}

/// Decides whether a geometry change is the user's place in the grid or a tab-switch reset.
enum FolderScrollKeep {
    static let minimumSpan: CGFloat = 40

    static func rememberedY(_ sample: FolderScrollSample) -> CGFloat? {
        guard sample.containerHeight > minimumSpan, sample.contentHeight > minimumSpan else { return nil }
        return max(0, sample.y)
    }

    /// Nil while the grid has no real content yet. Otherwise the saved offset clamped to the content.
    static func restoreTarget(saved: CGFloat, sample: FolderScrollSample) -> CGFloat? {
        guard sample.containerHeight > minimumSpan, sample.contentHeight > minimumSpan else { return nil }
        let maxY = max(0, sample.contentHeight - sample.containerHeight)
        return min(max(0, saved), maxY)
    }

    static func decide(
        sample: FolderScrollSample,
        saved: CGFloat,
        holding: Bool,
        folderVisible: Bool,
        userMoved: Bool,
        resetToTop: Bool = false
    ) -> FolderScrollDecision {
        let none = FolderScrollDecision(rememberY: nil, scrollTo: nil, clearHold: false)
        if resetToTop {
            guard let target = restoreTarget(saved: 0, sample: sample) else { return none }
            if abs(sample.y - target) > 1 {
                return FolderScrollDecision(rememberY: nil, scrollTo: 0, clearHold: false)
            }
            return FolderScrollDecision(rememberY: 0, scrollTo: nil, clearHold: true)
        }
        if holding {
            guard let target = restoreTarget(saved: saved, sample: sample) else { return none }
            if userMoved, abs(sample.y - target) > 1 {
                return FolderScrollDecision(rememberY: max(0, sample.y), scrollTo: nil, clearHold: true)
            }
            if abs(sample.y - target) > 1 {
                return FolderScrollDecision(rememberY: nil, scrollTo: target, clearHold: false)
            }
            return FolderScrollDecision(rememberY: target, scrollTo: nil, clearHold: true)
        }
        guard folderVisible, let y = rememberedY(sample) else { return none }
        return FolderScrollDecision(rememberY: y, scrollTo: nil, clearHold: false)
    }
}

/// Right-click actions for one still in the editor folder grid.
enum EditorImageMenu {
    static let editImage = "Edit Image"
    static let showInFinder = "Show in Finder"
    static let openIn = "Open In"
    static let commandOrder = [editImage, showInFinder, openIn]
    static let videoCommandOrder = [LibraryItemMenu.openWithQuickTime, showInFinder, LibraryItemMenu.openWith]

    static func isEditor(_ application: URL) -> Bool {
        if let bundle = Bundle(url: application), bundle.bundleIdentifier == EditorHandoff.editorBundleID {
            return true
        }
        let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: EditorHandoff.editorBundleID)
        return application.standardizedFileURL.path == editor?.standardizedFileURL.path
    }
}

struct FolderBrowser: View {
    @Bindable var model: EditorModel
    /// False while Server is showing. The grid stays mounted so its offset can return.
    var onScreen = true
    @State private var renameEntry: FolderEntry?
    @State private var renameName = ""
    @State private var fileDrop = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                PreviewSizeSlider(points: Binding(
                    get: { model.previewPoints },
                    set: { model.previewPoints = PreviewSize.clamped($0) }
                ))
                Text(model.folderTitle)
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                FolderNameFilterBar(
                    query: $model.folderNameQuery,
                    filterActive: !model.folderNameFilter.isEmpty,
                    prefix: "Disk",
                    find: { model.findFolderByName() },
                    clear: { model.clearFolderNameFilter() }
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(ChromePalette.panel)

            if let folderMessage = model.folderMessage {
                Text(folderMessage)
                    .font(.body)
                    .foregroundStyle(ChromePalette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(16)
            } else if model.folderURL == nil {
                Text("Open a folder to see its stills and videos.")
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(16)
            } else if !model.folderListingReady {
                Text(FolderPreviewBuild.reading)
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(16)
                    .accessibilityIdentifier("Folder listing status")
            } else if model.folderListingReady && images.isEmpty {
                Text(model.folderNameFilter.isEmpty
                    ? "No still images or videos in this folder."
                    : "No photos match that name or folder.")
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(16)
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                            ForEach(images) { entry in
                                cell(entry)
                                    .id(entry.id)
                            }
                        }
                        .padding(16)
                    }
                    .modifier(KeptScroll(visible: onScreen && model.showsFolderGrid, key: "\(folderKey ?? "")|\(model.folderPageIndex)"))
                    .onChange(of: model.folderRevealTick) { _, _ in
                        guard let key = model.selectedFolderKey else { return }
                        Task { @MainActor in
                            scroller.scrollTo(key, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ChromePalette.panel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("Folder grid")
        .onDrop(of: [.fileURL], isTargeted: $fileDrop) { providers in
            guard onScreen, model.showsFolderGrid, model.folderURL != nil else { return false }
            let incoming = providers
            Task { @MainActor in
                let urls = await FolderDrop.fileURLs(from: incoming)
                model.importDroppedFiles(urls)
            }
            return true
        }
        .overlay {
            if fileDrop {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(ChromePalette.toolActive, lineWidth: 2)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .center) {
            if let meter = model.importMeter {
                ImportProgressCard(meter: meter)
            }
        }
        .alert("Rename", isPresented: renamePresented) {
            TextField("File name", text: $renameName)
            Button("Rename") {
                let entry = renameEntry
                let typed = renameName
                renameEntry = nil
                if let entry, !model.showsDiskMergePreview {
                    model.renameFolderEntry(entry, to: typed)
                }
            }
            Button("Cancel", role: .cancel) {
                renameEntry = nil
            }
        } message: {
            Text("The file stays in this folder.")
        }
    }

    private var renamePresented: Binding<Bool> {
        Binding(
            get: { renameEntry != nil },
            set: { if !$0 { renameEntry = nil } }
        )
    }

    private var folderKey: String? {
        model.folderURL.map { FolderEntry.cacheKey(for: $0) }
    }

    private var images: [FolderEntry] {
        model.pagedFolderEntries
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: model.previewPoints, maximum: model.previewPoints), spacing: 12)]
    }

    private func cell(_ entry: FolderEntry) -> some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(ChromePalette.canvas.opacity(0.12))
                if let data = model.editedPreviewData(for: entry), let image = NSImage(data: data) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(4)
                } else if let jpeg = model.previewJPEG(for: entry),
                   let image = NSImage(contentsOf: jpeg) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(4)
                }
            }
            .frame(width: model.previewPoints, height: model.previewPoints)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(model.selectedFolderKeys.contains(entry.id) ? ChromePalette.accentSoft : Color.clear, lineWidth: 3)
            )
            Text(entry.name)
                .font(.system(size: 12))
                .foregroundStyle(ChromePalette.ink)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: model.previewPoints)
            if entry.isVideo {
                Text("Video")
                    .font(.system(size: 11))
                    .foregroundStyle(ChromePalette.muted)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            model.selectFolderEntry(
                entry,
                shift: flags.contains(.shift),
                extend: flags.contains(.command)
            )
        }
        .onTapGesture(count: 2) {
            model.selectFolderEntry(entry, shift: false)
            model.openListedEntry(entry)
        }
        .contextMenu {
            if entry.isVideo {
                Button("Play") {
                    model.openVideo(at: entry.url)
                }
                Button(LibraryItemMenu.openWithQuickTime) {
                    model.openInQuickTime(entry)
                }
            } else {
                Button(EditorImageMenu.editImage) {
                    model.openListedEntry(entry)
                }
            }
            Button(EditorImageMenu.showInFinder) {
                model.showInFinder(entry)
            }
            if FolderReveal.showsMenu(
                nameFilter: model.folderNameFilter,
                contentSearch: false,
                photoFolder: FolderEntry.cacheKey(for: entry.url.deletingLastPathComponent()),
                openFolder: model.folderURL.map { FolderEntry.cacheKey(for: $0) } ?? ""
            ) {
                Button(FolderReveal.selectFolder) {
                    model.selectFolderEntry(entry, shift: false)
                    model.showContainingFolder(of: entry)
                }
                .accessibilityIdentifier("Select folder")
                .help("Shows this photo's folder in the tree, clears the name filter, and selects the photo.")
            }
            Menu(entry.isVideo ? LibraryItemMenu.openWith : EditorImageMenu.openIn) {
                let targets = entry.isVideo ? model.videoApplications(for: entry) : model.imageApplications(for: entry)
                if targets.isEmpty {
                    Text("No application")
                } else {
                    ForEach(targets) { target in
                        Button(target.name) {
                            model.open(entry, with: target.url)
                        }
                    }
                }
            }
            if !entry.isVideo, !entry.isDirectory {
                Menu("Edit Copy In") {
                    EditInMenuButtons(
                        model: model,
                        appsEnabled: true,
                        importEnabled: model.canEditIn && model.editInMatches(entry.url),
                        choose: { app in
                            model.selectFolderEntry(entry, shift: false)
                            model.editInPhoto(at: entry.url, app: app, catalog: nil)
                        }
                    )
                }
                .accessibilityIdentifier("Edit Copy In")
                .help("Setup chooses the applications. A copy is written beside this photograph and opened. The original stays.")
            }
            if !entry.isDirectory, !model.showsDiskMergePreview {
                Button(LibraryItemMenu.rename) {
                    renameName = entry.name
                    renameEntry = entry
                }
                .disabled(model.folderRotateBusy || model.exportBusy || model.mergePreviewBusy)
                .accessibilityIdentifier("Rename")
                .help("Gives this file a new name in the same folder.")
            }
            Divider()
            Button("Copy settings") {
                model.copySettings(from: entry.url)
            }
            .disabled(entry.isVideo)
            Button("Paste settings") {
                model.paste(files: model.folderPasteTargets(clicked: entry), catalog: [:])
            }
            .disabled(!model.hasCopiedSettings || model.folderRotateBusy || model.folderPasteTargets(clicked: entry).isEmpty)
            Divider()
            Text(model.sizeLabel(for: entry))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.name)
        .accessibilityHint(entry.isVideo
            ? "Double-click plays this video in the image view. The menu can open it in QuickTime Player or another player."
            : "Double-click edits this image. The menu can show it in Finder or open it in another application.")
        .help(entry.isVideo ? "Double-click plays this video in the image view." : "Double-click edits this image.")
        .overlay {
            ControlClickCatcher {
                model.selectFolderEntry(entry, shift: false, extend: true)
            }
            .accessibilityHidden(true)
        }
    }
}
