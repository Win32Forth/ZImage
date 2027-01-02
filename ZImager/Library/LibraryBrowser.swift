import AppKit
import Darwin
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Photos lists stills and videos together. Review lists the park. Duplicates lists the store. The path stays `Photos/_Duplicates`.
enum LibrarySidebar {
    static let items = ["Photos", "Review", "Duplicates"]

    /// A folder click shows that folder's stills and videos.
    static func sectionAfterTreePick(_: String?) -> String {
        "Photos"
    }

    static func media(for _: String) -> String {
        "photo"
    }
}

/// A file with no confidence stays out of the park. The server `review=1` query is the list the grid loads.
enum ReviewPark {
    static let threshold = 0.70

    static func contains(_ asset: LibraryAsset) -> Bool {
        guard let confidence = asset.captureConfidence else { return false }
        if confidence < threshold { return true }
        let path = asset.relPath ?? ""
        return path.hasPrefix("Photos/_Review/")
    }
}

/// The sandboxed library stored its host and folder bookmark in the container.
/// An unsandboxed launch reads the normal preferences and would otherwise stay offline.
enum SandboxPreferenceImport {
    static func adoptLibraryContainer(into defaults: UserDefaults = .standard) {
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.Win32Forth.ZImageLibrary/Data/Library/Preferences/com.Win32Forth.ZImageLibrary.plist")
        adopt(into: defaults, containerPlist: plist)
    }

    static func adopt(into defaults: UserDefaults, containerPlist: URL) {
        guard let data = try? Data(contentsOf: containerPlist),
              let stored = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return
        }
        let host = defaults.string(forKey: LibraryAppClient.hostDefaultsKey) ?? ""
        let hasServers = defaults.data(forKey: HelperServerList.serversKey) != nil
        if !hasServers, !HelperClient.isIPv4(host),
           let saved = stored[LibraryAppClient.hostDefaultsKey] as? String,
           HelperClient.isIPv4(saved) {
            defaults.set(saved, forKey: LibraryAppClient.hostDefaultsKey)
        }
        if defaults.data(forKey: LibraryFolderBookmark.defaultsKey) == nil,
           let bookmark = stored[LibraryFolderBookmark.defaultsKey] as? Data {
            defaults.set(bookmark, forKey: LibraryFolderBookmark.defaultsKey)
        }
    }
}

enum LibraryFolderBookmark {
    static let defaultsKey = "ZImageLibrary.shareBookmark"

    static func store(_ url: URL, defaults: UserDefaults) throws {
        let data = try bookmarkData(for: url)
        defaults.set(data, forKey: defaultsKey)
    }

    static func data(for url: URL) throws -> Data {
        try bookmarkData(for: url)
    }

    static func url(from data: Data) -> URL? {
        resolveBookmark(data)
    }

    static func resolve(defaults: UserDefaults) -> URL? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return resolveBookmark(data)
    }

    /// A security-scoped bookmark is kept when the sandbox can make one. Otherwise a plain bookmark is enough.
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

    private static func resolveBookmark(_ data: Data) -> URL? {
        var stale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            return url
        }
        stale = false
        return try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
    }
}

enum LibraryPairing {
    static let missingToken = "The helper has no pairing token in .zimage."

    struct Material: Equatable {
        var token: String
        /// True when the one-time file is still on the share. Claim sends the token in the body.
        var fromPairingFile: Bool
    }

    static func material(inLibraryRoot root: URL) throws -> Material {
        let pairing = root.appendingPathComponent(".zimage").appendingPathComponent("PAIRING-TOKEN")
        if FileManager.default.fileExists(atPath: pairing.path) {
            return Material(token: try PairingFile.token(inLibraryRoot: root), fromPairingFile: true)
        }
        let auth = root.appendingPathComponent(".zimage").appendingPathComponent("auth.token")
        let token = (try String(contentsOf: auth, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw HelperError.unauthorized }
        return Material(token: token, fromPairingFile: false)
    }

    /// `//user@DS423._smb._tcp.local/BackupData` or `smb://user@host/share`.
    static func mountHost(fromMountSource source: String) -> String? {
        var text = source
        if text.hasPrefix("smb://") {
            text.removeFirst("smb://".count)
        } else if text.hasPrefix("//") {
            text.removeFirst(2)
        } else {
            return nil
        }
        let hostAndUser = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let host = hostAndUser.split(separator: "@").last.map(String.init) ?? ""
        let name = host.split(separator: ":").first.map(String.init) ?? ""
        return name.isEmpty ? nil : name
    }

    /// The SMB Bonjour name often has no A record. `DS423._smb._tcp.local` is also looked up as `DS423.local`.
    static func lookupNames(forMountHost host: String) -> [String] {
        let marker = "._smb._tcp.local"
        guard host.hasSuffix(marker) else { return [host] }
        let base = String(host.dropLast(marker.count))
        guard !base.isEmpty else { return [host] }
        return [host, base + ".local"]
    }

    static func firstIPv4(mountHost: String, resolve: (String) throws -> String) throws -> String {
        var failure: Error = HelperError.notIPv4
        for name in lookupNames(forMountHost: mountHost) {
            do {
                let address = try resolve(name)
                guard HelperClient.isIPv4(address) else { throw HelperError.notIPv4 }
                return address
            } catch {
                failure = error
            }
        }
        throw failure
    }

    static func mountSource(forPath path: String) -> String? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        return withUnsafePointer(to: info.f_mntfromname) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: info.f_mntfromname)) {
                String(cString: $0)
            }
        }
    }
}

enum LibraryAppClient {
    static let hostDefaultsKey = "ZImageLibrary.helperHost"

    /// Used when the library has no stored IPv4 helper. It does not open a socket.
    static func offline() -> HelperClient {
        HelperClient(credentials: HelperCredentials(host: "0.0.0.0")) { _ in
            throw HelperError.offline
        }
    }
}

struct LibraryGridCell: Equatable, Sendable {
    var imageData: Data?
    /// Helper thumbnail. A cell never stores a file URL of the original.
    var thumbnailURL: URL?
    var badge: String?
    var placeholder: Bool
}

struct LibraryOpenTarget: Identifiable, Equatable, Sendable {
    var url: URL
    var name: String
    var isZImage: Bool
    var id: String { url.path }
}

/// A calendar day written in a filename or folder. The date closest to the file wins.
enum PathCapture {
    private static let patterns = [
        #"(?i)(?:^|[^A-Za-z0-9])IMG_(\d{4})(\d{2})(\d{2})(?:[^0-9]|$)"#,
        #"(?:^|[^0-9])(\d{4})-(\d{2})-(\d{2})(?:[^0-9]|$)"#,
        #"(?:^|[^0-9])(\d{4})(\d{2})(\d{2})(?:[^0-9]|$)"#,
    ]

    static func day(in relPath: String?, now: Date = Date()) -> String? {
        guard let relPath, !relPath.isEmpty else { return nil }
        let base = (relPath as NSString).lastPathComponent
        if let day = findDay(in: base, now: now) { return day }
        return findDay(in: relPath, now: now)
    }

    static func year(in relPath: String?, now: Date = Date()) -> String? {
        guard let relPath else { return nil }
        var found: String?
        for part in relPath.split(separator: "/").dropLast() {
            guard part.count == 4, part.allSatisfy(\.isNumber), let year = Int(part) else { continue }
            if year == 1969 || !yearOK(year, now: now) { continue }
            found = String(format: "%04d", year)
        }
        return found
    }

    /// Shown under a video name, and in the inspector. A catalog day stays the caption.
    static func lines(for relPath: String?, now: Date = Date()) -> [String] {
        if let day = day(in: relPath, now: now) { return ["Path date \(day)"] }
        if let year = year(in: relPath, now: now) { return ["Path year \(year)"] }
        return []
    }

    private static func findDay(in text: String, now: Date) -> String? {
        let padded = " " + text
        let ns = padded as NSString
        let range = NSRange(location: 0, length: ns.length)
        var bestAt = -1
        var best: String?
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in expression.matches(in: padded, range: range) where match.numberOfRanges >= 4 {
                guard let year = int(ns, match.range(at: 1)),
                      let month = int(ns, match.range(at: 2)),
                      let day = int(ns, match.range(at: 3)),
                      valid(year: year, month: month, day: day),
                      yearOK(year, now: now),
                      !epoch(year: year, month: month, day: day) else { continue }
                let at = match.range(at: 1).location
                if best != nil && at <= bestAt { continue }
                bestAt = at
                best = String(format: "%04d-%02d-%02d", year, month, day)
            }
        }
        return best
    }

    private static func int(_ text: NSString, _ range: NSRange) -> Int? {
        guard range.location != NSNotFound else { return nil }
        return Int(text.substring(with: range))
    }

    private static func yearOK(_ year: Int, now: Date) -> Bool {
        year >= 1960 && year <= calendar.component(.year, from: now) + 1
    }

    private static func epoch(year: Int, month: Int, day: Int) -> Bool {
        (year == 1969 && month == 12 && day == 31) || (year == 1970 && month == 1 && day == 1)
    }

    private static func valid(year: Int, month: Int, day: Int) -> Bool {
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = day
        parts.calendar = calendar
        parts.timeZone = calendar.timeZone
        guard let date = calendar.date(from: parts) else { return false }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()
}

/// Right-click actions for one library file. Edit Image is the first command for a still.
/// A video leads with QuickTime Player.
enum LibraryItemMenu {
    static let editImage = "Edit Image"
    static let openWithQuickTime = "Open with QuickTime Player"
    static let quickTimeBundleID = "com.apple.QuickTimePlayerX"
    static let showInFinder = "Show in Finder"
    static let openWith = "Open With"
    static let rename = "Rename"
    static let sizeUnavailable = "Size unavailable"
    static let noDate = "No date"

    static let commandOrder = [editImage, showInFinder, openWith]
    static let videoCommandOrder = [openWithQuickTime, showInFinder, openWith]

    static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "m4p", "avi", "mkv", "mpg", "mpeg", "mpe", "m2v",
        "wmv", "flv", "webm", "3gp", "3g2", "mts", "m2ts", "ts", "vob", "ogv", "asf", "divx",
    ]

    /// A catalog capture time shown as a day. A year-only value stays four digits.
    static func captureLabel(_ captureTime: String?) -> String {
        guard let captureTime, !captureTime.isEmpty else { return noDate }
        if captureTime.count == 4 { return captureTime }
        if captureTime.count >= 10 { return String(captureTime.prefix(10)) }
        return captureTime
    }

    /// The value posted to the helper. A calendar day is midnight UTC. A year stays four digits.
    static func captureRequest(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 4, trimmed.allSatisfy(\.isNumber), Int(trimmed) != nil {
            return trimmed
        }
        if trimmed.count == 10, trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)] == "-", trimmed[trimmed.index(trimmed.startIndex, offsetBy: 7)] == "-" {
            let year = Int(trimmed.prefix(4))
            let month = Int(trimmed.dropFirst(5).prefix(2))
            let day = Int(trimmed.dropFirst(8).prefix(2))
            if let year, let month, let day, calendarDay(year: year, month: month, day: day) {
                return trimmed + "T00:00:00Z"
            }
            return nil
        }
        if trimmed.contains("T"), isoTimestamp(trimmed) {
            return trimmed
        }
        return nil
    }

    private static func calendarDay(year: Int, month: Int, day: Int) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = day
        parts.calendar = calendar
        parts.timeZone = calendar.timeZone
        guard let date = calendar.date(from: parts) else { return false }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day
    }

    private static func isoTimestamp(_ text: String) -> Bool {
        ISO8601DateFormatter().date(from: text) != nil
    }

    /// The catalog day when one is stored. Otherwise a date written in the path.
    static func videoCaption(captureTime: String?, relPath: String?) -> String {
        let stored = captureLabel(captureTime)
        if stored != noDate { return stored }
        if let day = PathCapture.day(in: relPath) { return day }
        if let year = PathCapture.year(in: relPath) { return year }
        return noDate
    }

    /// Decimal megabytes, the same 1,000,000-byte unit Finder uses for MB.
    static func sizeLabel(bytes: Int?) -> String {
        guard let bytes, bytes >= 0 else { return sizeUnavailable }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }

    /// ZImage stays first. A second copy of the same application is left out.
    static func applications(zimage: URL?, others: [URL], names: (URL) -> String) -> [LibraryOpenTarget] {
        var ordered: [URL] = []
        if let zimage {
            ordered.append(zimage)
        }
        let zimagePath = zimage?.standardizedFileURL.path
        for url in others {
            let path = url.standardizedFileURL.path
            if path == zimagePath || ordered.contains(where: { $0.standardizedFileURL.path == path }) {
                continue
            }
            ordered.append(url)
        }
        return ordered.map { url in
            let isZImage = url.standardizedFileURL.path == zimagePath
            return LibraryOpenTarget(url: url, name: isZImage ? "ZImage" : names(url), isZImage: isZImage)
        }
    }

    /// QuickTime Player stays first. ZImage and a second copy of QuickTime are left out.
    static func videoApplications(quickTime: URL?, others: [URL], editor: URL?, names: (URL) -> String) -> [LibraryOpenTarget] {
        var ordered: [URL] = []
        if let quickTime {
            ordered.append(quickTime)
        }
        let skip = Set([quickTime, editor].compactMap { $0?.standardizedFileURL.path })
        for url in others {
            let path = url.standardizedFileURL.path
            if skip.contains(path) || ordered.contains(where: { $0.standardizedFileURL.path == path }) {
                continue
            }
            ordered.append(url)
        }
        let quickPath = quickTime?.standardizedFileURL.path
        return ordered.map { url in
            let isQuickTime = url.standardizedFileURL.path == quickPath
            return LibraryOpenTarget(url: url, name: isQuickTime ? "QuickTime Player" : names(url), isZImage: false)
        }
    }
}

func cleanFolderNotice(removed: Int, kept: Int) -> String {
    switch (removed, kept) {
    case (0, 0):
        return "This folder has no leftover records."
    case (_, 0):
        return removed == 1 ? "Removed 1 leftover record." : "Removed \(removed) leftover records."
    case (0, 1):
        return "1 record was left in place."
    case (0, _):
        return "\(kept) records were left in place."
    default:
        let removedLine = removed == 1 ? "Removed 1 leftover record." : "Removed \(removed) leftover records."
        let keptLine = kept == 1 ? "1 record was left in place." : "\(kept) records were left in place."
        return removedLine + " " + keptLine
    }
}

func rescanProgressCaption(_ meter: TouchupMeter) -> String {
    if meter.total <= 0 {
        if meter.done > 0 {
            return "\(meter.title), \(DuplicateCopy.count(meter.done)) files"
        }
        return meter.title
    }
    return "\(meter.title), \(DuplicateCopy.count(meter.done)) of \(DuplicateCopy.count(meter.total))"
}

func rescanFinishedNotice(added: Int, removed: Int) -> String {
    switch (added, removed) {
    case (0, 0):
        return "No files were added or removed."
    case (_, 0):
        return added == 1 ? "Added 1 file." : "Added \(added) files."
    case (0, _):
        return removed == 1 ? "Removed 1 deleted file." : "Removed \(removed) deleted files."
    default:
        let add = added == 1 ? "Added 1 file." : "Added \(added) files."
        let drop = removed == 1 ? "Removed 1 deleted file." : "Removed \(removed) deleted files."
        return add + " " + drop
    }
}

/// The folder shown on the Photos tab. The share root is refused.
/// The Photos root is the catalog's first pages. A folder inside it is read from the share.
enum FolderCatalogWait {
    static let seconds: TimeInterval = 180
}

enum DisplayFolder {
    static let root = "Photos"
    static let outsidePhotos = "The display folder must be Photos or a folder inside it."

    static func prefix(selected: URL, libraryRoot: URL) -> String? {
        let rootPath = libraryRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let pickedPath = selected.standardizedFileURL.resolvingSymlinksInPath().path
        if pickedPath == rootPath {
            return nil
        }
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard pickedPath.hasPrefix(rootPrefix) else { return nil }
        let relative = String(pickedPath.dropFirst(rootPrefix.count))
        return canonical(relative)
    }

    /// The share may store the folder as `photos`. Paths inside ZImager stay `Photos`.
    static func canonical(_ relative: String) -> String? {
        var parts = relative.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard let first = parts.first, first.caseInsensitiveCompare(root) == .orderedSame else { return nil }
        parts[0] = root
        return parts.joined(separator: "/")
    }

    /// A trailing slash keeps Photos/2026 from also matching Photos/20260.
    static func needle(_ folder: String) -> String? {
        let parts = folder.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard parts.first == "Photos", parts.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        return parts.joined(separator: "/") + "/"
    }

    /// The parked shelf. A folder named `_Removed` anywhere else is not this shelf.
    static func isRemovedShelf(_ folder: String) -> Bool {
        folder == "Photos/_Removed"
    }
}

/// Selects the folder that holds the current photo and leaves a name search.
enum FolderReveal {
    static let selectFolder = "Select folder"

    /// The catalog folder of a file path such as `Photos/2010/day/photo.jpg`.
    static func catalogFolder(_ relPath: String?) -> String? {
        guard let relPath, !relPath.isEmpty else { return nil }
        let parent = (relPath as NSString).deletingLastPathComponent
        guard parent != relPath else { return nil }
        return DisplayFolder.canonical(parent)
    }

    /// File search and photo search show this command. A photo from another folder does too.
    static func showsMenu(nameFilter: String, contentSearch: Bool, photoFolder: String?, openFolder: String) -> Bool {
        guard photoFolder != nil else { return false }
        if contentSearch { return true }
        if !nameFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return photoFolder != openFolder
    }
}

/// Deletes the files parked in `Photos/_Removed`. The folder itself stays.
enum RemovedShelf {
    struct Result: Equatable {
        var deleted = 0
        var failed = 0
        var missing = false
    }

    static func deleteContents(libraryRoot: URL) -> Result {
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let shelf = root
            .appendingPathComponent("Photos", isDirectory: true)
            .appendingPathComponent("_Removed", isDirectory: true)
        let resolved = shelf.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard resolved.path.hasPrefix(rootPrefix),
              resolved.lastPathComponent == "_Removed",
              resolved.deletingLastPathComponent().lastPathComponent == "Photos" else {
            return Result(failed: 1)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return Result(missing: true)
        }
        let shelfPrefix = resolved.path.hasSuffix("/") ? resolved.path : resolved.path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: resolved,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return Result(failed: 1)
        }
        var files: [URL] = []
        var directories: [URL] = []
        for case let item as URL in enumerator {
            let link = (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
            let itemPath = item.standardizedFileURL.path
            guard itemPath.hasPrefix(shelfPrefix) else {
                enumerator.skipDescendants()
                continue
            }
            if link {
                files.append(item)
                enumerator.skipDescendants()
                continue
            }
            let resolvedItem = item.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolvedItem.hasPrefix(shelfPrefix) else {
                enumerator.skipDescendants()
                continue
            }
            let directory = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if directory {
                directories.append(item)
            } else {
                files.append(item)
            }
        }
        var result = Result()
        for file in files {
            do {
                try FileManager.default.removeItem(at: file)
                result.deleted += 1
            } catch {
                result.failed += 1
            }
        }
        for directory in directories.sorted(by: { $0.path.count > $1.path.count }) {
            if (try? FileManager.default.removeItem(at: directory)) == nil {
                result.failed += 1
            }
        }
        return result
    }
}

/// Moves selected files into a folder the user names.
/// A name is created under Photos. A path such as `2010/2010-05-31` is created there too.
/// The subfolder box puts that name or path under the folder on screen.
enum FolderMove {
    struct Outcome: Equatable {
        var moved = 0
        var stayed = 0
        var directories: [String] = []
        /// Where each file was, for the ones that moved.
        var left: [String] = []
        /// Where each file is after the step. A failed move is left out.
        var placed: [String] = []
    }

    /// One folder, or several separated by slashes. `2010/2010-05-31` and `Photos/2010/2010-05-31` are the same path.
    static func folderName(_ typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("\\") || trimmed.contains("\0") { return nil }
        if trimmed.unicodeScalars.contains(where: { $0.value < 32 }) { return nil }
        var parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !parts.isEmpty else { return nil }
        if parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) { return nil }
        let reserved: Set<String> = ["_Duplicates", "_Review"]
        if parts.contains(where: { reserved.contains($0) }) { return nil }
        if parts[0].caseInsensitiveCompare(DisplayFolder.root) == .orderedSame {
            parts.removeFirst()
        }
        guard !parts.isEmpty else { return nil }
        // Photos/_Removed is the shelf. A longer path that uses that name is still refused.
        if parts.contains("_Removed"), parts != ["_Removed"] { return nil }
        return parts.joined(separator: "/")
    }

    struct FileOutcome: Equatable {
        var moved = 0
        var stayed = 0
        var directories: [URL] = []
    }

    /// Where a Disk file would land. Unchecked uses the opened root, the way Server uses Photos.
    /// Checked uses the folder on screen. The file must already be inside that folder.
    static func diskDestination(root: URL, openFolder: URL, file: URL, folderName raw: String, subfolder: Bool) -> URL? {
        guard let name = folderName(raw) else { return nil }
        let rootKey = FolderEntry.cacheKey(for: root)
        let openKey = FolderEntry.cacheKey(for: openFolder)
        let fileKey = FolderEntry.cacheKey(for: file)
        guard openKey == rootKey || openKey.hasPrefix(rootKey + "/") else { return nil }
        guard fileKey.hasPrefix(openKey + "/") else { return nil }
        // _Removed is the shelf under the opened root. The subfolder box does not nest it.
        if name == "_Removed" {
            let shelf = root.appendingPathComponent("_Removed", isDirectory: true)
            let shelfKey = FolderEntry.cacheKey(for: shelf)
            guard shelfKey == rootKey || shelfKey.hasPrefix(rootKey + "/") else { return nil }
            return shelf
        }
        let base = subfolder ? openFolder : root
        var dest = base
        for part in name.split(separator: "/").map(String.init) {
            dest = dest.appendingPathComponent(part, isDirectory: true)
        }
        let destKey = FolderEntry.cacheKey(for: dest)
        guard destKey == rootKey || destKey.hasPrefix(rootKey + "/") else { return nil }
        return dest
    }

    /// Moves Disk files into the named folders. A file already there stays put.
    static func perform(files: [(source: URL, directory: URL)]) -> FileOutcome {
        var outcome = FileOutcome()
        var seen: [String] = []
        for item in files {
            let parentKey = FolderEntry.cacheKey(for: item.source.deletingLastPathComponent())
            let directoryKey = FolderEntry.cacheKey(for: item.directory)
            if parentKey == directoryKey {
                outcome.stayed += 1
                continue
            }
            guard let claimed = claim(directory: item.directory, fileName: item.source.lastPathComponent) else {
                outcome.stayed += 1
                continue
            }
            do {
                try FileManager.default.createDirectory(at: item.directory, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: item.source, to: claimed)
                outcome.moved += 1
                if !seen.contains(directoryKey) {
                    seen.append(directoryKey)
                    outcome.directories.append(item.directory)
                }
            } catch {
                outcome.stayed += 1
            }
        }
        return outcome
    }

    /// Directory under the library root.
    /// Unchecked lands in `Photos/<name>`. A path lands in `Photos/2010/2010-05-31`.
    /// Checked lands in the open folder.
    static func directory(displayFolder: String, fileRelPath: String, folderName raw: String, subfolder: Bool = false) -> String? {
        guard let name = folderName(raw) else { return nil }
        guard fileRelPath == displayFolder || fileRelPath.hasPrefix(displayFolder + "/") else { return nil }
        let fileParts = fileRelPath.split(separator: "/").map(String.init)
        guard fileParts.count >= 2, fileParts.first == "Photos",
              fileParts.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        let openParts = displayFolder.split(separator: "/").map(String.init)
        guard openParts.first == "Photos", openParts.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        // The shelf is Photos/_Removed. The subfolder box does not create another folder of that name.
        if name == "_Removed" {
            return "Photos/_Removed"
        }
        if subfolder {
            return displayFolder + "/" + name
        }
        return "Photos/\(name)"
    }

    /// A full walk of the open folder, then any destination outside it.
    /// Moving a file does not use this. That walk includes every subfolder, so an originals folder would be scanned in full.
    static func rescanPrefixes(displayFolder: String, destinations: [String]) -> [String] {
        var prefixes = [displayFolder]
        for dest in destinations {
            let covered = prefixes.contains { dest == $0 || dest.hasPrefix($0 + "/") }
            if !covered {
                prefixes.append(dest)
            }
        }
        return prefixes
    }

    static func finishedNotice(name: String, outcome: Outcome) -> String {
        if outcome.moved == 0 {
            return outcome.stayed == 1 ? "The file stayed where it is." : "The files stayed where they are."
        }
        let place = outcome.directories.count == 1 ? (outcome.directories[0]) : name
        if outcome.stayed == 0 {
            return outcome.moved == 1 ? "Moved 1 file to \(place)." : "Moved \(outcome.moved.formatted()) files to \(place)."
        }
        let stayed = outcome.stayed == 1 ? "1 stayed." : "\(outcome.stayed.formatted()) stayed."
        return "Moved \(outcome.moved.formatted()) files to \(place). \(stayed)"
    }

    /// Moves each file into its destination directory. An existing name gets `-2`, `-3`, and so on.
    static func perform(libraryRoot: URL, items: [(sourceRel: String, destDir: String)]) -> Outcome {
        var outcome = Outcome()
        var seen: [String] = []
        for item in items {
            guard let source = fileInsideLibrary(libraryRoot: libraryRoot, relative: item.sourceRel),
                  let directory = directoryInsideLibrary(libraryRoot: libraryRoot, relative: item.destDir) else {
                outcome.stayed += 1
                continue
            }
            // Already in that folder. A second move would rename it to name-2.
            if (item.sourceRel as NSString).deletingLastPathComponent == item.destDir {
                outcome.stayed += 1
                outcome.placed.append(item.sourceRel)
                continue
            }
            guard let claimed = claim(directory: directory, fileName: source.lastPathComponent) else {
                outcome.stayed += 1
                continue
            }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: source, to: claimed)
                outcome.moved += 1
                outcome.left.append(item.sourceRel)
                outcome.placed.append(item.destDir + "/" + claimed.lastPathComponent)
                if !seen.contains(item.destDir) {
                    seen.append(item.destDir)
                }
            } catch {
                outcome.stayed += 1
            }
        }
        outcome.directories = seen
        return outcome
    }

    /// Writes a new file under Photos. An existing name gets `-2`. The relative path is returned.
    static func writeNewFile(libraryRoot: URL, directory: String, fileName: String, data: Data) -> String? {
        guard !data.isEmpty, data.count <= 2_000_000 else { return nil }
        guard let folder = directoryInsideLibrary(libraryRoot: libraryRoot, relative: directory),
              let claimed = claim(directory: folder, fileName: fileName) else {
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: claimed, options: .atomic)
            return directory + "/" + claimed.lastPathComponent
        } catch {
            return nil
        }
    }

    private static func claim(directory: URL, fileName: String) -> URL? {
        guard fileName != ".", fileName != "..", !fileName.contains("/") else { return nil }
        let ext = (fileName as NSString).pathExtension
        let stem = (fileName as NSString).deletingPathExtension
        for number in 1..<1000 {
            let name: String
            if number == 1 {
                name = fileName
            } else if ext.isEmpty {
                name = "\(stem)-\(number)"
            } else {
                name = "\(stem)-\(number).\(ext)"
            }
            let candidate = directory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private static func fileInsideLibrary(libraryRoot: URL, relative: String) -> URL? {
        guard let parent = directoryInsideLibrary(libraryRoot: libraryRoot, relative: (relative as NSString).deletingLastPathComponent) else {
            return nil
        }
        let name = (relative as NSString).lastPathComponent
        guard name != ".", name != "..", !name.contains("/") else { return nil }
        return parent.appendingPathComponent(name)
    }

    /// Resolves existing components. A folder that is not on disk yet stays under its parent.
    private static func directoryInsideLibrary(libraryRoot: URL, relative: String) -> URL? {
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.first == "Photos", parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            return nil
        }
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var url = root
        for part in parts {
            url = url.appendingPathComponent(part, isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path.hasPrefix(rootPrefix) else { return nil }
                url = resolved
            }
        }
        guard url.path.hasPrefix(rootPrefix) else { return nil }
        return url
    }
}

/// Two stills that can be joined, or the sentence that says why not.
enum MergePairLookup {
    case ready(first: URL, second: URL, directory: URL, folder: String)
    case refused(String)
}

enum HDRLookup {
    case ready(files: [URL], directory: URL, folder: String)
    case refused(String)
}

/// One page of the catalog grid. Cells scale the stored preview JPEG.
@MainActor
@Observable
final class LibraryBrowser {
    static let pageLimit = 200

    private var client: HelperClient
    let session: LibrarySession
    var notice: String?
    /// True while Remove from library is moving the current batch.
    private(set) var removalBusy = false
    /// True while Set date is writing the date and moving the current batch.
    private(set) var dateBusy = false
    /// True while Organize is reading the open folder.
    private(set) var organizeBusy = false
    /// Set by Stop. The photo already being read or moved finishes. The next one stays.
    private var organizeStop = false
    /// The folder Organize started on, as shown after the word Organize. Empty when Organize is idle.
    private var organizePlace = ""
    /// The Organize bar. The Status panel reads it. Nil hides that task.
    @ObservationIgnored private var organizeWork: UUID?
    private(set) var organizeMeter: TouchupMeter? {
        didSet { organizeWork = WorkEngine.shared.reflect(existing: organizeWork, meter: organizeMeter, lane: .file, priority: .user) }
    }
    /// True while a page of thumbnails is being indexed. Stop stays off while the loop is waiting.
    private(set) var indexBusy = false
    /// Set by Stop. The thumbnail already being read finishes.
    private var indexStop = false
    /// The index bar. Nil hides it. The task leaves no result. Indexing keeps going.
    @ObservationIgnored private var indexWork: UUID?
    private(set) var indexMeter: TouchupMeter? {
        didSet { indexWork = WorkEngine.shared.reflect(existing: indexWork, meter: indexMeter, lane: .file, priority: .background) }
    }
    /// Text in the content field. Search reads what is in the photo.
    var contentQuery = ""
    /// Replaces the photo grid while set, including an empty list.
    private(set) var contentHits: [LibraryAsset]?
    /// True while a content search is waiting on the helper. The index bar becomes indeterminate.
    @ObservationIgnored private var searchWork: UUID?
    private(set) var contentSearchBusy = false {
        didSet { syncSearchWork() }
    }
    /// Names from this Mac that match the text in the search field.
    private(set) var contentSuggestions: [String] = []
    /// One refresh is skipped after a click, so the chosen name does not open the list again.
    @ObservationIgnored private var suppressContentSuggestions = false
    /// Stays on after the photo grid has been shown, so a server switch keeps indexing.
    @ObservationIgnored private var contentIndexEnabled = false
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var indexGeneration = 0
    /// Catalog pages still waiting to be written. A library rescan does not block them.
    @ObservationIgnored private var activityDrain: Task<Void, Never>?
    @ObservationIgnored private var activityGeneration = 0
    @ObservationIgnored private var activityDrainDepth = 0
    @ObservationIgnored private var indexSpace: ContentSpace?
    /// True while Clean is deleting empty folders, or leftover catalog rows are being dropped.
    private(set) var cleanBusy = false
    /// True while Rescan is walking the displayed folder.
    /// A move, a date, a file rename, and Organize do not wait on this.
    private(set) var rescanBusy = false
    /// Organize wrote the status line. The folder walk already running leaves that line alone.
    @ObservationIgnored private var organizeKeepsNotice = false
    /// True while Move to Folder is moving the current batch, or a folder rename is writing the catalog.
    /// A folder that has already landed on disk does not keep this set. The catalog follow waits on the library scan.
    private(set) var moveBusy = false
    /// The folder typed in Move to Folder. A folder change keeps it.
    var moveFolderText = ""
    /// Moves the open folder. A folder change keeps the check.
    var moveOpenFolder = false
    /// Merges into an existing folder of the same name. Kept with the check above.
    var mergeOpenFolder = false
    /// Moves every photo and video in the open folder. The folder stays where it is.
    var moveAllFromFolder = false
    /// Creates the typed folder inside the one on screen.
    var moveSubfolder = false
    /// True while the merged TIFF is being written. The preview does not set this.
    private(set) var mergeBusy = false
    /// The panorama bar. Nil hides that task. The finished sentence is a result.
    @ObservationIgnored private var panoramaWork: UUID?
    @ObservationIgnored private var panoramaMeter: TouchupMeter? {
        didSet { panoramaWork = WorkEngine.shared.reflect(existing: panoramaWork, meter: panoramaMeter, lane: .file, priority: .user) }
    }
    /// True while Build previews is storing previews for the folder on screen.
    @ObservationIgnored private var previewBuildWork: UUID?
    private(set) var folderPreviewBuildBusy = false {
        didSet { syncPreviewBuildWork() }
    }
    /// Mirror files on this page whose bytes are not on the main server.
    var mirrorMissing: Set<String> = []
    /// True while the main library is being copied onto the mirror, or a photo is being recovered.
    var mirrorBusy = false
    /// One automatic resume per launch. Start mirroring still runs when the button is clicked.
    @ObservationIgnored var mirrorLaunchResumeDone = false
    /// Bumped to stop a mirror copy that is already running.
    var mirrorGeneration = 0
    /// One new photograph at a time. An edit copy for another photo does not wait on this.
    var mirrorFollowUp: Task<Void, Never>?
    /// The newest edit copy requested for a Photos path. An older copy does not overwrite it.
    @ObservationIgnored var mirrorEditEpoch: [String: Int] = [:]
    /// The edit copy still running for that Photos path.
    @ObservationIgnored var mirrorEditTask: [String: Task<Void, Never>] = [:]
    /// The epoch whose copy has finished. A newer epoch stays pending.
    @ObservationIgnored var mirrorEditDone: [String: Int] = [:]
    /// The byte copy already replacing this path's edit files. A newer copy waits, then writes.
    @ObservationIgnored var mirrorEditWrite: [String: Task<Void, Never>] = [:]
    /// Mirror catalog id for a Photos path, so the next save does not ask the catalog again.
    @ObservationIgnored var mirrorUIDByPath: [String: String] = [:]
    /// Preview JPEG for a photograph just duplicated, keyed by its Photos path.
    @ObservationIgnored var plantedPreview: [String: Data] = [:]
    /// Bumped so a late mark pass does not paint over a newer page.
    var mirrorMarkGeneration = 0
    /// The switched-to server does not have the open photo, so Folder view should show.
    var switchNeedsFolderView = false
    /// Bumped when a switch selects a photo, so the grid can scroll that cell into view.
    private(set) var switchScrollTick = 0
    /// The photo a switch just selected.
    private(set) var switchScrollUID: String?
    /// The line under Build. Nil until the button has been used.
    private(set) var folderPreviewBuildNote: String? {
        didSet { syncPreviewBuildWork() }
    }
    /// The folder list that owns the build. A newer list leaves this pass.
    @ObservationIgnored private var previewBuildKey: String?
    /// Bumped after Move to Folder writes a directory, so the folder tree rereads that parent.
    private(set) var folderTreeRevision = 0
    /// Parents whose child lists are stale. Empty until a move lands files in a directory.
    private(set) var folderTreeParents: [String] = []
    /// The folder walk bar. Nil hides it.
    @ObservationIgnored private var rescanWork: UUID?
    private(set) var rescanMeter: TouchupMeter? {
        didSet { rescanWork = WorkEngine.shared.reflect(existing: rescanWork, meter: rescanMeter, lane: .catalog, priority: .background) }
    }
    @ObservationIgnored private var moveWork: UUID?
    @ObservationIgnored private var catalogWork: UUID?
    /// Move to Folder. File moves fill the bar. Catalog recording uses the same bar with its own title.
    private(set) var moveMeter: TouchupMeter? {
        didSet { moveWork = WorkEngine.shared.reflect(existing: moveWork, meter: moveMeter, lane: .file, priority: .user) }
    }
    private var rescanGeneration = 0
    /// Import choices. The copy itself uses `importMeter` and leaves the window usable.
    var showsImportPanel = false
    /// The file being copied. Nil when Import is not copying.
    private(set) var importMeter: TouchupMeter?
    private(set) var importRunning = false
    private var importGeneration = 0
    private(set) var rows: [LibraryAsset] = []
    private(set) var reviewRows: [LibraryAsset] = []
    private(set) var events: [LibraryEvent] = []
    private(set) var reorg: ReorgStatus?
    var reorgPrefix = "Photos"
    /// Relative folder shown in the Photos and Videos grids. Review and Duplicates ignore it.
    var displayFolder = DisplayFolder.root
    /// Up and down while the folder tree is showing. The tree installs this from the rows on screen.
    @ObservationIgnored
    var stepVisibleFolder: ((Int) -> Bool)?
    /// Text in the Server folder name field. Find copies this into `nameFilter`.
    var nameQuery = ""
    /// Applied name filter. The file name and the folder path are matched on this Mac.
    var nameFilter = ""
    /// Page of the folder photo grid. Zero is the first 200 photos.
    private(set) var folderPage = 0
    /// Photos in the open folder, once every page has been read. Nil while that count is unfinished.
    private(set) var folderPhotoTotal: Int?
    /// True while later pages are still being read.
    private(set) var folderPageCounting = false
    private var stillPages: [[LibraryAsset]] = []
    private var pageCursors: [String?] = []
    private var folderVideos: [LibraryAsset] = []
    /// The open folder contains a child folder Organize can enter.
    private(set) var folderHasSubfolders = false
    private var folderListKey = ""
    /// Bumped when a new folder read replaces one that is still counting.
    private var folderListToken = 0
    /// The page a click asked for before it had been read. `Int.max` means the last page.
    private var requestedPage: Int?
    /// Photos, Review, or Duplicates. Previous and Next walk this list.
    var librarySection = "Photos"
    private(set) var reorgNotice: String?
    private(set) var reorgPending: ReorgPending?
    /// Seconds the panel has been counting, stepped every status check.
    private(set) var reorgTick = 0
    private(set) var reorgStatusFault: String?
    private(set) var trim: TrimStatus?
    private(set) var trimNotice: String?
    private(set) var duplicateGroups: [DuplicateGroup] = []
    private(set) var scan: DuplicateScan?
    /// Latest startup task from the helper memory buffer. The toolbar reads this in Server mode.
    private(set) var helperPass: DuplicateScan?
    private(set) var duplicateNotice: String?
    private(set) var duplicateThumbCount = 0
    private(set) var cells: [String: LibraryGridCell] = [:]
    private(set) var previewPoints: Double = PreviewSize.defaultPoints
    private(set) var thumbnailRequestCount = 0
    var libraryRoot: URL
    var selectedUID: String?
    /// Shift-click in a folder grid fills this from the anchor through the clicked photo.
    var selectedUIDs: Set<String> = []
    /// Click order. The first id is the left or the top when two photos are merged.
    var selectionOrder: [String] = []
    var selectionAnchorUID: String?
    /// Edited folder JPEG, preferred over the helper thumbnail.
    var editedJPEG: [String: Data] = [:]
    /// Byte size already read for a menu. Absent until the background read finishes.
    private var listedFileBytes: [String: Int] = [:]
    var selectedEventUID: String?
    var openFile: (URL, String) -> Void
    /// Opens a catalog still with its asset id, so a flattened TIFF can be the edit base immediately.
    var openCatalogFile: ((URL, String, String) -> Void)?
    /// Double-click plays the movie here. The QuickTime menu item does not use this.
    var openVideo: ((URL) -> Void)?
    private var scopedRoot: URL?
    /// Set after `connect` clears the grid, then applied as the new server's pages arrive.
    private var switchRecall: SwitchRecall?

    private struct SwitchRecall {
        var paths: [String]
        var primary: String?
        var opening: Bool
        var opened = false
    }
    private var fetchedThumbs: Set<String> = []
    private var fetchedDuplicateThumbs: Set<String> = []
    private var checkpointed: Set<String> = []
    /// Visible stills this session already tried to reduce. A new folder's rows are not in this set.
    private var previewTried: Set<String> = []
    /// A preview JPEG already on screen, waiting to be stored in the catalog.
    private struct PreviewStoreJob {
        var asset: LibraryAsset
        var facts: Data
    }
    /// Catalog stores for the page on screen. Reducing the next photo does not wait on these.
    @ObservationIgnored private var previewStoreQueue: [PreviewStoreJob] = []
    @ObservationIgnored private var previewStorePump: Task<Void, Never>?
    /// Bumped when the helper changes, so a store for the previous server is not applied.
    @ObservationIgnored private var previewStoreGeneration = 0

    init(client: HelperClient, libraryRoot: URL, openFile: @escaping (URL, String) -> Void) {
        self.client = client
        self.session = LibrarySession(client: client)
        self.libraryRoot = libraryRoot
        self.openFile = openFile
    }

    func adoptLibraryRoot(_ url: URL) {
        if let scopedRoot {
            scopedRoot.stopAccessingSecurityScopedResource()
        }
        if url.startAccessingSecurityScopedResource() {
            scopedRoot = url
        } else {
            scopedRoot = nil
        }
        libraryRoot = url
    }

    /// Switches the grid onto a paired helper. The next reload uses that client.
    func connect(_ client: HelperClient) {
        indexGeneration += 1
        indexTask?.cancel()
        indexTask = nil
        activityGeneration += 1
        activityDrain?.cancel()
        activityDrain = nil
        self.client = client
        session.use(client)
        rows = []
        reviewRows = []
        events = []
        cells = [:]
        fetchedThumbs = []
        checkpointed = []
        previewTried = []
        previewStoreGeneration += 1
        previewStoreQueue.removeAll()
        previewStorePump?.cancel()
        previewStorePump = nil
        previewBuildKey = nil
        folderPreviewBuildBusy = false
        folderPreviewBuildNote = nil
        selectedUID = nil
        selectedUIDs = []
        selectionOrder = []
        selectionAnchorUID = nil
        switchRecall = nil
        switchScrollUID = nil
        editedJPEG = [:]
        selectedEventUID = nil
        notice = nil
        rescanGeneration += 1
        importGeneration += 1
        importRunning = false
        importMeter = nil
        showsImportPanel = false
        rescanBusy = false
        moveBusy = false
        organizeBusy = false
        organizeStop = false
        organizePlace = ""
        cleanBusy = false
        organizeMeter = nil
        indexBusy = false
        indexStop = false
        indexMeter = nil
        contentQuery = ""
        contentHits = nil
        contentSearchBusy = false
        contentSuggestions = []
        suppressContentSuggestions = false
        indexSpace = nil
        mergeBusy = false
        rescanMeter = nil
        moveMeter = nil
        mirrorMissing = []
        mirrorMarkGeneration += 1
        reorg = nil
        reorgNotice = nil
        reorgPending = nil
        reorgStatusFault = nil
        reorgPrefix = "Photos"
        displayFolder = DisplayFolder.root
        nameQuery = ""
        nameFilter = ""
        resetFolderPages()
        trim = nil
        trimNotice = nil
        duplicateGroups = []
        duplicateNotice = nil
        fetchedDuplicateThumbs = []
        if contentIndexEnabled {
            ensureContentIndex()
        }
        if LibraryActivity.hasWork(root: libraryRoot) {
            let generation = activityGeneration
            activityDrain = Task { await drainActivities(generation: generation) }
        }
    }

    /// The photo grid, or the content matches while a search is showing.
    var listedAssets: [LibraryAsset] {
        contentHits ?? rows
    }

    /// Uses this axis list for the next search. Indexing loads the Mac's own labels when this is empty.
    func prepareContentSpace(_ space: ContentSpace) {
        indexSpace = space
    }

    /// Starts indexing once the photo grid has been on screen. A second call does nothing.
    func enableContentIndex() {
        contentIndexEnabled = true
        ensureContentIndex()
    }

    /// Stop finishes the thumbnail already being read, then leaves the loop.
    func stopContentIndex() {
        guard indexBusy, !indexStop else { return }
        indexStop = true
        if let meter = indexMeter {
            indexMeter = TouchupMeter(
                title: ContentIndexCopy.stopping,
                done: meter.done,
                total: meter.total,
                fraction: meter.fraction
            )
        }
    }

    func clearContentSearch() {
        contentQuery = ""
        contentSuggestions = []
        dismissContentHits()
    }

    /// Fills the list under the search field from the names macOS currently provides.
    func refreshContentSuggestions() {
        if suppressContentSuggestions {
            suppressContentSuggestions = false
            contentSuggestions = []
            return
        }
        let typed = contentQuery
        guard typed.contains(where: { !$0.isWhitespace }) else {
            contentSuggestions = []
            return
        }
        if indexSpace == nil {
            indexSpace = VisionTaxonomy.load()
        }
        guard let labels = indexSpace?.labels else {
            contentSuggestions = []
            return
        }
        contentSuggestions = ContentSuggest.matches(labels: labels, typed: typed)
    }

    /// Puts a suggested name into the field. The list closes until the text changes again.
    func chooseContentSuggestion(_ name: String) {
        suppressContentSuggestions = true
        contentQuery = name
        contentSuggestions = []
    }

    /// Folder changes return to the catalog page. The typed words stay in the field.
    func dismissContentHits() {
        guard contentHits != nil else { return }
        contentHits = nil
        trimSelectionToRows()
        refreshMirrorMarks()
    }

    /// Ranks the open folder. Words match the Mac's image labels. A weak score stays off the grid.
    func searchContent() async {
        let text = contentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            dismissContentHits()
            return
        }
        contentSearchBusy = true
        defer { contentSearchBusy = false }
        if indexSpace == nil {
            indexSpace = await Task.detached(priority: .utility) {
                VisionTaxonomy.load()
            }.value
        }
        guard let space = indexSpace else {
            notice = ContentIndexCopy.noLabels
            return
        }
        guard let vector = ContentQuery.vector(labels: space.labels, text: text) else {
            contentHits = []
            trimSelectionToRows()
            notice = ContentIndexCopy.labelMiss
            return
        }
        do {
            let answer = try await client.indexSearch(
                model: space.model,
                folder: displayFolder,
                values: vector,
                limit: 50
            )
            switch answer {
            case .missing:
                notice = ContentIndexCopy.helperUpdate
            case .rejected:
                notice = ContentIndexCopy.searchFailed
            case .value(let page):
                let ids = ContentQuery.visible(page.matches.map { ($0.uid, $0.score) })
                var found: [LibraryAsset] = []
                for uid in ids {
                    if Task.isCancelled { return }
                    if let asset = try await client.catalogAsset(uid: uid) {
                        found.append(asset)
                    }
                }
                contentHits = found
                trimSelectionToRows()
                notice = found.isEmpty ? ContentIndexCopy.noMatch : nil
                await loadContentThumbnails(found)
                refreshMirrorMarks()
            }
        } catch {
            notice = ContentIndexCopy.searchFailed
        }
    }

    private func ensureContentIndex() {
        guard contentIndexEnabled, indexTask == nil else { return }
        let generation = indexGeneration
        indexStop = false
        indexTask = Task { @MainActor in
            await self.indexLoop(generation: generation)
        }
    }

    private var indexYields: Bool {
        organizeBusy || dateBusy || removalBusy || cleanBusy || rescanBusy || moveBusy || mergeBusy || folderPreviewBuildBusy
    }

    private func indexLoop(generation: Int) async {
        defer {
            if indexGeneration == generation {
                indexTask = nil
                indexBusy = false
                indexStop = false
                indexMeter = nil
            }
        }
        if indexSpace == nil {
            indexSpace = await Task.detached(priority: .utility) {
                VisionTaxonomy.load()
            }.value
        }
        guard let space = indexSpace else {
            if indexGeneration == generation, notice == nil {
                notice = ContentIndexCopy.noLabels
            }
            return
        }
        var caughtUp = ""
        var toldUpdate = false
        var skipped: Set<String> = []
        while indexGeneration == generation, !Task.isCancelled {
            if indexStop { return }
            while indexYields, indexGeneration == generation, !indexStop, !Task.isCancelled {
                indexBusy = false
                indexMeter = nil
                try? await Task.sleep(for: .milliseconds(500))
            }
            if indexStop || indexGeneration != generation || Task.isCancelled { return }
            let folder = ContentIndexPlan.folder(displayFolder: displayFolder, caughtUp: caughtUp)
            let pending: IndexFetch<IndexPendingPage>
            do {
                pending = try await client.indexPending(
                    model: space.model,
                    folder: folder,
                    limit: ContentIndexPlan.pageSize
                )
            } catch {
                indexBusy = false
                indexMeter = nil
                try? await Task.sleep(for: .seconds(30))
                continue
            }
            if indexGeneration != generation || Task.isCancelled { return }
            switch pending {
            case .missing:
                indexBusy = false
                indexMeter = nil
                if !toldUpdate {
                    notice = ContentIndexCopy.helperUpdate
                    toldUpdate = true
                }
                try? await Task.sleep(for: .seconds(30))
            case .rejected:
                indexBusy = false
                indexMeter = nil
                try? await Task.sleep(for: .seconds(30))
            case .value(let page):
                let uids = page.uids.filter { !skipped.contains($0) }
                if uids.isEmpty {
                    if folder == displayFolder {
                        caughtUp = displayFolder
                        continue
                    }
                    indexBusy = false
                    indexMeter = nil
                    try? await Task.sleep(for: .seconds(30))
                    continue
                }
                indexBusy = true
                let title = folder.isEmpty ? "Indexing the library" : "Indexing this folder"
                for (offset, uid) in uids.enumerated() {
                    if indexStop {
                        let fraction = uids.isEmpty ? nil : Double(offset) / Double(uids.count)
                        indexMeter = TouchupMeter(
                            title: ContentIndexCopy.stopping,
                            done: offset,
                            total: uids.count,
                            fraction: fraction
                        )
                        return
                    }
                    while indexYields, !indexStop, indexGeneration == generation, !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                    if indexStop || indexGeneration != generation || Task.isCancelled { return }
                    let fraction = Double(offset) / Double(uids.count)
                    indexMeter = TouchupMeter(title: title, done: offset, total: uids.count, fraction: fraction)
                    let jpeg = await indexJPEG(uid: uid)
                    let vector = await Task.detached(priority: .utility) {
                        jpeg.flatMap { VisionTaxonomy.encode(jpeg: $0, space: space) }
                    }.value
                    if indexGeneration != generation || Task.isCancelled { return }
                    guard let vector else {
                        skipped.insert(uid)
                        continue
                    }
                    do {
                        let stored = try await client.putVector(uid: uid, model: space.model, values: vector)
                        if case .value = stored {
                            continue
                        }
                        skipped.insert(uid)
                    } catch {
                        skipped.insert(uid)
                    }
                }
                indexMeter = TouchupMeter(title: title, done: uids.count, total: uids.count, fraction: 1)
                if !folder.isEmpty, folder == displayFolder, page.uids.count < ContentIndexPlan.pageSize {
                    caughtUp = displayFolder
                }
            }
        }
    }

    /// The catalog thumbnail, from the share when it is already there.
    private func indexJPEG(uid: String) async -> Data? {
        let root = libraryRoot
        let relative = MirrorCopy.thumbRelative(uid: uid)
        if !relative.isEmpty {
            let cached = await Task.detached(priority: .utility) { () -> Data? in
                let url = root.appendingPathComponent(relative)
                guard let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= 2_000_000 else { return nil }
                return data
            }.value
            if let cached { return cached }
        }
        return try? await client.thumbnail(uid: uid)
    }

    private func loadContentThumbnails(_ assets: [LibraryAsset]) async {
        for asset in assets {
            if Task.isCancelled { return }
            rememberEditedFile(for: asset)
            if cells[asset.uid]?.imageData != nil { continue }
            guard asset.thumbRel != nil else { continue }
            let url = thumbnailURL(uid: asset.uid)
            do {
                let data = try await client.thumbnail(uid: asset.uid)
                fetchedThumbs.insert(asset.uid)
                cells[asset.uid] = LibraryGridCell(
                    imageData: data,
                    thumbnailURL: url,
                    badge: cellBadge(for: asset),
                    placeholder: false
                )
            } catch {
                if cells[asset.uid]?.imageData == nil {
                    cells[asset.uid] = LibraryGridCell(
                        imageData: nil,
                        thumbnailURL: nil,
                        badge: cellBadge(for: asset),
                        placeholder: true
                    )
                }
            }
        }
    }

    func applyNameFilter() {
        nameFilter = nameQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func clearNameFilter() {
        nameQuery = ""
        nameFilter = ""
    }

    /// Shows the folder of the file double-click opens. A name search is cleared. Photo-search matches return to that folder's page.
    /// The catalog path stays as stored. A missing file does not select a folder that is not there.
    func showContainingFolder(of asset: LibraryAsset) {
        guard let relative = locatedRelative(for: asset),
              let folder = FolderReveal.catalogFolder(relative),
              Self.directory(libraryRoot.appending(path: folder)) else {
            notice = "Could not read this folder."
            return
        }
        if notice == "Could not read this folder." { notice = nil }
        let folderChanges = displayFolder != folder
        let filterWasSet = !nameFilter.isEmpty
        clearNameFilter()
        let hadHits = contentHits != nil
        if hadHits { dismissContentHits() }
        switchRecall = SwitchRecall(paths: [relative], primary: relative, opening: false)
        if folderChanges {
            displayFolder = folder
        }
        // A folder or name-filter change reloads the grid, and that reload selects this photo.
        if folderChanges || filterWasSet { return }
        Task { await noteSwitchPage(); clearIdleFolderRecall() }
    }

    /// `photo` lists stills and videos in the selected folder. `video` is the movie list alone.
    func reload(media: String? = nil) async {
        let folder = (media == "photo" || media == "video") ? displayFolder : nil
        let name = nameFilter.isEmpty ? nil : nameFilter
        if media == "photo" {
            await reloadFolderGrid(under: folder, name: name)
            return
        }
        await session.refresh(media: media, under: folder, name: name)
        if Task.isCancelled { return }
        var loaded = Array(session.rows.prefix(Self.pageLimit))
        if media == "video" {
            loaded = loaded.filter { isVideo($0) }.sorted { captureKey($0) < captureKey($1) }
        }
        rows = loaded
        trimSelectionToRows()
        await loadThumbnails()
    }

    var showsFolderPager: Bool {
        if let folderPhotoTotal, !folderPageCounting { return folderPhotoTotal > FolderPage.limit }
        return stillPages.count > 1
    }

    var folderPagerTitle: String {
        if let folderPhotoTotal, !folderPageCounting {
            return "\(folderPhotoTotal.formatted()) photos"
        }
        return "Counting photos…"
    }

    var folderPagerRange: String {
        guard stillPages.indices.contains(folderPage) else { return "" }
        return FolderPage.range(
            page: folderPage,
            countOnPage: stillPages[folderPage].count,
            total: folderPageCounting ? nil : folderPhotoTotal
        )
    }

    var folderPageCanGoBack: Bool { folderPage > 0 }

    var folderPageCanGoForward: Bool {
        if folderPage + 1 < stillPages.count { return true }
        return folderPageCounting
    }

    func showFirstFolderPage() async {
        await showFolderPage(0)
    }

    func showPreviousFolderPage() async {
        guard folderPage > 0 else { return }
        await showFolderPage(folderPage - 1)
    }

    func showNextFolderPage() async {
        if folderPage + 1 < stillPages.count {
            await showFolderPage(folderPage + 1)
            return
        }
        guard folderPageCounting else { return }
        requestedPage = folderPage + 1
    }

    func showLastFolderPage() async {
        if !folderPageCounting, let total = folderPhotoTotal {
            await showFolderPage(FolderPage.pageCount(total: total) - 1)
            return
        }
        requestedPage = .max
    }

    private func showFolderPage(_ index: Int) async {
        guard stillPages.indices.contains(index) else { return }
        folderPage = index
        applyFolderRows()
        await loadThumbnails()
    }

    private func reloadFolderGrid(under folder: String?, name: String?) async {
        let key = "photo|\(folder ?? "")|\(name ?? "")"
        // A server switch owns this folder until its photo is selected. A second read must not clear that selection.
        if switchRecall != nil, folderPageCounting, folderListKey == key {
            return
        }
        let fresh = key != folderListKey
        if fresh {
            previewStoreQueue.removeAll()
            previewBuildKey = nil
            folderPreviewBuildBusy = false
            folderPreviewBuildNote = nil
            folderListToken += 1
            folderListKey = key
            folderPage = 0
            requestedPage = nil
            stillPages = []
            pageCursors = []
            folderVideos = []
            folderPhotoTotal = nil
            folderPageCounting = true
            previewTried = []
            rows = []
        }
        if name != nil {
            notice = "Searching this folder…"
        }
        var dropped = false
        if fresh || name != nil {
            let savedPage = folderPage
            await walkFolderPhotos(under: folder, name: name, key: key)
            if folderListKey != key || Task.isCancelled { return }
            if !fresh {
                folderPage = min(savedPage, max(0, stillPages.count - 1))
                applyFolderRows()
            }
        } else {
            let outcome = await refreshVisibleFolderPage(under: folder, name: name, key: key)
            dropped = outcome == .dropped
            // An empty cursor page cannot prove the earlier pages are gone. Read the folder again.
            if dropped, folderListKey.isEmpty, !Task.isCancelled {
                folderListToken += 1
                folderListKey = key
                await walkFolderPhotos(under: folder, name: name, key: key)
            }
        }
        guard folderListKey == key, !Task.isCancelled else { return }
        if name != nil { notice = nil }
        if fresh || dropped { trimSelectionToRows() }
        await noteSwitchPage()
        clearIdleFolderRecall()
        await loadThumbnails()
    }

    /// A failed listing keeps the page. An empty directory drops the cached list.
    private enum FolderPageRefresh {
        case kept
        case replaced
        case dropped
    }

    /// The Photos root comes from the catalog, in id order. A clicked folder is the share listing.
    private func usesShareListing(_ folder: String?) -> Bool {
        guard let folder else { return false }
        return folder != DisplayFolder.root
    }

    /// Reads the open folder. A newer folder load owns `folderListKey`. This read stops without writing over it.
    private func walkFolderPhotos(under folder: String?, name: String?, key: String) async {
        let token = folderListToken
        stillPages = []
        pageCursors = []
        folderVideos = []
        folderHasSubfolders = false
        folderPhotoTotal = nil
        folderPageCounting = true
        if usesShareListing(folder) {
            _ = await publishLocalFolder(under: folder, name: name, key: key, token: token, keepPage: false)
            return
        }
        var count = FolderCount()
        let outcome = await readPhotoPages(
            into: &count,
            folder: folder,
            name: name,
            key: key,
            token: token,
            stopWhenTargetFound: switchRecall != nil
        )
        switch outcome {
        case .abandoned:
            return
        case .handoff:
            let snapshot = count
            Task { @MainActor in
                await self.finishFolderCount(snapshot, folder: folder, name: name, key: key, token: token)
            }
        case .done:
            await completeFolderList(count, folder: folder, name: name, key: key, token: token)
        }
    }

    private func refreshVisibleFolderPage(under folder: String?, name: String?, key: String) async -> FolderPageRefresh {
        guard name == nil else { return .kept }
        if usesShareListing(folder) {
            return await publishLocalFolder(under: folder, name: name, key: key, token: folderListToken, keepPage: true)
        }
        return await refreshCatalogPage(under: folder, key: key)
    }

    private struct FolderCount {
        var cursor: String?
        var seenCursors: Set<String> = []
        var seenUIDs: Set<String> = []
        var buffer: [LibraryAsset] = []
        var tailCursor: String?
        var counted = 0
        var failed = false
    }

    private enum FolderRead {
        case done
        case handoff
        case abandoned
    }

    /// Continues a switch count after the photo's page is on screen.
    private func finishFolderCount(_ count: FolderCount, folder: String?, name: String?, key: String, token: Int) async {
        var count = count
        let outcome = await readPhotoPages(
            into: &count,
            folder: folder,
            name: name,
            key: key,
            token: token,
            stopWhenTargetFound: false
        )
        guard outcome == .done else { return }
        await completeFolderList(count, folder: folder, name: name, key: key, token: token)
        guard folderListKey == key, folderListToken == token else { return }
        await finishSwitchRecall()
    }

    /// The catalog's id order. The first 200 are shown as soon as they arrive.
    private func readPhotoPages(
        into count: inout FolderCount,
        folder: String?,
        name: String?,
        key: String,
        token: Int,
        stopWhenTargetFound: Bool
    ) async -> FolderRead {
        while folderListKey == key && folderListToken == token && !Task.isCancelled {
            let page: LibraryPage
            do {
                page = try await client.assets(
                    media: "photo",
                    under: folder,
                    name: name,
                    cursor: count.cursor,
                    timeout: FolderCatalogWait.seconds
                )
            } catch {
                if folderListKey == key && folderListToken == token {
                    count.failed = stillPages.isEmpty && count.buffer.isEmpty
                }
                break
            }
            if folderListKey != key || folderListToken != token || Task.isCancelled {
                abandonFolderList(key: key, token: token, name: name)
                return .abandoned
            }
            session.markReachable()
            let requestCursor = count.cursor
            var lost = false
            for row in page.rows {
                guard !isVideo(row), count.seenUIDs.insert(row.uid).inserted else { continue }
                if let name, !FolderNameFilter.matchesPath(row.relPath ?? "", query: name) {
                    continue
                }
                if count.buffer.isEmpty { count.tailCursor = requestCursor }
                count.buffer.append(row)
                count.counted += 1
                if count.buffer.count == FolderPage.limit {
                    stillPages.append(count.buffer)
                    pageCursors.append(count.tailCursor)
                    count.buffer.removeAll()
                    count.tailCursor = nil
                    await publishArrivedPage(key: key)
                    if folderListKey != key || folderListToken != token || Task.isCancelled {
                        lost = true
                        break
                    }
                }
            }
            if lost || folderListKey != key || folderListToken != token || Task.isCancelled {
                abandonFolderList(key: key, token: token, name: name)
                return .abandoned
            }
            let next = page.nextCursor
            if next.isEmpty || page.rows.isEmpty || !count.seenCursors.insert(next).inserted { break }
            count.cursor = next
            if stopWhenTargetFound, switchTargetIsLoaded() {
                return .handoff
            }
        }
        if folderListKey != key || folderListToken != token || Task.isCancelled {
            abandonFolderList(key: key, token: token, name: name)
            return .abandoned
        }
        return .done
    }

    private func completeFolderList(_ count: FolderCount, folder: String?, name: String?, key: String, token: Int) async {
        if count.failed {
            folderPageCounting = false
            if rows.isEmpty {
                notice = "Could not read this folder."
            }
            return
        }
        if !count.buffer.isEmpty {
            stillPages.append(count.buffer)
            pageCursors.append(count.tailCursor)
        }
        folderPhotoTotal = count.counted
        folderVideos = []
        folderPageCounting = false
        if let requestedPage {
            if requestedPage == .max {
                folderPage = max(0, stillPages.count - 1)
            } else if stillPages.indices.contains(requestedPage) {
                folderPage = requestedPage
            }
            self.requestedPage = nil
        } else if folderPage >= stillPages.count {
            folderPage = max(0, stillPages.count - 1)
        }
        guard folderListKey == key, folderListToken == token, !Task.isCancelled else {
            abandonFolderList(key: key, token: token, name: name)
            return
        }
        applyFolderRows()
        await noteSwitchPage()
        if !rows.isEmpty {
            await loadThumbnails()
        }
    }

    private func publishArrivedPage(key: String) async {
        guard folderListKey == key, !Task.isCancelled else { return }
        let arrived = stillPages.count - 1
        let targetHere = switchTargetIsOnPage(arrived)
        await noteSwitchPage()
        let show = targetHere || folderPage == arrived || (folderPage == 0 && arrived == 0) || requestedPage == arrived
        guard show else { return }
        if requestedPage == arrived {
            folderPage = arrived
            requestedPage = nil
        }
        applyFolderRows()
        if switchRecall != nil && !targetHere { return }
        await loadThumbnails()
    }

    private func switchTargetIsLoaded() -> Bool {
        guard let recall = switchRecall else { return false }
        if let primary = recall.primary {
            return assetForSwitchPath(primary) != nil
        }
        return LibrarySwitch.choice(pages: stillPages, videos: folderVideos, paths: recall.paths, primary: nil) != nil
    }

    private func switchTargetIsOnPage(_ index: Int) -> Bool {
        guard stillPages.indices.contains(index), let recall = switchRecall else { return false }
        let page = stillPages[index]
        if let primary = recall.primary {
            return page.contains { asset in
                asset.relPath?.caseInsensitiveCompare(primary) == .orderedSame
            }
        }
        return page.contains { asset in
            recall.paths.contains { path in
                asset.relPath?.caseInsensitiveCompare(path) == .orderedSame
            }
        }
    }

    /// One catalog page of the Photos root. An empty page drops the list so it can be read again.
    private func refreshCatalogPage(under folder: String?, key: String) async -> FolderPageRefresh {
        guard stillPages.indices.contains(folderPage) else { return .kept }
        let pageIndex = folderPage
        let cursor = pageCursors.indices.contains(pageIndex) ? pageCursors[pageIndex] : nil
        let stills: [LibraryAsset]
        let nextCursor: String
        do {
            let page = try await client.assets(
                media: "photo",
                under: folder,
                name: nil,
                cursor: cursor,
                timeout: FolderCatalogWait.seconds
            )
            guard folderListKey == key, !Task.isCancelled else { return .kept }
            session.markReachable()
            stills = page.rows.filter { !isVideo($0) }
            nextCursor = page.nextCursor
        } catch {
            return .kept
        }
        guard stillPages.indices.contains(pageIndex), folderListKey == key else { return .kept }
        if stills.isEmpty {
            folderListToken += 1
            folderListKey = ""
            stillPages = []
            pageCursors = []
            folderVideos = []
            folderPhotoTotal = 0
            folderPageCounting = false
            folderPage = 0
            requestedPage = nil
            rows = []
            return .dropped
        }
        let previous = Dictionary(uniqueKeysWithValues: stillPages[pageIndex].map { ($0.uid, $0) })
        stillPages[pageIndex] = stills.map { fresh in
            guard fresh.thumbRel == nil, let kept = previous[fresh.uid]?.thumbRel else { return fresh }
            var merged = fresh
            merged.thumbRel = kept
            return merged
        }
        let ended = stills.count < FolderPage.limit || nextCursor.isEmpty
        if ended {
            let drop = pageIndex + 1
            if drop < stillPages.count {
                stillPages.removeSubrange(drop...)
            }
            if drop < pageCursors.count {
                pageCursors.removeSubrange(drop...)
            }
            folderPhotoTotal = stillPages.reduce(0) { $0 + $1.count }
            folderPageCounting = false
            if folderPage >= stillPages.count {
                folderPage = max(0, stillPages.count - 1)
            }
        }
        applyFolderRows()
        return .replaced
    }

    /// One directory listing. Stills are split into pages of 200. Videos stay on the first page.
    private func publishLocalFolder(
        under folder: String?,
        name: String?,
        key: String,
        token: Int,
        keepPage: Bool
    ) async -> FolderPageRefresh {
        guard let folder else {
            folderPageCounting = false
            if rows.isEmpty {
                notice = "Could not read this folder."
            }
            return .kept
        }
        let root = libraryRoot
        let listed = await Task.detached(priority: .userInitiated) {
            FolderMediaScan.list(libraryRoot: root, folder: folder, name: name)
        }.value
        guard folderListKey == key, folderListToken == token, !Task.isCancelled else {
            if !keepPage {
                abandonFolderList(key: key, token: token, name: name)
            }
            return .kept
        }
        guard let listed else {
            if !keepPage {
                folderPageCounting = false
                if rows.isEmpty {
                    notice = "Could not read this folder."
                }
            }
            return .kept
        }
        folderHasSubfolders = !listed.subfolders.isEmpty
        if listed.stills.isEmpty && listed.videos.isEmpty {
            stillPages = []
            pageCursors = []
            folderVideos = []
            folderPhotoTotal = 0
            folderPageCounting = false
            folderPage = 0
            requestedPage = nil
            rows = []
            return .dropped
        }
        var thumbs: [String: String] = [:]
        for asset in stillPages.flatMap({ $0 }) + folderVideos {
            guard let rel = asset.relPath, let thumb = asset.thumbRel else { continue }
            thumbs[rel] = thumb
        }
        let stills = listed.stills.map { fresh -> LibraryAsset in
            guard fresh.thumbRel == nil, let rel = fresh.relPath, let kept = thumbs[rel] else { return fresh }
            var merged = fresh
            merged.thumbRel = kept
            return merged
        }
        stillPages = Self.folderPages(stills, limit: FolderPage.limit)
        pageCursors = Array(repeating: nil, count: stillPages.count)
        folderVideos = listed.videos
        folderPhotoTotal = stills.count
        folderPageCounting = false
        if !keepPage, let requestedPage {
            if requestedPage == .max {
                folderPage = max(0, stillPages.count - 1)
            } else if stillPages.indices.contains(requestedPage) {
                folderPage = requestedPage
            }
            self.requestedPage = nil
        } else if stillPages.isEmpty {
            folderPage = 0
        } else if folderPage >= stillPages.count {
            folderPage = stillPages.count - 1
        }
        applyFolderRows()
        await noteSwitchPage()
        if !rows.isEmpty {
            await loadThumbnails()
        }
        return .replaced
    }

    private static func folderPages(_ stills: [LibraryAsset], limit: Int) -> [[LibraryAsset]] {
        guard limit > 0 else { return stills.isEmpty ? [] : [stills] }
        var pages: [[LibraryAsset]] = []
        var buffer: [LibraryAsset] = []
        buffer.reserveCapacity(min(limit, stills.count))
        for still in stills {
            buffer.append(still)
            if buffer.count == limit {
                pages.append(buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if !buffer.isEmpty {
            pages.append(buffer)
        }
        return pages
    }

    private func applyFolderRows() {
        let page = stillPages.isEmpty ? 0 : min(folderPage, stillPages.count - 1)
        folderPage = page
        let stills = stillPages.indices.contains(page) ? stillPages[page] : []
        let videos = page == 0 ? folderVideos : []
        rows = (stills + videos).sorted { left, right in
            (left.relPath ?? left.uid).localizedStandardCompare(right.relPath ?? right.uid) == .orderedAscending
        }
        // A click during the load said the page was empty. The photos have now arrived.
        if notice == FolderPageRescan.emptyNotice, !rows.isEmpty {
            notice = nil
        }
    }

    /// Takes moved files off the folder grid. The directory is not listed again.
    private func removeListedPaths(_ paths: [String]) {
        let gone = Set(paths)
        guard !gone.isEmpty else { return }
        func drop(_ asset: LibraryAsset) -> Bool {
            guard let rel = asset.relPath else { return false }
            return gone.contains(rel)
        }
        var removedStills = 0
        var keptPages: [[LibraryAsset]] = []
        var keptCursors: [String?] = []
        for index in stillPages.indices {
            let before = stillPages[index].count
            let page = stillPages[index].filter { !drop($0) }
            removedStills += before - page.count
            if page.isEmpty { continue }
            keptPages.append(page)
            keptCursors.append(pageCursors.indices.contains(index) ? pageCursors[index] : nil)
        }
        stillPages = keptPages
        pageCursors = keptCursors
        folderVideos.removeAll(where: drop)
        if var hits = contentHits {
            hits.removeAll(where: drop)
            contentHits = hits
        }
        if let total = folderPhotoTotal {
            folderPhotoTotal = max(0, total - removedStills)
        }
        if folderPage >= max(stillPages.count, 1) {
            folderPage = max(0, stillPages.count - 1)
        }
        applyFolderRows()
        trimSelectionToRows()
    }

    /// Drops an unfinished count so the next open reads the folder again.
    /// A newer load owns the key and is left alone.
    private func abandonFolderList(key: String, token: Int, name: String?) {
        guard folderListKey == key, folderListToken == token else { return }
        folderListToken += 1
        folderListKey = ""
        folderPageCounting = false
        if name != nil { notice = nil }
    }

    private func resetFolderPages() {
        folderListToken += 1
        folderPage = 0
        folderPhotoTotal = nil
        folderPageCounting = false
        stillPages = []
        pageCursors = []
        folderVideos = []
        folderListKey = ""
        requestedPage = nil
    }

    /// Paths of the photos selected on the page now showing.
    func selectedPlace() -> (paths: [String], primary: String?) {
        func rel(for uid: String) -> String? {
            if let path = rows.first(where: { $0.uid == uid })?.relPath { return path }
            for page in stillPages {
                if let path = page.first(where: { $0.uid == uid })?.relPath { return path }
            }
            return folderVideos.first(where: { $0.uid == uid })?.relPath
        }
        var paths: [String] = []
        for uid in selectionOrder {
            if let path = rel(for: uid), !paths.contains(path) {
                paths.append(path)
            }
        }
        for uid in selectedUIDs {
            if let path = rel(for: uid), !paths.contains(path) {
                paths.append(path)
            }
        }
        let primary = selectedUID.flatMap { rel(for: $0) }
        if let primary, !paths.contains(primary) {
            paths.append(primary)
        }
        return (paths, primary)
    }

    /// `connect` has already moved onto the new server and cleared the folder.
    /// The next folder read selects `paths` and, when `opening` is set, opens `primary`.
    /// The page that holds `primary` is read before this returns. Later pages finish afterward.
    func keepLibraryPlace(folder: String, paths: [String], primary: String?, opening: Bool) async {
        guard let folder = LibrarySwitch.folderToKeep(folder) else { return }
        displayFolder = folder
        switchNeedsFolderView = false
        switchRecall = SwitchRecall(paths: paths, primary: primary, opening: opening)
        let key = "photo|\(folder)|"
        folderListToken += 1
        let token = folderListToken
        previewBuildKey = nil
        folderPreviewBuildBusy = false
        folderPreviewBuildNote = nil
        folderListKey = key
        folderPage = 0
        requestedPage = nil
        stillPages = []
        pageCursors = []
        folderVideos = []
        folderPhotoTotal = nil
        folderPageCounting = true
        rows = []
        await showFocus()
        guard folderListToken == token, folderListKey == key else { return }
        await walkFolderPhotos(under: folder, name: nil, key: key)
        guard folderListToken == token, folderListKey == key, !Task.isCancelled else { return }
        if folderPageCounting { return }
        await finishSwitchRecall()
    }

    /// Selects the kept photo on the page that holds it. Opens it once when Image view was showing and the file is here.
    private func noteSwitchPage() async {
        guard var recall = switchRecall else { return }
        guard let choice = LibrarySwitch.choice(
            pages: stillPages,
            videos: folderVideos,
            paths: recall.paths,
            primary: recall.primary
        ) else { return }
        if recall.primary != nil, choice.primaryUID == nil, folderPageCounting { return }
        if folderPage != choice.page {
            folderPage = choice.page
            applyFolderRows()
        }
        selectedUIDs = Set(choice.uids)
        selectionOrder = choice.uids
        selectedUID = choice.primaryUID ?? choice.uids.last
        selectionAnchorUID = selectedUID
        if let selectedUID {
            switchScrollUID = selectedUID
            switchScrollTick += 1
        }
        guard recall.opening, !recall.opened,
              let uid = choice.primaryUID,
              let asset = assetOnLoadedPages(uid),
              let rel = asset.relPath,
              rel.hasPrefix("Photos/"), !rel.contains("..") else {
            switchRecall = recall
            return
        }
        let root = libraryRoot
        let exists = await Task.detached(priority: .utility) {
            FileManager.default.fileExists(atPath: root.appending(path: rel).path)
        }.value
        guard var live = switchRecall, live.opening, !live.opened else { return }
        guard exists else {
            notice = "This photo is not on this server."
            switchNeedsFolderView = true
            live.opened = true
            switchRecall = live
            return
        }
        live.opened = true
        switchRecall = live
        openPrimary(asset)
    }

    /// A folder jump is finished once its photo is selected. An open-on-switch recall stays until that open finishes.
    private func clearIdleFolderRecall() {
        guard let recall = switchRecall, !recall.opening, !folderPageCounting else { return }
        switchRecall = nil
    }

    private func assetOnLoadedPages(_ uid: String) -> LibraryAsset? {
        for page in stillPages {
            if let asset = page.first(where: { $0.uid == uid }) { return asset }
        }
        return folderVideos.first { $0.uid == uid } ?? rows.first { $0.uid == uid }
    }

    /// The catalog walk finished without the photo. A file on disk still opens. A missing file stays in the folder.
    /// A count that is still running keeps the recall so a later page can still select the photo.
    private func finishSwitchRecall() async {
        guard switchRecall != nil, !folderPageCounting else { return }
        guard let recall = switchRecall else { return }
        switchRecall = nil
        guard let primary = recall.primary, !recall.opened else { return }
        guard primary.hasPrefix("Photos/"), !primary.contains("..") else { return }
        let root = libraryRoot
        let exists = await Task.detached(priority: .utility) {
            FileManager.default.fileExists(atPath: root.appending(path: primary).path)
        }.value
        let listed = stillPages.contains { page in
            page.contains { $0.relPath?.caseInsensitiveCompare(primary) == .orderedSame }
        } || folderVideos.contains { $0.relPath?.caseInsensitiveCompare(primary) == .orderedSame }
        guard exists else {
            notice = "This photo is not on this server."
            if recall.opening { switchNeedsFolderView = true }
            return
        }
        if listed {
            if recall.opening, let asset = assetForSwitchPath(primary) {
                openPrimary(asset)
            }
            return
        }
        if recall.opening {
            openFile(root.appending(path: primary), "")
            return
        }
        notice = "This photo is on this server. The catalog has not listed it yet."
    }

    private func assetForSwitchPath(_ path: String) -> LibraryAsset? {
        for page in stillPages {
            if let asset = page.first(where: { $0.relPath?.caseInsensitiveCompare(path) == .orderedSame }) {
                return asset
            }
        }
        return folderVideos.first { $0.relPath?.caseInsensitiveCompare(path) == .orderedSame }
    }

    private func trimSelectionToRows() {
        let alive = Set(listedAssets.map(\.uid))
        selectedUIDs = selectedUIDs.intersection(alive)
        selectionOrder = selectionOrder.filter { selectedUIDs.contains($0) }
        if let selectedUID, !alive.contains(selectedUID) {
            self.selectedUID = nil
        }
        if let anchor = selectionAnchorUID, !selectedUIDs.contains(anchor) {
            selectionAnchorUID = selectedUID
        }
    }

    private func captureKey(_ asset: LibraryAsset) -> String {
        let time = asset.captureTime ?? ""
        return time.isEmpty ? "9999" : time
    }

    /// Loads one reduced JPEG for the selected Review row. The grid request counter stays as it is.
    func ensurePreview(for uid: String?) async {
        guard let uid else { return }
        if cells[uid]?.imageData != nil { return }
        let asset = reviewRows.first { $0.uid == uid }
            ?? contentHits?.first { $0.uid == uid }
            ?? rows.first { $0.uid == uid }
            ?? duplicateGroups.lazy.flatMap(\.members).first { $0.uid == uid }
        guard let asset else { return }
        if asset.thumbRel == nil {
            if let data = await uncatalogedPreview(for: asset) {
                cells[uid] = LibraryGridCell(
                    imageData: data,
                    thumbnailURL: nil,
                    badge: cellBadge(for: asset),
                    placeholder: false
                )
            } else if cells[uid] == nil {
                cells[uid] = LibraryGridCell(
                    imageData: nil,
                    thumbnailURL: nil,
                    badge: cellBadge(for: asset),
                    placeholder: true
                )
            }
            return
        }
        if fetchedThumbs.contains(uid) { return }
        let url = thumbnailURL(uid: uid)
        do {
            let data = try await client.thumbnail(uid: uid)
            fetchedThumbs.insert(uid)
            cells[uid] = LibraryGridCell(
                imageData: data,
                thumbnailURL: url,
                badge: cellBadge(for: asset),
                placeholder: false
            )
        } catch {
            cells[uid] = LibraryGridCell(
                imageData: nil,
                thumbnailURL: nil,
                badge: cellBadge(for: asset),
                placeholder: true
            )
        }
    }

    /// Loads the park into `reviewRows`. The Photos grid rows stay as they are.
    func loadReview() async {
        do {
            let page = try await client.reviewAssets()
            reviewRows = Array(page.rows.prefix(Self.pageLimit))
        } catch {
            reviewRows = []
        }
    }

    /// Selected files that can take a typed date. Parked copies stay where they are.
    func dateTargets() -> [LibraryAsset] {
        let pool = sectionAssets()
        var chosen = pool.filter { selectedUIDs.contains($0.uid) }
        if chosen.isEmpty, let selectedUID, let one = pool.first(where: { $0.uid == selectedUID }) {
            chosen = [one]
        }
        return chosen.filter { !parkedInLibrary($0) }
    }

    /// Selected files in the folder on screen. One selected row is enough.
    private func syncSearchWork() {
        if contentSearchBusy {
            if let searchWork { WorkEngine.shared.drop(searchWork) }
            searchWork = WorkEngine.shared.begin(
                title: "Searching this folder",
                detail: "Searching this folder",
                lane: .catalog,
                priority: .user
            )
            return
        }
        guard let id = searchWork else { return }
        searchWork = nil
        guard let notice, !notice.isEmpty else {
            WorkEngine.shared.drop(id)
            return
        }
        let known = notice == ContentIndexCopy.noMatch
            || notice == ContentIndexCopy.noLabels
            || notice == ContentIndexCopy.labelMiss
            || notice == ContentIndexCopy.helperUpdate
            || notice == ContentIndexCopy.searchFailed
        guard known else {
            WorkEngine.shared.drop(id)
            return
        }
        if notice == ContentIndexCopy.noMatch {
            WorkEngine.shared.finish(id, message: notice)
        } else {
            WorkEngine.shared.fail(id, message: notice)
        }
    }

    private func syncPreviewBuildWork() {
        let note = folderPreviewBuildNote
        let active = folderPreviewBuildBusy || note?.hasPrefix("Building previews.") == true
        previewBuildWork = WorkEngine.shared.syncNote(
            existing: previewBuildWork,
            title: "Build previews",
            note: note,
            active: active,
            lane: .file,
            priority: .background
        )
    }

    private func showCatalog(step: Int, pages: Int) {
        let done = max(0, step - 1)
        let meter = TouchupMeter(
            title: "Recording the move in the catalog.",
            done: done,
            total: pages,
            fraction: pages == 0 ? nil : Double(done) / Double(pages)
        )
        catalogWork = WorkEngine.shared.reflect(
            existing: catalogWork,
            meter: meter,
            lane: .catalog,
            priority: .background
        )
    }

    private func endCatalog(message: String?, failed: Bool) {
        guard let id = catalogWork else { return }
        catalogWork = nil
        guard let message, !message.isEmpty else {
            WorkEngine.shared.drop(id)
            return
        }
        if failed {
            WorkEngine.shared.fail(id, message: message)
        } else {
            WorkEngine.shared.finish(id, message: message)
        }
    }

    func moveTargets() -> [LibraryAsset] {
        var chosen = listedAssets.filter { selectedUIDs.contains($0.uid) }
        if chosen.isEmpty, let selectedUID, let one = listedAssets.first(where: { $0.uid == selectedUID }) {
            chosen = [one]
        }
        return chosen.filter { $0.relPath != nil }
    }

    /// Moves the selection into the named folder, then records the files that left and the files that arrived.
    /// The catalog checks those paths. It does not walk the open folder or the folders inside it.
    /// A path such as `2010/2010-05-31` is created under Photos. `subfolder` puts that path inside the folder on screen.
    func moveSelected(to typed: String, subfolder: Bool = false) async {
        guard !isMirror else { return }
        guard !moveBusy, !mergeBusy, !dateBusy, !organizeBusy, !removalBusy, !cleanBusy else { return }
        guard let name = FolderMove.folderName(typed) else {
            notice = "Type a folder name."
            return
        }
        let assets = moveTargets()
        guard !assets.isEmpty else {
            notice = "Select a file to move."
            return
        }
        var items: [(sourceRel: String, destDir: String)] = []
        for asset in assets {
            guard let rel = asset.relPath,
                  let dir = FolderMove.directory(
                    displayFolder: displayFolder,
                    fileRelPath: rel,
                    folderName: name,
                    subfolder: subfolder
                  ) else {
                continue
            }
            items.append((rel, dir))
        }
        guard !items.isEmpty else {
            notice = "Those files are not in this folder."
            return
        }
        await moveFiles(items, name: name, extraStayed: assets.count - items.count)
    }

    /// Moves every photo and video sitting in the open folder. Later pages are included.
    /// A subfolder stays where it is. The open folder stays where it is.
    /// A matching file name in the destination gets -2. The catalog records the paths that moved.
    func moveAllPhotos(to typed: String, subfolder: Bool = false) async {
        guard !isMirror else { return }
        guard !moveBusy, !mergeBusy, !dateBusy, !organizeBusy, !removalBusy, !cleanBusy else { return }
        guard let folder = DisplayFolder.canonical(displayFolder), folder != DisplayFolder.root else {
            notice = "Open the folder whose photos should move."
            return
        }
        guard let name = FolderMove.folderName(typed) else {
            notice = "Type a folder name."
            return
        }
        moveBusy = true
        notice = "Reading this folder."
        moveMeter = TouchupMeter(title: "Reading this folder.", done: 0, total: 0, fraction: nil)
        let root = libraryRoot
        let listed = await Task.detached(priority: .userInitiated) {
            FolderMediaScan.list(libraryRoot: root, folder: folder, name: nil)
        }.value
        guard let listed else {
            moveBusy = false
            moveMeter = nil
            notice = "Could not read this folder."
            WorkEngine.shared.record(title: "Move", message: notice ?? "", failed: true)
            return
        }
        let assets = listed.stills + listed.videos
        guard !assets.isEmpty else {
            moveBusy = false
            moveMeter = nil
            notice = "This folder has no photos to move."
            WorkEngine.shared.record(title: "Move", message: notice ?? "", failed: false)
            return
        }
        var items: [(sourceRel: String, destDir: String)] = []
        for asset in assets {
            guard let rel = asset.relPath,
                  let dir = FolderMove.directory(
                    displayFolder: folder,
                    fileRelPath: rel,
                    folderName: name,
                    subfolder: subfolder
                  ) else {
                continue
            }
            items.append((rel, dir))
        }
        guard !items.isEmpty else {
            moveBusy = false
            moveMeter = nil
            notice = "Those files are not in this folder."
            WorkEngine.shared.record(title: "Move", message: notice ?? "", failed: true)
            return
        }
        await moveFiles(items, name: name, extraStayed: assets.count - items.count)
    }

    /// Moves these library files, takes them off the grid, and asks the catalog to record the paths.
    /// The catalog write waits on the helper. The files are already in the destination before that wait starts.
    private func moveFiles(
        _ items: [(sourceRel: String, destDir: String)],
        name: String,
        extraStayed: Int
    ) async {
        moveBusy = true
        let total = items.count
        var outcome = FolderMove.Outcome()
        let root = libraryRoot
        for (index, item) in items.enumerated() {
            let place = item.destDir
            let stepTitle = "Moving \(index + 1) of \(total)"
            notice = "\(stepTitle) to \(place)."
            moveMeter = TouchupMeter(
                title: stepTitle,
                done: index,
                total: total,
                fraction: Double(index) / Double(total)
            )
            await Task.yield()
            let step = await Task.detached(priority: .userInitiated) {
                FolderMove.perform(libraryRoot: root, items: [item])
            }.value
            outcome.moved += step.moved
            outcome.stayed += step.stayed
            outcome.left.append(contentsOf: step.left)
            outcome.placed.append(contentsOf: step.placed)
            for dir in step.directories where !outcome.directories.contains(dir) {
                outcome.directories.append(dir)
            }
            moveMeter = TouchupMeter(
                title: stepTitle,
                done: index + 1,
                total: total,
                fraction: Double(index + 1) / Double(total)
            )
        }
        outcome.stayed += extraStayed
        moveBusy = false
        if outcome.moved > 0 {
            refreshFolderTree(for: outcome.directories)
            removeListedPaths(outcome.left)
        }
        let done = FolderMove.finishedNotice(name: name, outcome: outcome)
        guard outcome.moved > 0 else {
            moveMeter = nil
            notice = done
            WorkEngine.shared.record(title: "Move", message: done, failed: false)
            return
        }
        // The files are already in the new folder and off this grid.
        // The catalog records the path that left and the path that arrived. It does not read the folder again.
        moveMeter = nil
        let left = outcome.left
        let placed = outcome.placed
        await Task.detached(priority: .utility) {
            LibraryRelocation.remember(from: left, to: placed, root: root)
            LibraryActivity.enqueue(paths: left + placed, root: root)
        }.value
        notice = "Recording the move in the catalog."
        await Task.yield()
        await drainActivities(quietResult: true)
        let waiting = LibraryActivity.hasWork(root: libraryRoot)
        notice = waiting ? done + " The catalog will record this move when the rescan can write it." : done
        WorkEngine.shared.record(title: "Move", message: notice ?? done, failed: false)
    }

    /// Writes the typed date on every selected file and moves each one into its date folder.
    func setCaptureDate(_ text: String) async {
        guard !isMirror else { return }
        guard !dateBusy, !organizeBusy, !removalBusy, !cleanBusy, !moveBusy, !mergeBusy else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let wire = LibraryItemMenu.captureRequest(trimmed) else {
            notice = "The date was not saved. Use YYYY-MM-DD or a four-digit year."
            return
        }
        let assets = dateTargets()
        guard !assets.isEmpty else {
            notice = "The date was not saved."
            return
        }
        dateBusy = true
        let total = assets.count
        let dateWork = WorkEngine.shared.begin(
            title: "Set date",
            detail: "Moving 0 of \(total) to its date folder.",
            lane: .file,
            priority: .user,
            done: 0,
            total: total,
            fraction: total == 0 ? nil : 0
        )
        defer {
            dateBusy = false
            let line = notice ?? "The date was saved."
            if line.contains("not saved") {
                WorkEngine.shared.fail(dateWork, message: line)
            } else {
                WorkEngine.shared.finish(dateWork, message: line)
            }
        }
        var moved = 0
        var stayed = 0
        for (index, asset) in assets.enumerated() {
            notice = "Moving \(index + 1) of \(total) to its date folder."
            WorkEngine.shared.update(
                dateWork,
                title: "Set date",
                detail: notice ?? "",
                done: index,
                total: total,
                fraction: total == 0 ? nil : Double(index) / Double(total)
            )
            await Task.yield()
            do {
                let reply = try await client.placeCaptureDate(uid: asset.uid, captureTime: wire)
                if reply.error != nil {
                    stayed += 1
                } else {
                    moved += 1
                }
            } catch {
                stayed += total - moved - stayed
                break
            }
        }
        if stayed == 0 {
            notice = moved == 1 ? "Moved to its date folder." : "Moved \(moved) files to their date folders."
        } else if moved == 0 {
            notice = total == 1 ? "The date was not saved." : "The dates were not saved."
        } else {
            notice = "\(moved) moved to their date folders. \(stayed) stayed."
        }
        await reload(media: "photo")
    }

    /// The first page of stills in the open folder. Later pages wait for the next Organize.
    func canOrganizeFirstPage() -> Bool {
        !isMirror && librarySection == "Photos" && FolderOrganize.allows(displayFolder) && (!organizePage().isEmpty || folderHasSubfolders)
    }

    /// Stop finishes the photo already being read or moved, then leaves the rest where they are.
    func stopOrganize() {
        guard organizeBusy, !organizeStop else { return }
        organizeStop = true
        if let meter = organizeMeter {
            showOrganize(status: "Stopping after the current photo", done: meter.done, total: meter.total)
        } else if organizePlace.isEmpty {
            notice = "Stopping after the current photo."
        } else {
            notice = "Organize \(organizePlace). Stopping after the current photo."
        }
    }

    /// Yes reads the first page. Continue reads that page and the pages after it.
    /// A folder that contains folders is included. Continue reads those folders, and the folders inside them.
    /// Yes does that too when the open folder has no photos of its own, and then stops after 200 files.
    /// Photos/_Duplicates and Photos/_Removed are not entered.
    /// A dated event folder moves as one directory into Photos/YYYY. Its files and subfolders stay as they are.
    /// The name becomes YYYY-MM-DD and the event name. A one-digit month or day becomes two digits.
    /// An underscore after the date becomes a space. A camera-card token such as 100_PANA, 100SIGMA, or IMAGES is removed.
    /// When that name is already in the year folder, the two folders become one. A file name already there gains -2.
    /// A photo with a capture date goes to Photos/YYYY/YYYY-MM-DD. A photo with no capture date uses its file date for that same folder.
    /// A photo with neither date goes to Photos/_Review. Organize of Photos/_Review uses the file date the same way.
    /// A dated video goes to Photos/YYYY/YYYY-MM-DD Video. A video with no date stays.
    /// A photo already in its chosen folder stays. A matching DateTimeOriginal, DateTimeDigitized, or DateTime can raise catalog confidence from 0.00 to 1.00.
    /// A moved duplicate leaves its preview in Photos/_Duplicates.
    /// After a page that moved files, the catalog records those paths and the next page starts.
    /// The source folder and each day folder are not walked.
    /// A folder rescan can keep running. It does not block Organize or replace this notice.
    func organizeDisplayFolder(repeating: Bool) async {
        guard !isMirror else { return }
        guard !organizeBusy, !dateBusy, !removalBusy, !cleanBusy, !moveBusy, !mergeBusy else { return }
        guard librarySection == "Photos", FolderOrganize.allows(displayFolder) else {
            notice = "Organize runs on a folder of photos."
            return
        }
        guard nameFilter.isEmpty else {
            notice = "Clear the name filter before Organize."
            return
        }
        let openedEmpty = organizePage().isEmpty
        let openIsEvent = FolderOrganize.eventFolder(named: (displayFolder as NSString).lastPathComponent) != nil
        if openedEmpty, !openIsEvent {
            let root = libraryRoot
            let folder = displayFolder
            let children = await Task.detached(priority: .userInitiated) {
                FolderMediaScan.list(libraryRoot: root, folder: folder, name: nil)?.subfolders ?? []
            }.value
            guard displayFolder != DisplayFolder.root, !children.isEmpty else {
                notice = "Organize \(FolderOrganize.placeName(displayFolder)). This folder has no photos or videos on the first page."
                return
            }
        }
        let descend = displayFolder != DisplayFolder.root && (repeating || openedEmpty)
        let place = FolderOrganize.placeName(displayFolder)
        organizePlace = place
        organizeBusy = true
        organizeKeepsNotice = true
        organizeStop = false
        defer {
            organizeBusy = false
            organizeStop = false
            organizePlace = ""
            organizeMeter = nil
            if let notice, !notice.isEmpty {
                WorkEngine.shared.record(title: "Organize", message: notice, failed: false)
            }
        }
        if repeating {
            showOrganize(status: "Reading this folder", done: 0, total: 0)
            resetFolderPages()
            await reload(media: "photo")
        }
        var folderCount = (!folderPageCounting ? folderPhotoTotal : nil) ?? organizePage().count
        var reviewed = 0
        var dated = 0
        var duplicates = 0
        var stayed = 0
        var confirmed = 0
        var shared = 0
        var confidenceMissed = false
        var acceptConfirm = true
        var yearFolders: [Int: FolderOrganize.YearFolders] = [:]
        var pages = 0
        var pageIndex = 0
        var seen: Set<String> = []
        var needsReload = false
        var stopped = false
        var eventMoved = 0
        var eventBlocked = 0
        var eventStayed = 0
        var eventFailed = 0
        if openIsEvent {
            let step = await moveEventFolders([displayFolder], done: 0, total: 0)
            eventMoved = step.moved
            eventBlocked = step.blocked
            eventStayed = step.stayed
            eventFailed = step.failed
            stopped = step.stopped
            notice = FolderOrganize.summary(
                reviewed: 0,
                dated: 0,
                duplicates: 0,
                stayed: 0,
                stopped: stopped,
                eventMoved: eventMoved,
                eventBlocked: eventBlocked,
                eventStayed: eventStayed,
                eventFailed: eventFailed,
                folder: place
            )
            return
        }
        while librarySection == "Photos", FolderOrganize.allows(displayFolder), nameFilter.isEmpty {
            if organizeStop {
                stopped = true
                break
            }
            if !folderPageCounting, let folderPhotoTotal, folderPhotoTotal > folderCount {
                folderCount = folderPhotoTotal
            }
            let targets = organizePage(at: pageIndex)
            if targets.isEmpty { break }
            pages += 1
            let step = await organizeOnePage(
                targets,
                folderCount: folderCount,
                seen: &seen,
                acceptConfirm: &acceptConfirm,
                yearFolders: &yearFolders
            )
            reviewed += step.reviewed
            dated += step.dated
            duplicates += step.duplicates
            stayed += step.stayed
            confirmed += step.confirmed
            shared += step.shared
            if step.stopped { stopped = true }
            if step.confidenceMissed { confidenceMissed = true }
            let moved = step.reviewed + step.dated + step.duplicates > 0
            if moved {
                await recordOrganizedMoves(step.catalogPaths, done: seen.count, total: folderCount)
                needsReload = false
                pageIndex = 0
            } else {
                needsReload = needsReload || step.confirmed > 0
                pageIndex += 1
            }
            let progressed = step.reviewed + step.dated + step.confirmed > 0
            if stopped { break }
            if !repeating || !progressed { break }
        }
        if descend, !stopped {
            await organizeChildFolders(
                repeating: repeating,
                folderCount: &folderCount,
                reviewed: &reviewed,
                dated: &dated,
                duplicates: &duplicates,
                stayed: &stayed,
                confirmed: &confirmed,
                shared: &shared,
                confidenceMissed: &confidenceMissed,
                acceptConfirm: &acceptConfirm,
                yearFolders: &yearFolders,
                pages: &pages,
                seen: &seen,
                needsReload: &needsReload,
                stopped: &stopped,
                eventMoved: &eventMoved,
                eventBlocked: &eventBlocked,
                eventStayed: &eventStayed,
                eventFailed: &eventFailed
            )
        }
        let events = eventMoved + eventBlocked + eventStayed + eventFailed
        if pages == 0, events == 0 {
            notice = stopped
                ? "Organize \(place) stopped before any photo was moved."
                : "Organize \(place). This folder has no photos or videos on the first page."
            return
        }
        let done = FolderOrganize.summary(
            reviewed: reviewed,
            dated: dated,
            duplicates: duplicates,
            stayed: stayed,
            confirmed: confirmed,
            pages: max(pages, 1),
            confidenceMissed: confidenceMissed,
            shared: shared,
            stopped: stopped,
            eventMoved: eventMoved,
            eventBlocked: eventBlocked,
            eventStayed: eventStayed,
            eventFailed: eventFailed,
            folder: place
        )
        if needsReload {
            organizeMeter = nil
            resetFolderPages()
            await reload(media: "photo")
        }
        // The moved paths are already listed. Writing them does not hold up the next page.
        Task { await drainActivities() }
        notice = done
    }

    private struct OrganizePageStep {
        var reviewed = 0
        var dated = 0
        var duplicates = 0
        var stayed = 0
        var confirmed = 0
        var shared = 0
        var confidenceMissed = false
        var stopped = false
        /// Paths that left, arrived, or were written as a duplicate reference.
        var catalogPaths: [String] = []
    }

    private enum OrganizeConfirm {
        case marked
        case refused
        case unavailable
    }

    private enum OrganizeDestination {
        case folder(String)
        case ambiguous
        case unreadable
    }

    /// Lists `Photos/YYYY` once. The plain day is used when it exists.
    /// Several described folders and no plain day create the plain day.
    /// A video uses `YYYY-MM-DD Video` and does not take a described still folder.
    private func datedFolder(
        _ day: FolderOrganize.Day,
        root: URL,
        video: Bool,
        cache: inout [Int: FolderOrganize.YearFolders]
    ) async -> OrganizeDestination {
        let listed: FolderOrganize.YearFolders
        if let cached = cache[day.year] {
            listed = cached
        } else {
            let found = await Task.detached(priority: .userInitiated) {
                FolderOrganize.childFolders(libraryRoot: root, year: day.year)
            }.value
            cache[day.year] = found
            listed = found
        }
        switch listed {
        case .unreadable:
            return .unreadable
        case .names(let names):
            switch FolderOrganize.datedFolder(day: day, childNames: names, video: video) {
            case .ambiguous:
                return .ambiguous
            case .folder(let path):
                return .folder(path)
            }
        }
    }

    private struct EventMoveCounts {
        var moved = 0
        var blocked = 0
        var stayed = 0
        var failed = 0
        var stopped = false
    }

    /// Moves each dated event folder as one directory. Files and folders inside it keep their names.
    /// A destination that already exists receives this folder's contents. The open folder follows when it is the folder that moved.
    private func moveEventFolders(_ relatives: [String], done: Int, total: Int) async -> EventMoveCounts {
        var counts = EventMoveCounts()
        var paths: [String] = []
        var tree: [String] = []
        for relative in relatives {
            if organizeStop {
                counts.stopped = true
                break
            }
            let label = (relative as NSString).lastPathComponent
            showOrganize(status: "Moving \(label)", done: done, total: total)
            let root = libraryRoot
            let result = await Task.detached(priority: .userInitiated) {
                FolderOrganize.placeEventDirectory(libraryRoot: root, relative: relative)
            }.value
            switch result {
            case .moved(let from, let to):
                counts.moved += 1
                paths.append(from)
                paths.append(to)
                tree.append(from)
                tree.append(to)
                if from == displayFolder {
                    displayFolder = to
                }
            case .blocked:
                counts.blocked += 1
            case .stayed:
                counts.stayed += 1
            case .failed:
                counts.failed += 1
            }
        }
        guard counts.moved > 0 else { return counts }
        refreshFolderTree(for: tree)
        await recordOrganizedMoves(paths, done: done, total: total)
        return counts
    }

    /// Folders inside the open folder. Yes reads at most one page when the open folder has no photos of its own.
    /// Continue reads every nested folder. An idle folder does not stop the folders that follow it.
    /// A dated event folder is moved whole and is not entered.
    private func organizeChildFolders(
        repeating: Bool,
        folderCount: inout Int,
        reviewed: inout Int,
        dated: inout Int,
        duplicates: inout Int,
        stayed: inout Int,
        confirmed: inout Int,
        shared: inout Int,
        confidenceMissed: inout Bool,
        acceptConfirm: inout Bool,
        yearFolders: inout [Int: FolderOrganize.YearFolders],
        pages: inout Int,
        seen: inout Set<String>,
        needsReload: inout Bool,
        stopped: inout Bool,
        eventMoved: inout Int,
        eventBlocked: inout Int,
        eventStayed: inout Int,
        eventFailed: inout Int
    ) async {
        let root = libraryRoot
        let folder = displayFolder
        let limit = repeating ? nil : FolderPage.limit
        showOrganize(status: "Reading event folders", done: seen.count, total: folderCount)
        let events = await Task.detached(priority: .userInitiated) {
            FolderMediaScan.eventFolders(libraryRoot: root, folder: folder, limit: limit)
        }.value
        let movedEvents = await moveEventFolders(events, done: seen.count, total: folderCount)
        eventMoved += movedEvents.moved
        eventBlocked += movedEvents.blocked
        eventStayed += movedEvents.stayed
        eventFailed += movedEvents.failed
        if movedEvents.stopped {
            stopped = true
            return
        }
        showOrganize(status: "Reading the folders inside this folder", done: seen.count, total: folderCount)
        let lists = await Task.detached(priority: .userInitiated) {
            FolderMediaScan.nested(libraryRoot: root, folder: folder, fileLimit: limit)
        }.value
        if !repeating {
            var batch: [LibraryAsset] = []
            for list in lists {
                batch.append(contentsOf: list.stills)
                batch.append(contentsOf: list.videos)
            }
            guard !batch.isEmpty else { return }
            folderCount += batch.count
            pages += 1
            let step = await organizeOnePage(
                batch,
                folderCount: folderCount,
                seen: &seen,
                acceptConfirm: &acceptConfirm,
                yearFolders: &yearFolders
            )
            addOrganize(step, reviewed: &reviewed, dated: &dated, duplicates: &duplicates, stayed: &stayed, confirmed: &confirmed, shared: &shared, confidenceMissed: &confidenceMissed, stopped: &stopped)
            if step.reviewed + step.dated + step.duplicates > 0 {
                await recordOrganizedMoves(step.catalogPaths, done: seen.count, total: folderCount)
                needsReload = false
            } else {
                needsReload = needsReload || step.confirmed > 0
            }
            return
        }
        for list in lists {
            if stopped || organizeStop {
                stopped = true
                break
            }
            folderCount += list.stills.count + list.videos.count
            for page in Self.mediaPages(stills: list.stills, videos: list.videos) {
                if organizeStop {
                    stopped = true
                    break
                }
                pages += 1
                let step = await organizeOnePage(
                    page,
                    folderCount: folderCount,
                    seen: &seen,
                    acceptConfirm: &acceptConfirm,
                    yearFolders: &yearFolders
                )
                addOrganize(step, reviewed: &reviewed, dated: &dated, duplicates: &duplicates, stayed: &stayed, confirmed: &confirmed, shared: &shared, confidenceMissed: &confidenceMissed, stopped: &stopped)
                if step.reviewed + step.dated + step.duplicates > 0 {
                    await recordOrganizedMoves(step.catalogPaths, done: seen.count, total: folderCount)
                    needsReload = false
                } else {
                    needsReload = needsReload || step.confirmed > 0
                }
                if stopped { break }
            }
        }
    }

    private func addOrganize(
        _ step: OrganizePageStep,
        reviewed: inout Int,
        dated: inout Int,
        duplicates: inout Int,
        stayed: inout Int,
        confirmed: inout Int,
        shared: inout Int,
        confidenceMissed: inout Bool,
        stopped: inout Bool
    ) {
        reviewed += step.reviewed
        dated += step.dated
        duplicates += step.duplicates
        stayed += step.stayed
        confirmed += step.confirmed
        shared += step.shared
        if step.confidenceMissed { confidenceMissed = true }
        if step.stopped { stopped = true }
    }

    /// Stills stay in pages of 200. Videos travel with the first of those pages.
    private static func mediaPages(stills: [LibraryAsset], videos: [LibraryAsset]) -> [[LibraryAsset]] {
        var pages = folderPages(stills, limit: FolderPage.limit)
        if pages.isEmpty {
            return videos.isEmpty ? [] : [videos]
        }
        pages[0].append(contentsOf: videos)
        return pages
    }

    /// One page. A still already in its chosen day folder is left there.
    /// A dated video goes to `YYYY-MM-DD Video`. A video with no date stays where it is.
    /// Confidence 0.00 becomes 1.00 when DateTimeOriginal, DateTimeDigitized, or DateTime matches the plain day folder.
    private func organizeOnePage(
        _ targets: [LibraryAsset],
        folderCount: Int,
        seen: inout Set<String>,
        acceptConfirm: inout Bool,
        yearFolders: inout [Int: FolderOrganize.YearFolders]
    ) async -> OrganizePageStep {
        var step = OrganizePageStep()
        let root = libraryRoot
        func halt() -> Bool {
            guard organizeStop else { return false }
            step.stopped = true
            return true
        }
        for asset in targets {
            if halt() { break }
            guard let rel = asset.relPath, let source = fileURL(for: asset) else {
                step.stayed += 1
                markOrganized(asset.uid, status: "Skipping a file with no path", seen: &seen, folderCount: folderCount)
                continue
            }
            let fileName = (rel as NSString).lastPathComponent
            if parkedInLibrary(asset) {
                step.stayed += 1
                markOrganized(asset.uid, status: "Leaving \(fileName) in place", seen: &seen, folderCount: folderCount)
                continue
            }
            let catalog = asset.captureTime
            let video = isVideo(asset)
            if video, seen.contains(asset.uid) { continue }
            let knownPreview = displayImageData(uid: asset.uid) ?? cells[asset.uid]?.imageData
            let thumbRel = asset.thumbRel
            let confidence = asset.captureConfidence
            markOrganized(asset.uid, status: "Reading the date", seen: &seen, folderCount: folderCount)
            let scan = await Task.detached(priority: .userInitiated) { () -> (day: FolderOrganize.Day?, matches: Bool) in
                let lines = video ? MovieHeaderFacts.read(source).lines : ReviewHeaderFacts.read(source).lines
                let day = FolderOrganize.day(catalog: catalog, headerLines: lines, fileURL: video ? nil : source)
                let matches = !video && (day.map { FolderOrganize.headerMatches(day: $0, headerLines: lines) } ?? false)
                return (day, matches)
            }.value
            if halt() { break }
            let directory: String
            if let day = scan.day {
                switch await datedFolder(day, root: root, video: video, cache: &yearFolders) {
                case .unreadable:
                    step.stayed += 1
                    markOrganized(asset.uid, status: "Leaving \(fileName). The year folder could not be read.", seen: &seen, folderCount: folderCount)
                    continue
                case .ambiguous:
                    step.stayed += 1
                    step.shared += 1
                    markOrganized(asset.uid, status: "Leaving \(fileName). Two folders share \(day.dateName).", seen: &seen, folderCount: folderCount)
                    continue
                case .folder(let path):
                    if FolderOrganize.alreadyIn(path: rel, destination: path) {
                        // Confidence is stored only for the plain day folder. The helper refuses a described name.
                        if acceptConfirm, FolderOrganize.confidenceIsZero(confidence), scan.matches, rel.hasPrefix(day.folder + "/") {
                            markOrganized(asset.uid, status: "Setting catalog confidence for \(fileName)", seen: &seen, folderCount: folderCount)
                            switch await confirmPlacedDate(uid: asset.uid, day: day) {
                            case .marked:
                                step.confirmed += 1
                                noteConfirmed(asset.uid, day: day)
                            case .refused:
                                break
                            case .unavailable:
                                step.confidenceMissed = true
                                acceptConfirm = false
                            }
                        }
                        step.stayed += 1
                        markOrganized(asset.uid, status: "Leaving \(fileName) in its date folder", seen: &seen, folderCount: folderCount)
                        continue
                    }
                    directory = path
                }
            } else if video {
                step.stayed += 1
                markOrganized(asset.uid, status: "Leaving \(fileName). No date was found.", seen: &seen, folderCount: folderCount)
                continue
            } else {
                directory = FolderOrganize.folder(for: nil)
            }
            let preview = video ? nil : await Task.detached(priority: .userInitiated) { () -> Data? in
                var preview = knownPreview
                if preview == nil || (preview?.count ?? 0) > 2_000_000, let thumbRel {
                    preview = try? Data(contentsOf: root.appending(path: thumbRel))
                }
                if let current = preview, current.count > 2_000_000 {
                    preview = nil
                }
                if preview == nil {
                    preview = FolderOrganize.previewJPEG(from: source)
                }
                return preview
            }.value
            if halt() { break }
            markOrganized(asset.uid, status: "Moving \(fileName) to \(directory)", seen: &seen, folderCount: folderCount)
            let move = await Task.detached(priority: .userInitiated) { () -> (placed: String?, moved: Bool, reference: String?) in
                let outcome = FolderMove.perform(libraryRoot: root, items: [(rel, directory)])
                guard let placed = outcome.placed.first, outcome.moved > 0 else {
                    return (nil, false, nil)
                }
                let placedURL = root.appending(path: placed)
                let size = Int64((try? placedURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                let neighbors = FolderOrganize.neighbors(of: placedURL.deletingLastPathComponent())
                let duplicate = FolderOrganize.isDuplicate(
                    sourceName: fileName,
                    placedName: placedURL.lastPathComponent,
                    placedSize: size,
                    neighbors: neighbors
                )
                var reference: String?
                if duplicate, let preview {
                    reference = FolderMove.writeNewFile(
                        libraryRoot: root,
                        directory: FolderOrganize.duplicatesFolder,
                        fileName: FolderOrganize.referenceFileName(placedPath: placed),
                        data: preview
                    )
                }
                return (placed, true, reference)
            }.value
            if move.moved, let placed = move.placed {
                if scan.day == nil {
                    step.reviewed += 1
                } else {
                    step.dated += 1
                }
                step.catalogPaths.append(rel)
                step.catalogPaths.append(placed)
            } else {
                step.stayed += 1
            }
            if let reference = move.reference {
                step.duplicates += 1
                step.catalogPaths.append(reference)
            }
            markOrganized(asset.uid, status: "Moving \(fileName) to \(directory)", seen: &seen, folderCount: folderCount)
        }
        return step
    }

    private func markOrganized(_ uid: String, status: String, seen: inout Set<String>, folderCount: Int) {
        seen.insert(uid)
        let done = folderCount > 0 ? min(seen.count, folderCount) : seen.count
        showOrganize(status: status, done: done, total: folderCount)
    }

    /// Sets catalog confidence to 1. A helper without this route answers as unavailable.
    private func confirmPlacedDate(uid: String, day: FolderOrganize.Day) async -> OrganizeConfirm {
        let stamp = String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
        do {
            let call = try await client.confirmCaptureDate(uid: uid, captureTime: stamp)
            if call.error != nil { return .refused }
            if call.asset?.captureConfidence == 1 { return .marked }
            return .refused
        } catch {
            return .unavailable
        }
    }

    /// The grid shows 1.00 before the folder is read again. The file stays in its date folder.
    private func noteConfirmed(_ uid: String, day: FolderOrganize.Day) {
        let stamp = String(format: "%04d-%02d-%02dT00:00:00Z", day.year, day.month, day.day)
        for page in stillPages.indices {
            guard let index = stillPages[page].firstIndex(where: { $0.uid == uid }) else { continue }
            stillPages[page][index].captureConfidence = 1
            stillPages[page][index].captureSource = "user"
            stillPages[page][index].captureTime = stamp
        }
        guard let index = rows.firstIndex(where: { $0.uid == uid }) else { return }
        rows[index].captureConfidence = 1
        rows[index].captureSource = "user"
        rows[index].captureTime = stamp
    }

    private func organizePage() -> [LibraryAsset] {
        organizePage(at: 0)
    }

    /// Stills stay in pages of 200. Videos are listed with the folder, so the first page carries them.
    private func organizePage(at index: Int) -> [LibraryAsset] {
        let stills: [LibraryAsset]
        if stillPages.indices.contains(index) {
            let page = stillPages[index].filter { isStill($0) }
            stills = page.isEmpty && index == 0
                ? Array(rows.filter { isStill($0) }.prefix(FolderPage.limit))
                : page
        } else if index == 0 {
            stills = Array(rows.filter { isStill($0) }.prefix(FolderPage.limit))
        } else {
            stills = []
        }
        guard index == 0 else { return stills }
        let videos = folderVideos.filter { isVideo($0) }
        if stills.isEmpty { return videos }
        return stills + videos
    }

    private func showOrganize(status: String, done: Int, total: Int) {
        let fraction = total > 0 ? min(1, max(0, Double(done) / Double(total))) : nil
        let title = organizePlace.isEmpty ? "Organize. \(status)" : "Organize \(organizePlace). \(status)"
        let meter = TouchupMeter(title: title, done: done, total: total, fraction: fraction)
        organizeMeter = meter
        notice = rescanProgressCaption(meter)
    }

    /// Remembers the files that left and the files that arrived, then reads the folder again.
    /// The helper records those paths later. This does not walk the source folder or each day folder,
    /// and it does not wait for that write.
    private func recordOrganizedMoves(_ paths: [String], done: Int, total: Int) async {
        var unique: [String] = []
        var known = Set<String>()
        for path in paths where known.insert(path).inserted {
            unique.append(path)
        }
        showOrganize(status: "Reading the next page", done: done, total: total)
        let root = libraryRoot
        await Task.detached(priority: .utility) {
            LibraryActivity.enqueue(paths: unique, root: root)
        }.value
        resetFolderPages()
        await reload(media: "photo")
    }

    /// Deletes `folder` and the folders inside it when they contain no files. Photos stays.
    func cleanEmptyDisplayFolder(_ folder: String) async {
        guard !isMirror else { return }
        guard !cleanBusy, !removalBusy, !dateBusy, !organizeBusy, !rescanBusy, !moveBusy, !mergeBusy else { return }
        guard librarySection == "Photos", EmptyFolderClean.allows(folder) else {
            notice = "Clean runs on a folder inside Photos."
            return
        }
        cleanBusy = true
        let cleanWork = WorkEngine.shared.begin(
            title: "Clean",
            detail: "Cleaning empty folders.",
            lane: .file,
            priority: .user
        )
        defer {
            cleanBusy = false
            let line = notice ?? "Clean finished."
            if line.contains("could not") || line.contains("did not run") {
                WorkEngine.shared.fail(cleanWork, message: line)
            } else {
                WorkEngine.shared.finish(cleanWork, message: line)
            }
        }
        notice = "Cleaning empty folders."
        WorkEngine.shared.update(cleanWork, title: "Clean", detail: notice ?? "", done: 0, total: 0, fraction: nil)
        await Task.yield()
        let root = libraryRoot
        let outcome = await Task.detached(priority: .userInitiated) {
            EmptyFolderClean.removeEmpty(libraryRoot: root, folder: folder)
        }.value
        let line = outcome.missing ? "That folder could not be opened." : EmptyFolderClean.summary(removed: outcome.removed.count, failed: outcome.failed, files: outcome.removedFiles, plain: outcome.removedPlain)
        notice = line
        guard !outcome.removed.isEmpty else { return }
        refreshFolderTree(for: outcome.removed)
        let gone = Set(outcome.removed)
        var next = displayFolder
        while next != DisplayFolder.root && (gone.contains(next) || gone.contains(where: { next.hasPrefix($0 + "/") })) {
            let parent = (next as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == next {
                next = DisplayFolder.root
                break
            }
            next = parent
        }
        guard next != displayFolder else { return }
        displayFolder = next
        resetFolderPages()
        await reload(media: "photo")
        notice = line
    }

    /// Drops leftover catalog rows in the open folder. A row goes only when its file is gone and another file here has the same name and size.
    func cleanDisplayFolder() async {
        guard !isMirror else { return }
        guard !cleanBusy, !removalBusy, !dateBusy, !organizeBusy, !moveBusy, !mergeBusy else { return }
        cleanBusy = true
        let cleanWork = WorkEngine.shared.begin(
            title: "Clean",
            detail: "Cleaning leftover records.",
            lane: .catalog,
            priority: .user
        )
        defer {
            cleanBusy = false
            let line = notice ?? "Clean finished."
            if line.contains("did not run") || line.contains("waits until") {
                WorkEngine.shared.fail(cleanWork, message: line)
            } else {
                WorkEngine.shared.finish(cleanWork, message: line)
            }
        }
        notice = "Cleaning leftover records."
        await Task.yield()
        do {
            let reply = try await client.cleanFolder(prefix: displayFolder)
            if reply.error == "busy" {
                notice = "Folder cleanup waits until the helper is idle."
                return
            }
            if reply.error != nil {
                notice = "Folder cleanup did not run."
                return
            }
            let removed = reply.removed ?? 0
            let kept = reply.kept ?? 0
            notice = cleanFolderNotice(removed: removed, kept: kept)
            if removed > 0 {
                await reload(media: "photo")
            }
        } catch {
            notice = "Folder cleanup did not run."
        }
    }

    /// Deletes every file in Photos/_Removed on the server on screen, then asks the helper to drop those catalog rows.
    func deleteAllRemoved() async {
        guard DisplayFolder.isRemovedShelf(displayFolder) else { return }
        guard !removalBusy, !rescanBusy, !dateBusy, !organizeBusy, !cleanBusy, !moveBusy, !mergeBusy else { return }
        removalBusy = true
        notice = "Deleting photos in Photos/_Removed."
        let deleteWork = WorkEngine.shared.begin(
            title: "Delete ALL",
            detail: notice ?? "",
            lane: .file,
            priority: .user
        )
        let root = libraryRoot
        let result = await Task.detached(priority: .userInitiated) {
            RemovedShelf.deleteContents(libraryRoot: root)
        }.value
        removalBusy = false
        guard DisplayFolder.isRemovedShelf(displayFolder) else {
            WorkEngine.shared.drop(deleteWork)
            return
        }
        if result.missing || (result.deleted == 0 && result.failed > 0) {
            notice = "Photos/_Removed could not be opened."
            WorkEngine.shared.fail(deleteWork, message: notice ?? "")
            return
        }
        // The catalog page still on screen is the folder from before this delete.
        resetFolderPages()
        rows = []
        trimSelectionToRows()
        if result.failed > 0 {
            notice = "Deleted \(result.deleted.formatted()) files. \(result.failed.formatted()) stayed in Photos/_Removed."
        } else if result.deleted == 0 {
            notice = "Photos/_Removed is already empty."
        } else if result.deleted == 1 {
            notice = "Deleted 1 file from Photos/_Removed."
        } else {
            notice = "Deleted \(result.deleted.formatted()) files from Photos/_Removed."
        }
        WorkEngine.shared.finish(deleteWork, message: notice ?? "")
        rescanFolderInFull()
    }

    /// The open folder, including a catalog spelling that differs only by case.
    private func showsFolder(_ folder: String) -> Bool {
        displayFolder.caseInsensitiveCompare(folder) == .orderedSame
    }

    /// Opens the chooser. The selected folder is the destination unless each photo uses its own date.
    func beginImport() {
        guard !isMirror else {
            notice = FolderDrop.mirrorNotice
            return
        }
        guard !importRunning else {
            notice = FolderImport.busyNotice
            return
        }
        showsImportPanel = true
    }

    /// Copies the chosen photos. `useSelectedFolder` uses the folder on screen. Otherwise each photo uses its date.
    func importChosen(_ urls: [URL], useSelectedFolder: Bool) {
        showsImportPanel = false
        guard !urls.isEmpty else { return }
        if useSelectedFolder {
            guard let folder = importFolder() else { return }
            startImport(urls, folder: folder)
        } else {
            startImport(urls, folder: nil)
        }
    }

    /// True when the folder on screen can receive a copy.
    func canImportIntoSelectedFolder() -> Bool {
        importFolder() != nil
    }

    /// The folder on screen, when it is inside Photos and is not a shelf.
    func importFolderTitle() -> String {
        if let folder = importFolder() { return folder }
        if FolderImport.shelf(displayFolder) { return FolderImport.shelfNotice }
        if displayFolder == DisplayFolder.root { return FolderImport.rootNotice }
        return DisplayFolder.outsidePhotos
    }

    private func importFolder() -> String? {
        guard DisplayFolder.needle(displayFolder) != nil else { return nil }
        guard displayFolder != DisplayFolder.root else { return nil }
        guard !FolderImport.shelf(displayFolder) else { return nil }
        return displayFolder
    }

    /// Copies dropped photos into the folder on screen. The file that was dropped stays in its original place.
    /// The catalog records the copies after the progress card closes.
    func importDroppedFiles(_ urls: [URL]) {
        guard !isMirror else {
            notice = FolderDrop.mirrorNotice
            return
        }
        guard !importRunning else {
            notice = FolderImport.busyNotice
            return
        }
        guard let folder = importFolder() else {
            notice = importFolderTitle()
            return
        }
        startImport(urls, folder: folder)
    }

    /// `folder` nil files each photo by its date and creates that day folder.
    private func startImport(_ urls: [URL], folder: String?) {
        guard !importRunning else {
            notice = FolderImport.busyNotice
            return
        }
        importRunning = true
        importGeneration += 1
        let generation = importGeneration
        let root = libraryRoot
        let batch = Array(urls.prefix(FolderDrop.cap))
        let overflow = urls.count - batch.count
        Task {
            var outcome = FolderDrop.Outcome()
            if overflow > 0 { outcome.failed += overflow }
            let cache = FolderImport.YearCache()
            for (index, url) in batch.enumerated() {
                guard generation == self.importGeneration else { break }
                let name = url.lastPathComponent
                self.importMeter = TouchupMeter(
                    title: "Copying \(name)",
                    done: index,
                    total: batch.count,
                    fraction: batch.isEmpty ? nil : Double(index) / Double(batch.count)
                )
                self.notice = "Copying \(index + 1) of \(batch.count). \(name)"
                await Task.yield()
                let step = await Task.detached(priority: .userInitiated) {
                    FolderImport.copyOne(url: url, libraryRoot: root, folder: folder, cache: cache)
                }.value
                FolderDrop.merge(&outcome, step)
            }
            guard generation == self.importGeneration else { return }
            self.importMeter = nil
            self.importRunning = false
            let line = FolderImport.summary(outcome: outcome)
            self.notice = line
            guard !outcome.copied.isEmpty else {
                WorkEngine.shared.record(title: "Import", message: line, failed: outcome.failed > 0 || outcome.missingFolder)
                return
            }
            for relative in outcome.copied {
                self.mirrorCopiedPhoto(relative: relative)
            }
            self.refreshFolderTree(for: outcome.directories)
            WorkEngine.shared.record(title: "Import", message: line, failed: false)
            let refresh = outcome.directories
            await self.catalogImportedFiles(outcome.copied, refresh: refresh)
        }
    }

    /// Lists the copied paths. A running catalog drain keeps going. This does not set a busy flag.
    private func catalogImportedFiles(_ paths: [String], refresh folders: [String]) async {
        let root = libraryRoot
        await Task.detached(priority: .utility) {
            LibraryActivity.enqueue(paths: paths, root: root)
        }.value
        notice = "Recording the imported photos in the catalog."
        await drainActivities(
            quietResult: false,
            doneNote: "Recorded the imported photos in the catalog."
        )
        while activityDrainDepth > 0, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if LibraryActivity.hasWork(root: libraryRoot), activityDrainDepth == 0, !Task.isCancelled {
            await drainActivities(
                quietResult: false,
                doneNote: "Recorded the imported photos in the catalog."
            )
        }
        if LibraryActivity.hasWork(root: libraryRoot) {
            notice = "The catalog will record the imported photos when the rescan can write."
        } else {
            notice = "Recorded the imported photos in the catalog."
        }
        guard let open = folders.first(where: { showsFolder($0) }), open != DisplayFolder.root else { return }
        guard showsFolder(open) else { return }
        let key = "photo|\(open)|\(nameFilter)"
        if folderListKey == key { folderListKey = "" }
        await reload(media: "photo")
    }

    /// Checks the photos on this page. It does not walk the folder or its subfolders.
    func rescanDisplayFolder() {
        let folder = displayFolder
        switch FolderPageRescan.decide(
            folder: folder,
            relPaths: rows.compactMap(\.relPath),
            counting: folderPageCounting
        ) {
        case .scan(let prefix, let paths):
            guard let generation = beginRescan(folder: prefix) else { return }
            Task { await runFolderRescan(generation: generation, folder: prefix, pagePaths: paths) }
        case .wait:
            return
        case .empty:
            guard !rescanBusy, !removalBusy, !dateBusy, !organizeBusy, !cleanBusy, !moveBusy, !mergeBusy else { return }
            notice = FolderPageRescan.emptyNotice
        case .outside:
            guard !rescanBusy, !removalBusy, !dateBusy, !organizeBusy, !cleanBusy, !moveBusy, !mergeBusy else { return }
            notice = FolderPageRescan.outsideNotice
        }
    }

    /// Walks the open folder and its subfolders. Delete ALL uses this so parked rows past the page are dropped.
    private func rescanFolderInFull() {
        let folder = displayFolder
        guard let generation = beginRescan(folder: folder) else { return }
        Task { await runFolderRescan(generation: generation, folder: folder) }
    }

    private func beginRescan(folder: String) -> Int? {
        guard !rescanBusy, !removalBusy, !dateBusy, !organizeBusy, !cleanBusy, !moveBusy, !mergeBusy else { return nil }
        organizeKeepsNotice = false
        rescanBusy = true
        rescanGeneration += 1
        notice = nil
        rescanMeter = TouchupMeter(title: "Rescanning \(folder)", done: 0, total: 0, fraction: nil)
        return rescanGeneration
    }

    /// Asks the folder tree to list these directories under their parents.
    private func refreshFolderTree(for directories: [String]) {
        var parents: [String] = []
        for directory in directories {
            let parent = (directory as NSString).deletingLastPathComponent
            guard !parent.isEmpty, parent != directory, !parents.contains(parent) else { continue }
            parents.append(parent)
        }
        guard !parents.isEmpty else { return }
        folderTreeParents = parents
        folderTreeRevision += 1
    }

    /// Walks each folder that gained or lost a file. The move notice stays when the walks finish.
    private func rescanMovedFolders(_ prefixes: [String], notice done: String) async {
        guard !prefixes.isEmpty else {
            notice = done
            return
        }
        guard !rescanBusy else {
            notice = done
            return
        }
        rescanBusy = true
        rescanGeneration += 1
        let generation = rescanGeneration
        var catalogued = true
        for folder in prefixes {
            guard generation == rescanGeneration else { return }
            rescanMeter = TouchupMeter(title: "Rescanning \(folder)", done: 0, total: 0, fraction: nil)
            let ok = await runFolderRescan(generation: generation, folder: folder, announce: false, reloadGrid: false)
            if !ok {
                catalogued = false
                break
            }
        }
        guard generation == rescanGeneration else { return }
        rescanMeter = nil
        rescanBusy = false
        // Organize may already be reading this folder. Its notice and page stay as they are.
        guard !organizeBusy, !organizeKeepsNotice else { return }
        let line = catalogued ? done : done + " The folder was not rescanned."
        notice = line
        WorkEngine.shared.record(title: "Rescan", message: line, failed: !catalogued)
        // A cursor refresh of the page on screen misses files the scan just added, and keeps a page that lost files.
        resetFolderPages()
        await reload(media: "photo")
        notice = line
    }

    private func runFolderRescan(generation: Int, folder: String, announce: Bool = true, reloadGrid: Bool = true, pagePaths: [String]? = nil) async -> Bool {
        let started: FolderScanCall
        let unsupported: String
        if let pagePaths {
            started = await client.startFolderPageRescan(prefix: folder, paths: pagePaths)
            unsupported = FolderPageRescan.helperNotice
        } else {
            started = await client.startFolderRescan(prefix: folder)
            unsupported = "This helper cannot rescan a folder yet."
        }
        switch started {
        case .unsupported:
            if announce {
                finishRescan(generation: generation, notice: unsupported)
            }
            return false
        case .busy:
            if announce {
                let line = await rescanAlreadyRunningNotice()
                finishRescan(generation: generation, notice: line)
            }
            return false
        case .offline:
            if announce {
                finishRescan(generation: generation, notice: "The folder was not rescanned.")
            }
            return false
        case .status(let status):
            if status.applied {
                return await completeAppliedRescan(status, generation: generation, folder: folder, announce: announce, reloadGrid: reloadGrid)
            }
            return await followFolderRescan(generation: generation, folder: folder, announce: announce, reloadGrid: reloadGrid)
        }
    }

    /// The page is already in the catalog. The status query can still show a library scan.
    private func completeAppliedRescan(_ status: FolderScanStatus, generation: Int, folder: String, announce: Bool, reloadGrid: Bool) async -> Bool {
        guard generation == rescanGeneration else { return false }
        if status.runState == "failed" {
            let line = status.error == "prefix" ? "That folder cannot be rescanned." : "The folder was not rescanned."
            if announce {
                finishRescan(generation: generation, notice: line)
            }
            return false
        }
        if reloadGrid, !organizeBusy, showsFolder(folder) {
            await reload(media: "photo")
        }
        if announce {
            finishRescan(generation: generation, notice: rescanFinishedNotice(added: status.added, removed: status.removed))
        }
        await drainActivities()
        return true
    }

    /// The helper runs one folder scan at a time. The notice names that scan.
    private func rescanAlreadyRunningNotice() async -> String {
        guard case .status(let status) = await client.folderRescanStatus() else {
            return "A folder rescan is already running."
        }
        let prefix = status.prefix.isEmpty ? "another folder" : status.prefix
        if status.total > 0 {
            return "A rescan of \(prefix) is already running. \(status.done) of \(status.total)."
        }
        return "A rescan of \(prefix) is already running."
    }

    private func followFolderRescan(generation: Int, folder: String, announce: Bool = true, reloadGrid: Bool = true) async -> Bool {
        var misses = 0
        var lastAdded = -1
        var lastRemoved = -1
        var lastReload = Date.distantPast
        while generation == rescanGeneration {
            switch await client.folderRescanStatus() {
            case .status(let status):
                misses = 0
                guard generation == rescanGeneration else { return false }
                applyRescanMeter(status, folder: folder)
                let changed = status.added != lastAdded || status.removed != lastRemoved
                if reloadGrid, !organizeBusy, changed, showsFolder(folder), Date().timeIntervalSince(lastReload) > 2 {
                    lastAdded = status.added
                    lastRemoved = status.removed
                    lastReload = Date()
                    await reload(media: "photo")
                }
                if status.runState == "running" {
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
                if reloadGrid, !organizeBusy, showsFolder(folder) {
                    await reload(media: "photo")
                }
                if status.runState == "failed" {
                    let line = status.error == "prefix" ? "That folder cannot be rescanned." : "The folder was not rescanned."
                    if announce {
                        finishRescan(generation: generation, notice: line)
                    }
                    return false
                }
                if announce {
                    finishRescan(generation: generation, notice: rescanFinishedNotice(added: status.added, removed: status.removed))
                }
                await drainActivities()
                return true
            case .unsupported:
                if announce {
                    finishRescan(generation: generation, notice: "This helper cannot rescan a folder yet.")
                }
                return false
            case .busy, .offline:
                misses += 1
                if misses >= 5 {
                    if announce {
                        finishRescan(generation: generation, notice: "The folder was not rescanned.")
                    }
                    return false
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        return false
    }

    private func applyRescanMeter(_ status: FolderScanStatus, folder: String) {
        let prefix = status.prefix.isEmpty ? folder : status.prefix
        let title = "Rescanning \(prefix)"
        if status.total > 0 {
            let fraction = min(1, max(0, Double(status.done) / Double(status.total)))
            rescanMeter = TouchupMeter(title: title, done: status.done, total: status.total, fraction: fraction)
        } else {
            rescanMeter = TouchupMeter(title: title, done: status.done, total: 0, fraction: nil)
        }
    }

    /// Writes queued catalog pages. A running library scan takes each page at its next file.
    /// A second caller leaves the pages for the drain that is already in progress.
    private func drainActivities(
        generation: Int? = nil,
        progress: ((Int, Int) -> Void)? = nil,
        quietResult: Bool = false,
        doneNote: String = "Recorded the move in the catalog."
    ) async {
        let token = generation ?? activityGeneration
        activityDrainDepth += 1
        if activityDrainDepth > 1 {
            activityDrainDepth -= 1
            return
        }
        defer { activityDrainDepth -= 1 }
        let root = libraryRoot
        let quiet = quietResult
        var attempted = false
        defer {
            let waiting = LibraryActivity.hasWork(root: root)
            if quiet || !attempted {
                endCatalog(message: nil, failed: false)
            } else if waiting {
                endCatalog(message: "The catalog will record this move when the rescan can write it.", failed: true)
            } else {
                endCatalog(message: doneNote, failed: false)
            }
        }
        let pages = await Task.detached(priority: .utility) {
            LibraryRelocation.prepare(root: root)
            return LibraryActivity.pageCount(root: root)
        }.value
        var step = 0
        var sinceFlush = 0
        while token == activityGeneration, !Task.isCancelled {
            guard let page = await Task.detached(priority: .utility, operation: {
                LibraryActivity.firstPage(root: root)
            }).value else {
                await Task.detached(priority: .utility) { LibraryActivity.flush(root: root) }.value
                return
            }
            step += 1
            showCatalog(step: step, pages: pages)
            progress?(step, pages)
            await Task.yield()
            attempted = true
            let call = await client.startFolderPageRescan(prefix: page.prefix, paths: page.paths)
            guard token == activityGeneration, !Task.isCancelled else {
                await Task.detached(priority: .utility) { LibraryActivity.flush(root: root) }.value
                return
            }
            guard case .status(let status) = call, status.applied, status.runState == "completed" else {
                await Task.detached(priority: .utility) { LibraryActivity.flush(root: root) }.value
                return
            }
            let recorded = page.paths
            await Task.detached(priority: .utility) {
                LibraryActivity.remove(paths: recorded, root: root)
            }.value
            sinceFlush += 1
            if sinceFlush >= 25 {
                sinceFlush = 0
                await Task.detached(priority: .utility) { LibraryActivity.flush(root: root) }.value
            }
        }
        await Task.detached(priority: .utility) { LibraryActivity.flush(root: root) }.value
    }

    private func finishRescan(generation: Int, notice: String) {
        guard generation == rescanGeneration else { return }
        rescanMeter = nil
        rescanBusy = false
        guard !organizeBusy, !organizeKeepsNotice else { return }
        self.notice = notice
        let failed = notice.contains("not rescanned") || notice.contains("cannot")
        WorkEngine.shared.record(title: "Rescan", message: notice, failed: failed)
    }

    func loadEvents() async {
        do {
            events = try await client.events()
            if let selectedEventUID, events.contains(where: { $0.uid == selectedEventUID }) == false {
                self.selectedEventUID = nil
            }
        } catch {
            events = []
        }
    }

    /// Loads the reorg lamp and the step line. A failed check keeps the last answer.
    func loadReorg() async {
        do {
            reorg = try await client.reorgStatus()
            reorgStatusFault = nil
            absorbReorgPoll()
            bumpReorgTick()
        } catch {
            let counting = reorg?.runState == "planning"
            if case .planning = reorgPending {
                reorgStatusFault = nil
            } else if counting {
                reorgStatusFault = nil
            } else if reorg != nil {
                reorgStatusFault = "No answer from the helper."
            }
            bumpReorgTick()
        }
    }

    /// Advances the counting line by 2 seconds while a plan is still open.
    private func bumpReorgTick() {
        let planning: Bool
        if case .planning = reorgPending {
            planning = true
        } else {
            planning = reorg?.runState == "planning"
        }
        if planning {
            reorgTick += 2
        } else {
            reorgTick = 0
        }
    }

    /// Typing a new folder drops the previous error. The status line says to plan.
    func reorgPrefixChanged(from old: String, to new: String) {
        guard old != new else { return }
        reorgNotice = nil
    }

    /// Opens the share at Photos and stores the chosen folder as the plan prefix.
    func chooseReorgFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Folder"
        panel.message = "Choose a folder inside Photos."
        let photos = libraryRoot.appendingPathComponent("Photos", isDirectory: true)
        if FileManager.default.fileExists(atPath: photos.path) {
            panel.directoryURL = photos
        } else {
            panel.directoryURL = libraryRoot
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let prefix = ReorgFolder.prefix(selected: url, libraryRoot: libraryRoot) else {
            reorgNotice = ReorgCopy.outsidePhotos
            return
        }
        reorgPrefix = prefix
        reorgNotice = nil
    }

    /// Opens the share at the current folder and shows that folder in the grid.
    /// Photos and Videos share `displayFolder`.
    func chooseDisplayFolder(media: String = "photo") {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Display Folder"
        panel.message = "Choose a folder inside Photos to display."
        let current = libraryRoot.appending(path: displayFolder)
        let photos = libraryRoot.appendingPathComponent("Photos", isDirectory: true)
        if FileManager.default.fileExists(atPath: current.path) {
            panel.directoryURL = current
        } else if FileManager.default.fileExists(atPath: photos.path) {
            panel.directoryURL = photos
        } else {
            panel.directoryURL = libraryRoot
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let prefix = DisplayFolder.prefix(selected: url, libraryRoot: libraryRoot) else {
            notice = DisplayFolder.outsidePhotos
            return
        }
        displayFolder = prefix
        notice = nil
        let shown = (media == "photo" || media == "video") ? media : "photo"
        Task { await reload(media: shown) }
    }

    /// Dry-run for the typed prefix. Nothing is copied.
    func planReorg() async {
        guard !isMirror else { return }
        let prefix = ReorgActivity.folder(reorgPrefix)
        if reorgPrefix != prefix {
            reorgPrefix = prefix
        }
        reorgPending = .planning(prefix)
        reorgNotice = nil
        do {
            let reply = try await client.reorgPlan(prefix: prefix)
            if let code = reply.error {
                reorgPending = nil
                reorgNotice = ReorgCopy.planFailure(code)
                await loadReorg()
                return
            }
            guard reply.plan != nil else {
                reorgPending = nil
                reorgNotice = ReorgCopy.planFailure(nil)
                return
            }
            reorgNotice = nil
            await loadReorg()
            if case .planning(let sent) = reorgPending, reorg?.phase == sent, reorg?.runState == "plan_ready" {
                reorgPending = nil
            } else if reorg?.runState != "planning" {
                reorgPending = nil
            }
        } catch let error as URLError where error.code == .timedOut {
            await loadReorg()
        } catch let error as HelperError {
            reorgPending = nil
            reorgNotice = ReorgCopy.unreachable(error, action: "the plan")
        } catch {
            reorgPending = nil
            reorgNotice = ReorgCopy.unreachable(.offline, action: "the plan")
        }
    }

    /// One Start for the planned prefix. A changed folder is not sent.
    func startReorg() async {
        guard !isMirror else { return }
        if case .planning = reorgPending {
            reorgNotice = reorg?.runState == "planning" ? ReorgCopy.startWhilePlanning : ReorgCopy.startWhilePlanOpen
            return
        }
        let typed = ReorgActivity.folder(reorgPrefix)
        let saved = reorg.flatMap { ReorgActivity.savedFolder($0.phase) }
        if saved != typed {
            reorgNotice = ReorgCopy.startNeedsPlan(typed: typed, saved: saved)
            return
        }
        reorgPending = .starting
        reorgNotice = nil
        do {
            let reply = try await client.reorgStart()
            applyReorg(reply, idle: "Start was not confirmed. The helper sent no status.")
        } catch let error as URLError where error.code == .timedOut {
            reorgNotice = ReorgCopy.startTimedOut
            await loadReorg()
        } catch let error as HelperError {
            reorgPending = nil
            reorgNotice = ReorgCopy.unreachable(error, action: "Start")
        } catch {
            reorgPending = nil
            reorgNotice = ReorgCopy.unreachable(.offline, action: "Start")
        }
    }

    func pauseReorg() async {
        reorgPending = .pausing
        reorgNotice = nil
        do {
            let reply = try await client.reorgPause()
            applyReorg(reply, idle: "Pause was not confirmed. The helper sent no status.")
        } catch let error as URLError where error.code == .timedOut {
            reorgNotice = "The Mac stopped waiting after 10 seconds. Pause may still be set. This panel checks every 2 seconds."
            await loadReorg()
        } catch let error as HelperError {
            reorgPending = nil
            reorgNotice = ReorgCopy.unreachable(error, action: "Pause")
        } catch {
            reorgPending = nil
            reorgNotice = ReorgCopy.unreachable(.offline, action: "Pause")
        }
    }

    func resumeReorg() async {
        reorgPending = .resuming
        reorgNotice = nil
        do {
            let reply = try await client.reorgResume()
            applyReorg(reply, idle: "Resume was not confirmed. The helper sent no status.")
        } catch let error as URLError where error.code == .timedOut {
            reorgNotice = "The Mac stopped waiting after 10 seconds. Resume may still be reaching the helper. This panel checks every 2 seconds."
            await loadReorg()
        } catch let error as HelperError {
            reorgPending = nil
            reorgNotice = ReorgCopy.unreachable(error, action: "Resume")
        } catch {
            reorgPending = nil
            reorgNotice = ReorgCopy.unreachable(.offline, action: "Resume")
        }
    }

    private func applyReorg(_ reply: ReorgCall, idle: String) {
        if let code = reply.error {
            reorgPending = nil
            reorgNotice = ReorgCopy.actionFailure(code, fallback: idle)
            return
        }
        if let status = reply.status {
            reorg = status
            reorgStatusFault = nil
            reorgNotice = nil
            absorbReorgPoll()
            return
        }
        reorgPending = nil
        reorgNotice = idle
    }

    /// Drops a local "in process" flag once the helper status shows that step.
    private func absorbReorgPoll() {
        guard let reorg else { return }
        switch reorgPending {
        case .planning(let prefix):
            if reorg.runState == "planning" {
                if reorgNotice == ReorgCopy.planTimedOut { reorgNotice = nil }
            } else if reorg.runState == "plan_ready", reorg.phase == prefix {
                reorgPending = nil
                if reorgNotice == ReorgCopy.planTimedOut { reorgNotice = nil }
            } else if reorg.runState == "idle" {
                reorgPending = nil
                if reorgNotice == ReorgCopy.planTimedOut {
                    reorgNotice = ReorgCopy.planReturnedIdle
                }
            } else {
                reorgPending = nil
            }
        case .starting:
            if reorg.runState == "running" || reorg.runState == "completed" || reorg.runState == "blocked"
                || reorg.runState == "paused" || reorg.runState == "pause_requested" || reorg.runState == "recovering" {
                reorgPending = nil
            }
        case .pausing:
            if reorg.pauseRequested || reorg.runState == "paused" || reorg.runState == "pause_requested" {
                reorgPending = nil
            }
        case .resuming:
            if reorg.runState == "running" || reorg.runState == "completed" || reorg.runState == "blocked" {
                reorgPending = nil
            }
        case nil:
            break
        }
    }

    /// Loads the trim lamp. Opening the panel does not plan or copy.
    func loadTrim() async {
        do {
            trim = try await client.trimStatus()
        } catch {
            trim = nil
        }
    }

    /// Start plans eligible groups and copies. A busy reorg is left untouched.
    func startTrim() async {
        guard !isMirror else { return }
        do {
            let reply = try await client.trimStart()
            applyTrim(reply, idle: "Trim did not start.")
        } catch {
            trimNotice = "Trim did not start."
        }
    }

    func pauseTrim() async {
        guard !isMirror else { return }
        do {
            let reply = try await client.trimPause()
            applyTrim(reply, idle: "Trim did not pause.")
        } catch {
            trimNotice = "Trim did not pause."
        }
    }

    func continueTrim() async {
        guard !isMirror else { return }
        do {
            let reply = try await client.trimContinue()
            applyTrim(reply, idle: "Trim did not continue.")
        } catch {
            trimNotice = "Trim did not continue."
        }
    }

    private func applyTrim(_ reply: TrimCall, idle: String) {
        if reply.error == "busy" {
            trimNotice = "Trim waits until Reorganize is idle."
            return
        }
        if let status = reply.status {
            trim = status
            trimNotice = nil
            return
        }
        trimNotice = idle
    }

    /// Lists the duplicates store. The Photos grid rows stay as they are.
    func loadDuplicates(notice: String? = nil) async {
        do {
            let page = try await client.duplicates()
            duplicateGroups = page.groups
            if let notice {
                duplicateNotice = notice
            }
            await loadDuplicateThumbnails()
        } catch {
            duplicateGroups = []
        }
    }

    /// Reads the startup buffer. The call does not start a scan.
    func refreshHelperPass() async {
        switch await client.duplicateScanStatus() {
        case .status(let status):
            helperPass = status
        case .unsupported:
            helperPass = nil
        case .busy, .offline:
            break
        }
    }

    func clearHelperPass() {
        helperPass = nil
    }

    /// Asks the helper to preview this folder before it continues through the library.
    func showFocus(_ prefix: String? = nil) async {
        await client.setFocus(prefix: prefix ?? displayFolder)
    }

    func clearFocus() async {
        await client.setFocus(prefix: "")
    }

    /// Reads the helper's scan line. Opening the panel does not start a scan.
    func refreshScan() async {
        switch await client.duplicateScanStatus() {
        case .status(let status):
            await adoptScan(status)
        case .unsupported, .busy, .offline:
            break
        }
    }

    /// Compares the library again, then lists the groups that comparison recorded.
    /// A helper without the scan route still lists whatever its startup pass stored.
    func findDuplicates() async {
        guard !isMirror else {
            duplicateNotice = "The mirror does not change the library."
            return
        }
        await loadTrim()
        switch await client.startDuplicateScan() {
        case .unsupported:
            await listFoundGroups()
            if duplicateGroups.isEmpty {
                duplicateNotice = DuplicateCopy.scanNeedsHelper
            }
        case .busy:
            duplicateNotice = DuplicateCopy.scanBusy
        case .offline:
            duplicateNotice = DuplicateCopy.findUnreachable
        case .status(let status):
            if status.runState == "running" {
                scan = status
                await watchScan()
            } else if status.runState == "completed" {
                scan = status
                await listFoundGroups()
            } else if status.runState == "failed" {
                scan = status
                duplicateNotice = DuplicateCopy.scanStopped(status)
            } else {
                scan = status
            }
        }
    }

    func watchScan() async {
        while scan?.runState == "running" {
            switch await client.duplicateScanStatus() {
            case .status(let status):
                await adoptScan(status)
            case .unsupported, .busy, .offline:
                duplicateNotice = DuplicateCopy.findUnreachable
                return
            }
            if scan?.runState == "running" {
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func adoptScan(_ status: DuplicateScan) async {
        let wasRunning = scan?.runState == "running"
        scan = status
        if wasRunning && status.runState == "completed" {
            await listFoundGroups()
        } else if status.runState == "failed" {
            duplicateNotice = DuplicateCopy.scanStopped(status)
        } else if wasRunning && status.runState != "running" {
            duplicateNotice = "The scan ended before it finished."
        }
    }

    /// Lists matching groups, including copies that are still in their folders.
    /// The running helper ignores found=1 and returns the store, so an empty list uses the trim counts.
    private func listFoundGroups() async {
        do {
            let page = try await client.duplicates(found: true)
            duplicateGroups = page.groups
            await loadDuplicateThumbnails()
            if let recorded = scan?.groups, scan?.runState == "completed", recorded > page.groups.count {
                duplicateNotice = "Found \(DuplicateCopy.count(recorded)) matching groups. This list shows the first \(page.groups.count)."
            } else {
                duplicateNotice = DuplicateCopy.findResult(
                    groups: page.groups.count,
                    eligible: trim?.eligible,
                    waiting: trim?.waiting
                )
            }
        } catch {
            duplicateNotice = DuplicateCopy.findUnreachable
        }
    }

    /// Files already parked, purged, or in the duplicates store stay where they are.
    func parkedInLibrary(_ asset: LibraryAsset) -> Bool {
        if asset.placement == "removed" || asset.placement == "purged" || asset.placement == "duplicates" {
            return true
        }
        let path = asset.relPath ?? ""
        return path == "Photos/_Removed" || path.hasPrefix("Photos/_Removed/")
            || path == "Photos/_Duplicates" || path.hasPrefix("Photos/_Duplicates/")
    }

    /// The right-clicked cell is removed alone. A click inside the selection removes every selected row that can move.
    func libraryRemovalTargets(clicked: LibraryAsset) -> [LibraryAsset] {
        let chosen: [LibraryAsset]
        if selectedUIDs.contains(clicked.uid) {
            chosen = listedAssets.filter { selectedUIDs.contains($0.uid) }
        } else {
            chosen = [clicked]
        }
        return chosen.filter { !parkedInLibrary($0) }
    }

    /// Journal-moves each file into Photos/_Removed, one at a time. A failure leaves that file in place.
    /// One file that is still copying does not cancel the rest of the selection.
    func removeFromLibrary(_ assets: [LibraryAsset]) async {
        guard !assets.isEmpty, !removalBusy, !dateBusy, !organizeBusy, !cleanBusy, !rescanBusy, !moveBusy, !mergeBusy else { return }
        removalBusy = true
        let removalWork = WorkEngine.shared.begin(
            title: "Remove from library",
            detail: "Removing the selected files.",
            lane: .catalog,
            priority: .user
        )
        defer {
            removalBusy = false
            WorkEngine.shared.finish(removalWork, message: notice ?? "Remove from library finished.")
        }
        var moved = 0
        var stayed = 0
        var mirrorParked = 0
        var stayName = ""
        var stayReason: RemovalStayReason?
        var mirrorName = ""
        var mirrorReason: RemovalStayReason?
        let total = assets.count
        for (index, asset) in assets.enumerated() {
            let name = filename(for: asset)
            notice = RemovalCopy.progress(index: index + 1, total: total, name: name)
            WorkEngine.shared.update(
                removalWork,
                title: "Remove from library",
                detail: notice ?? "",
                done: index,
                total: total,
                fraction: total == 0 ? nil : Double(index) / Double(total)
            )
            await Task.yield()
            var copying = false
            do {
                let catalogUID: String
                if let relative = FolderRemoval.relativePath(uid: asset.uid) {
                    guard let found = try await client.asset(atRelativePath: relative, media: FolderRemoval.media(uid: asset.uid)),
                          MirrorCopy.safeUID(found.uid) else {
                        stayed += 1
                        if stayReason == nil {
                            stayName = name
                            stayReason = .missing
                        }
                        continue
                    }
                    catalogUID = found.uid
                } else {
                    catalogUID = asset.uid
                }
                copying = true
                let reply = try await client.removeFromLibrary(uid: catalogUID)
                if let token = reply.error {
                    stayed += 1
                    if stayReason == nil {
                        stayName = name
                        stayReason = RemovalCopy.reason(token: token)
                    }
                } else {
                    moved += 1
                    if !isMirror, let rel = asset.relPath {
                        notice = RemovalCopy.mirrorProgress(name: name)
                        await Task.yield()
                        switch await parkMirrorCopy(of: rel) {
                        case .parked:
                            mirrorParked += 1
                        case .stayed(let reason):
                            if mirrorReason == nil {
                                mirrorName = name
                                mirrorReason = reason
                            }
                        case .none:
                            break
                        }
                    }
                }
            } catch is CancellationError {
                stayed += total - moved - stayed
                if stayReason == nil {
                    stayName = name
                    stayReason = .unreachable
                }
                break
            } catch let url as URLError where url.code == .cancelled {
                stayed += total - moved - stayed
                if stayReason == nil {
                    stayName = name
                    stayReason = .unreachable
                }
                break
            } catch {
                stayed += 1
                if stayReason == nil {
                    stayName = name
                    stayReason = RemovalCopy.reason(from: error, copying: copying)
                }
            }
        }
        notice = RemovalCopy.finished(
            moved: moved,
            stayed: stayed,
            mirrorParked: mirrorParked,
            name: stayName,
            reason: stayReason,
            mirrorName: mirrorName,
            mirrorReason: mirrorReason
        )
        await reload(media: "photo")
    }

    /// Journal-moves one active file into the store. The bytes are not unlinked in place.
    func moveToDuplicates(_ asset: LibraryAsset) async {
        guard !isMirror else { return }
        do {
            let reply = try await client.moveToDuplicates(uid: asset.uid)
            if reply.error != nil {
                notice = "The file stayed in the library."
                return
            }
            notice = nil
            await reload()
        } catch {
            notice = "The file stayed in the library."
        }
    }

    func restoreDuplicate(_ asset: LibraryAsset) async {
        guard !isMirror else { return }
        do {
            let reply = try await client.restoreAsset(uid: asset.uid)
            if reply.error != nil {
                duplicateNotice = "The file was not restored."
                return
            }
            await loadDuplicates()
            duplicateNotice = "Restored and pinned."
        } catch {
            duplicateNotice = "The file was not restored."
        }
    }

    func setPin(_ asset: LibraryAsset, pinned: Bool) async {
        guard !isMirror else { return }
        do {
            let reply = try await client.pinAsset(uid: asset.uid, pinned: pinned)
            if reply.error != nil {
                duplicateNotice = "The pin was not saved."
                return
            }
            await loadDuplicates()
            duplicateNotice = nil
        } catch {
            duplicateNotice = "The pin was not saved."
        }
    }

    /// Unlinks one store file after the dialog named `filename`.
    func purgeDuplicate(_ asset: LibraryAsset, filename: String) async {
        guard !isMirror else { return }
        do {
            let reply = try await client.purgeAsset(uid: asset.uid, confirmFilename: filename)
            if reply.error != nil {
                duplicateNotice = "The file was not deleted."
                return
            }
            await loadDuplicates()
            duplicateNotice = nil
        } catch {
            duplicateNotice = "The file was not deleted."
        }
    }

    /// Deletes every file in the store only when `confirm` is exactly DELETE.
    func purgeAllDuplicates(confirm: String) async {
        guard !isMirror else { return }
        guard confirm == "DELETE" else {
            duplicateNotice = "Type DELETE to delete every duplicate."
            return
        }
        do {
            let reply = try await client.purgeAllDuplicates(confirm: confirm)
            if reply.error != nil {
                duplicateNotice = "The duplicates were not deleted."
                return
            }
            await loadDuplicates()
            duplicateNotice = nil
        } catch {
            duplicateNotice = "The duplicates were not deleted."
        }
    }

    /// The Delete key does not restore, pin, or purge.
    func deleteKey() {}

    /// Stores the typed name with `name_source` user. The photos stay where they are.
    func renameEvent(uid: String, name: String) async {
        guard !isMirror else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try await client.renameEvent(uid: uid, name: trimmed)
            if let index = events.firstIndex(where: { $0.uid == uid }) {
                events[index] = updated
            } else {
                events.append(updated)
            }
        } catch {
            notice = "The name was not saved."
        }
    }

    /// Stays asleep while this page's previews are done. Wakes when the page changes.
    func waitForAnotherFolderPage() async {
        let page = folderPage
        while !Task.isCancelled && folderPage == page && !awaitsPreviews {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// How many photographs are reduced at once. Each reduction runs off the main thread.
    private static let previewWorkers = 4

    /// Stores a preview for each openable picture in the open folder that does not already have one.
    /// A photo with a stored thumbnail is left as it is. Videos and PDF files are left out.
    /// A name filter is refused. The sensor converter is not run.
    func buildMissingFolderPreviews() async {
        guard !folderPreviewBuildBusy else { return }
        if !nameFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            folderPreviewBuildNote = FolderPreviewBuild.filterNote
            return
        }
        let key = folderListKey
        previewBuildKey = key
        folderPreviewBuildBusy = true
        defer {
            if previewBuildKey == key {
                folderPreviewBuildBusy = false
                previewBuildKey = nil
            }
        }
        if folderPageCounting {
            folderPreviewBuildNote = FolderPreviewBuild.reading
        }
        while folderPageCounting {
            if folderListKey != key || previewBuildKey != key { 
                folderPreviewBuildNote = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        if folderListKey != key || previewBuildKey != key {
            folderPreviewBuildNote = nil
            return
        }
        let stills = stillPages.flatMap { $0 }.filter { wantsPreview($0) }
        let missing = stills.filter { lacksStoredPreview($0) }
        if missing.isEmpty {
            folderPreviewBuildNote = FolderPreviewBuild.finished(photos: stills.count, built: 0, missed: 0)
            return
        }
        folderPreviewBuildNote = FolderPreviewBuild.progress(done: 0, total: missing.count)
        var built = 0
        var missed = 0
        for (index, asset) in missing.enumerated() {
            if folderListKey != key || previewBuildKey != key {
                folderPreviewBuildNote = nil
                return
            }
            if await storeBuiltPreview(asset) {
                built += 1
            } else {
                missed += 1
            }
            if folderListKey != key || previewBuildKey != key {
                folderPreviewBuildNote = nil
                return
            }
            folderPreviewBuildNote = FolderPreviewBuild.progress(done: index + 1, total: missing.count)
            await Task.yield()
        }
        if folderListKey != key || previewBuildKey != key {
            folderPreviewBuildNote = nil
            return
        }
        folderPreviewBuildNote = FolderPreviewBuild.finished(photos: stills.count, built: built, missed: missed)
    }

    private func lacksStoredPreview(_ asset: LibraryAsset) -> Bool {
        guard wantsPreview(asset) else { return false }
        if asset.thumbRel != nil { return false }
        if editedJPEG[asset.uid] != nil { return false }
        if cells[asset.uid]?.imageData != nil { return false }
        return true
    }

    /// ImageIO facts when the file can be reduced. An X3F uses its embedded preview.
    /// The picture is shown before the catalog store returns.
    private func storeBuiltPreview(_ asset: LibraryAsset) async -> Bool {
        guard asset.thumbRel == nil, let url = fileURL(for: asset) else { return false }
        let body: Data? = await Task.detached(priority: .userInitiated) {
            FolderPreviewFacts.body(for: url)
        }.value
        guard let body else { return false }
        if let jpeg = Self.jpegInFacts(body) {
            showBuiltPreview(asset, jpeg: jpeg)
        }
        await storeBuiltPreviewFacts(asset, facts: body, fetchThumbnail: true)
        if cells[asset.uid]?.imageData != nil { return true }
        for page in stillPages {
            if let stored = page.first(where: { $0.uid == asset.uid }) {
                return stored.thumbRel != nil
            }
        }
        return rows.first { $0.uid == asset.uid }?.thumbRel != nil
    }

    /// Reduces the first visible still that has no preview yet. Only this page is scanned.
    /// The picture is shown as soon as it is reduced. The catalog store follows.
    func previewVisibleOne() async -> Bool {
        guard let asset = nextVisiblePreview() else { return false }
        await previewAsset(asset)
        return true
    }

    /// Reduces up to four visible stills together. The page on screen is the whole scan.
    /// Each picture is shown before its catalog store finishes, so the next four are not held up.
    func previewVisibleBatch() async -> Int {
        await previewBatch()
    }

    /// Other pages are not scanned. A page is scanned when it is the one on screen.
    func previewNextFolderStill() async -> Bool {
        false
    }

    /// Other pages are not scanned.
    func previewOffscreenBatch() async -> Int {
        0
    }

    private func previewBatch() async -> Int {
        let key = folderListKey
        var picked: [LibraryAsset] = []
        while picked.count < Self.previewWorkers {
            guard let asset = nextVisiblePreview() else { break }
            previewTried.insert(asset.uid)
            picked.append(asset)
        }
        guard !picked.isEmpty else { return 0 }
        let jobs: [(LibraryAsset, URL)] = picked.compactMap { asset in
            guard let url = fileURL(for: asset) else { return nil }
            return (asset, url)
        }
        var shown = 0
        await withTaskGroup(of: (LibraryAsset, ReducedPreview)?.self) { group in
            for job in jobs {
                let asset = job.0
                let url = job.1
                group.addTask {
                    let reduced = await Task.detached(priority: .userInitiated) {
                        Self.reducedPreview(for: url)
                    }.value
                    guard let reduced else { return nil }
                    return (asset, ReducedPreview(facts: reduced.facts, jpeg: reduced.jpeg))
                }
            }
            for await item in group {
                guard self.folderListKey == key, !Task.isCancelled else { continue }
                guard let item else { continue }
                self.showBuiltPreview(item.0, jpeg: item.1.jpeg)
                self.enqueuePreviewStore(asset: item.0, facts: item.1.facts)
                shown += 1
            }
        }
        if folderListKey != key || Task.isCancelled {
            for asset in picked {
                previewTried.remove(asset.uid)
            }
            return 0
        }
        // A miss stays eligible. The next pass tries it again. A file with no URL does not.
        for asset in picked where cells[asset.uid]?.imageData == nil && fileURL(for: asset) != nil {
            previewTried.remove(asset.uid)
        }
        return shown
    }

    private struct ReducedPreview: Sendable {
        var facts: Data
        var jpeg: Data
    }

    private nonisolated static func reducedPreview(for url: URL) -> (facts: Data, jpeg: Data)? {
        guard let facts = try? MacCheckpoint.payloads(for: url).facts,
              let jpeg = jpegInFacts(facts) else { return nil }
        return (facts, jpeg)
    }

    private nonisolated static func jpegInFacts(_ facts: Data) -> Data? {
        struct Body: Decodable {
            var thumbnail: String?
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: facts),
              let encoded = body.thumbnail,
              let jpeg = Data(base64Encoded: encoded),
              !jpeg.isEmpty,
              jpeg.count <= 2_000_000 else { return nil }
        return jpeg
    }

    private func showBuiltPreview(_ asset: LibraryAsset, jpeg: Data) {
        guard !jpeg.isEmpty else { return }
        cells[asset.uid] = LibraryGridCell(
            imageData: jpeg,
            thumbnailURL: nil,
            badge: nil,
            placeholder: false
        )
    }

    /// Stores a preview the page is already showing. A busy catalog does not clear that picture.
    private func enqueuePreviewStore(asset: LibraryAsset, facts: Data) {
        previewStoreQueue.append(PreviewStoreJob(asset: asset, facts: facts))
        startPreviewStorePump()
    }

    private func startPreviewStorePump() {
        guard previewStorePump == nil else { return }
        let generation = previewStoreGeneration
        previewStorePump = Task { await self.pumpPreviewStores(generation: generation) }
    }

    private func pumpPreviewStores(generation: Int) async {
        while generation == previewStoreGeneration && !previewStoreQueue.isEmpty {
            var batch: [PreviewStoreJob] = []
            while batch.count < 2, !previewStoreQueue.isEmpty {
                batch.append(previewStoreQueue.removeFirst())
            }
            await withTaskGroup(of: Void.self) { group in
                for job in batch {
                    group.addTask {
                        await self.storeBuiltPreviewFacts(job.asset, facts: job.facts, fetchThumbnail: false)
                    }
                }
            }
        }
        if generation == previewStoreGeneration {
            previewStorePump = nil
            if !previewStoreQueue.isEmpty {
                startPreviewStorePump()
            }
        }
    }

    private func storeBuiltPreviewFacts(_ asset: LibraryAsset, facts: Data, fetchThumbnail: Bool) async {
        guard MirrorCopy.safeUID(asset.uid) else { return }
        let generation = previewStoreGeneration
        let helper = client
        let status: Int
        do {
            status = try await helper.putFacts(uid: asset.uid, body: facts)
        } catch {
            return
        }
        guard status == 200, generation == previewStoreGeneration else { return }
        var updated = asset
        let prefix = String(asset.uid.prefix(2))
        updated.thumbRel = ".zimage/cache/thumbs/\(prefix)/\(asset.uid).jpg"
        if updated.phase == "discovered" || updated.phase == nil {
            updated.phase = "thumbed"
        }
        replace(updated)
        if fetchThumbnail {
            await storePreview(for: updated)
        }
    }

    /// The first still on this page that still needs a preview, stopping at 2,000 photos.
    private func nextVisiblePreview() -> LibraryAsset? {
        var seen = 0
        for asset in rows where wantsPreview(asset) {
            if seen >= FolderScanLimit.cap { return nil }
            seen += 1
            if needsVisiblePreview(asset) { return asset }
        }
        return nil
    }

    private func previewAsset(_ asset: LibraryAsset) async {
        previewTried.insert(asset.uid)
        guard let url = fileURL(for: asset) else { return }
        let reduced = await Task.detached(priority: .userInitiated) {
            Self.reducedPreview(for: url)
        }.value
        guard let reduced else { return }
        showBuiltPreview(asset, jpeg: reduced.jpeg)
        await storeBuiltPreviewFacts(asset, facts: reduced.facts, fetchThumbnail: true)
    }

    private func needsVisiblePreview(_ asset: LibraryAsset) -> Bool {
        if previewTried.contains(asset.uid) { return false }
        if cells[asset.uid]?.imageData != nil { return false }
        return wantsPreview(asset) && asset.thumbRel == nil && (asset.decodeSupport == nil || asset.decodeSupport == "unknown")
    }

    /// Scores one `needs_mac` still. A 404 is ignored. Each uid is tried once this session.
    func checkpointOne() async -> Bool {
        guard let asset = rows.first(where: needsCheckpoint) else { return false }
        checkpointed.insert(asset.uid)
        guard let url = fileURL(for: asset) else { return true }
        let payloads: (facts: Data, detail: Data)
        do {
            payloads = try await Task.detached {
                try MacCheckpoint.payloads(for: url)
            }.value
        } catch {
            return true
        }
        do {
            let factsStatus = try await client.putFacts(uid: asset.uid, body: payloads.facts)
            if factsStatus == 404 { return true }
            _ = try await client.putDetail(uid: asset.uid, body: payloads.detail)
        } catch {
            return true
        }
        return true
    }

    private func needsCheckpoint(_ asset: LibraryAsset) -> Bool {
        if checkpointed.contains(asset.uid) { return false }
        guard isStill(asset) else { return false }
        if asset.detailSource == "needs_mac" { return true }
        return asset.decodeSupport == "needs_mac" && asset.detailScore == nil
    }

    private func replace(_ asset: LibraryAsset) {
        if let index = rows.firstIndex(where: { $0.uid == asset.uid }) {
            rows[index] = asset
        }
        if let index = reviewRows.firstIndex(where: { $0.uid == asset.uid }) {
            reviewRows[index] = asset
        }
        for page in stillPages.indices {
            if let index = stillPages[page].firstIndex(where: { $0.uid == asset.uid }) {
                stillPages[page][index] = asset
            }
        }
        if let index = folderVideos.firstIndex(where: { $0.uid == asset.uid }) {
            folderVideos[index] = asset
        }
    }

    /// Scales the cell. The helper thumbnail URL stays the same.
    func setPreviewPoints(_ points: Double) {
        previewPoints = PreviewSize.clamped(points)
    }

    func displayImageData(uid: String) -> Data? {
        editedJPEG[uid] ?? cells[uid]?.imageData
    }

    func selectRow(_ uid: String, shift: Bool, extend: Bool = false, order: [String]) {
        let choice = GridSelection.choose(
            order: order,
            anchor: selectionAnchorUID,
            clicked: uid,
            shift: shift,
            extend: extend,
            existing: selectedUIDs
        )
        selectionOrder = SelectionOrder.update(
            previous: selectionOrder,
            gridOrder: order,
            anchor: selectionAnchorUID,
            clicked: uid,
            shift: shift,
            extend: extend,
            keys: choice.keys
        )
        selectedUIDs = choice.keys
        selectionAnchorUID = choice.anchor
        selectedUID = choice.primary
    }

    /// Selected stills in click order. A row chosen without a click follows the page.
    func mergeTargets() -> [LibraryAsset] {
        let pool = rows.filter { isStill($0) && selectedUIDs.contains($0.uid) && fileURL(for: $0) != nil }
        var ordered: [LibraryAsset] = []
        for uid in selectionOrder {
            if let asset = pool.first(where: { $0.uid == uid }) {
                ordered.append(asset)
            }
        }
        for asset in pool where !ordered.contains(where: { $0.uid == asset.uid }) {
            ordered.append(asset)
        }
        return ordered
    }

    func mergeFolderPair() -> (first: String, second: String)? {
        let assets = mergeTargets()
        guard assets.count == 2 else { return nil }
        return (filename(for: assets[0]), filename(for: assets[1]))
    }

    /// The two selected stills, in click order, when they can be previewed.
    func mergePair() -> MergePairLookup {
        guard !mergeBusy, !moveBusy, !dateBusy, !organizeBusy, !removalBusy, !cleanBusy, !rescanBusy else {
            return .refused("An export is already running.")
        }
        let assets = mergeTargets()
        guard assets.count == 2 else { return .refused("Select two photos.") }
        guard let firstRel = assets[0].relPath, let secondRel = assets[1].relPath,
              let firstURL = fileURL(for: assets[0]), let secondURL = fileURL(for: assets[1]) else {
            return .refused("The photos could not be read.")
        }
        let parent = (firstRel as NSString).deletingLastPathComponent
        guard parent == (secondRel as NSString).deletingLastPathComponent else {
            return .refused("Select two photos in the same folder.")
        }
        let firstPath = firstURL.standardizedFileURL.resolvingSymlinksInPath()
        let secondPath = secondURL.standardizedFileURL.resolvingSymlinksInPath()
        guard firstPath != secondPath else { return .refused("Select two different photos.") }
        let folder = parent.isEmpty ? displayFolder : parent
        return .ready(
            first: firstURL,
            second: secondURL,
            directory: firstURL.deletingLastPathComponent(),
            folder: folder
        )
    }

    /// Holds the other folder actions while the TIFF is written.
    func claimMergeWrite(notice line: String = "Merging the two photos.") -> Bool {
        guard !isMirror else { return false }
        guard !mergeBusy, !moveBusy, !dateBusy, !organizeBusy, !removalBusy, !cleanBusy, !rescanBusy else {
            notice = "An export is already running."
            return false
        }
        mergeBusy = true
        notice = line
        return true
    }

    /// The selected stills when they can be stacked. Counts other than 2, 3, 5, and 7 are refused.
    func hdrSelection() -> HDRLookup {
        guard !isMirror else { return .refused("Merge is not available on the mirror.") }
        guard !mergeBusy, !moveBusy, !dateBusy, !organizeBusy, !removalBusy, !cleanBusy, !rescanBusy else {
            return .refused("An export is already running.")
        }
        let assets = mergeTargets()
        if let reason = HDRMerge.refusal(count: assets.count) {
            return .refused(reason)
        }
        var files: [URL] = []
        var folder: String?
        for asset in assets {
            guard let relative = asset.relPath, let url = fileURL(for: asset) else {
                return .refused("The photos could not be read.")
            }
            let parent = (relative as NSString).deletingLastPathComponent
            if let folder, folder != parent {
                return .refused("Select photos in the same folder.")
            }
            folder = parent
            files.append(url)
        }
        let paths = Set(files.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        guard paths.count == files.count, let first = files.first else {
            return .refused("Select different photos.")
        }
        let name = folder.flatMap { $0.isEmpty ? nil : $0 } ?? displayFolder
        return .ready(files: files, directory: first.deletingLastPathComponent(), folder: name)
    }

    /// The selected stills when they can be stitched. Fewer than 2, or more than 12, is refused.
    func panoramaSelection() -> HDRLookup {
        guard !isMirror else { return .refused("Merge is not available on the mirror.") }
        guard !mergeBusy, !moveBusy, !dateBusy, !organizeBusy, !removalBusy, !cleanBusy, !rescanBusy else {
            return .refused("An export is already running.")
        }
        let assets = mergeTargets()
        if let reason = PanoramaMerge.refusal(count: assets.count) {
            return .refused(reason)
        }
        var files: [URL] = []
        var folder: String?
        for asset in assets {
            guard let relative = asset.relPath, let url = fileURL(for: asset) else {
                return .refused("The photos could not be read.")
            }
            let parent = (relative as NSString).deletingLastPathComponent
            if let folder, folder != parent {
                return .refused("Select photos in the same folder.")
            }
            folder = parent
            files.append(url)
        }
        let paths = Set(files.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        guard paths.count == files.count, let first = files.first else {
            return .refused("Select different photos.")
        }
        let name = folder.flatMap { $0.isEmpty ? nil : $0 } ?? displayFolder
        return .ready(files: files, directory: first.deletingLastPathComponent(), folder: name)
    }

    /// Writes the panorama TIFF, then records that one new file the way a join does.
    func mergePanorama(files: [URL], directory: URL, folder: String) {
        guard claimMergeWrite(notice: "Merging the panorama.") else { return }
        panoramaMeter = TouchupMeter(title: "Panorama", done: 0, total: 0, fraction: nil)
        Task {
            let result = await Task.detached {
                PanoramaMerge.perform(files: files, directory: directory)
            }.value
            await self.finishPanoramaWrite(result, folder: folder)
        }
    }

    /// Writes the HDR TIFF, then records that one new file the way a join does.
    func mergeHDR(files: [URL], directory: URL, folder: String, deghost: Bool) {
        guard claimMergeWrite(notice: "Merging the HDR photos.") else { return }
        Task {
            let result = await Task.detached {
                HDRMerge.perform(files: files, directory: directory, deghost: deghost)
            }.value
            await self.finishHDRWrite(result, folder: folder)
        }
    }

    /// A new file is already beside its photograph. The catalog records that one file.
    /// `previewJPEG` is the folder picture for that file, on this server and on the mirror.
    func catalogAddedFile(_ name: String, in folder: String, previewJPEG: Data = Data()) {
        let line = "Duplicated as \(name)."
        guard !folder.isEmpty else {
            notice = line
            return
        }
        let relative = (folder as NSString).appendingPathComponent(name)
        if !previewJPEG.isEmpty {
            plantedPreview[relative] = previewJPEG
        }
        mirrorCopiedPhoto(relative: relative, previewJPEG: previewJPEG.isEmpty ? nil : previewJPEG)
        Task { await indexAddedFile(relative, notice: line) }
    }

    /// Asks the helper to catalog this one path. It does not walk the folder.
    private func indexAddedFile(_ relative: String, notice done: String) async {
        guard let target = LibraryFlattenAdmit.target(relativePath: relative) else {
            notice = done
            return
        }
        let call = await client.startFolderPageRescan(prefix: target.folder, paths: [target.relativePath])
        let indexed: Bool
        if case .status(let status) = call {
            indexed = status.applied && status.runState == "completed"
        } else {
            indexed = false
        }
        let line = indexed ? done : done + " The folder was not rescanned."
        notice = line
        resetFolderPages()
        await reload(media: "photo")
        notice = line
    }

    /// Clears the write and rescans the folder that received the TIFF.
    func finishMergeWrite(_ result: Result<String, PhotoMergeFailure>, folder: String) async {
        mergeBusy = false
        switch result {
        case .success(let name):
            let relative = (folder as NSString).appendingPathComponent(name)
            mirrorCopiedPhoto(relative: relative)
            await rescanMovedFolders([folder], notice: "Merged into \(name).")
        case .failure(let error):
            notice = error.message
        }
    }

    /// Clears the write and records the new TIFF. The other files in the folder stay unexamined.
    func finishPanoramaWrite(_ result: Result<PanoramaMerge.Report, PanoramaMergeFailure>, folder: String) async {
        mergeBusy = false
        panoramaMeter = nil
        switch result {
        case .success(let report):
            notice = report.note
            WorkEngine.shared.record(title: "Panorama", message: report.note, failed: false)
            let relative = (folder as NSString).appendingPathComponent(report.fileName)
            mirrorCopiedPhoto(relative: relative)
            await indexAddedFile(relative, notice: report.note)
        case .failure(let error):
            notice = error.message
            WorkEngine.shared.record(title: "Panorama", message: error.message, failed: true)
        }
    }

    /// Clears the write and records the new TIFF. The other files in the folder stay unexamined.
    func finishHDRWrite(_ result: Result<HDRMerge.Report, HDRMergeFailure>, folder: String) async {
        mergeBusy = false
        switch result {
        case .success(let report):
            notice = report.note
            let relative = (folder as NSString).appendingPathComponent(report.fileName)
            mirrorCopiedPhoto(relative: relative)
            await indexAddedFile(relative, notice: report.note)
        case .failure(let error):
            notice = error.message
        }
    }

    /// A review-list click keeps one photo selected.
    func focusSelection(_ uid: String?) {
        selectedUID = uid
        if let uid {
            selectedUIDs = [uid]
            selectionAnchorUID = uid
            selectionOrder = [uid]
        } else {
            selectedUIDs = []
            selectionAnchorUID = nil
            selectionOrder = []
        }
    }

    /// Photos, Review, or Duplicates, whichever section is on screen.
    func sectionAssets() -> [LibraryAsset] {
        switch librarySection {
        case "Review":
            return reviewRows
        case "Duplicates":
            return duplicateGroups.flatMap(\.members)
        default:
            return listedAssets
        }
    }

    /// The one selected still Copy settings can read.
    func primarySettingsStill() -> LibraryAsset? {
        guard let selectedUID,
              let asset = sectionAssets().first(where: { $0.uid == selectedUID }),
              isSettingsStill(asset) else { return nil }
        return asset
    }

    func isSettingsStill(_ asset: LibraryAsset) -> Bool {
        guard !isVideo(asset), fileURL(for: asset) != nil else { return false }
        let media = asset.mediaClass?.lowercased() ?? ""
        return media == "image" || media == "raw" || media.isEmpty
    }

    /// The clicked still, or every selected still when that click is inside the selection.
    /// A nil click is the Edit menu and uses the whole selection.
    func settingsPasteTargets(clicked: LibraryAsset?) -> [LibraryAsset] {
        guard !isMirror else { return [] }
        if let clicked {
            if selectedUIDs.contains(clicked.uid) {
                return rotatableStills(in: sectionAssets())
            }
            return isSettingsStill(clicked) ? [clicked] : []
        }
        return rotatableStills(in: sectionAssets())
    }

    /// Selected stills and the catalog ids a folder Rotate, Flip, or Paste saves.
    func selectedStillCatalog() -> (files: [URL], catalog: [String: CatalogEditTarget]) {
        var files: [URL] = []
        var catalog: [String: CatalogEditTarget] = [:]
        for asset in rotatableStills(in: sectionAssets()) {
            guard let url = fileURL(for: asset), let relativePath = asset.relPath else { continue }
            files.append(url)
            catalog[FolderEntry.cacheKey(for: url)] = CatalogEditTarget(uid: asset.uid, relativePath: relativePath)
        }
        return (files, catalog)
    }

    func rotatableStills(in pool: [LibraryAsset]) -> [LibraryAsset] {
        var seen = Set<String>()
        return pool.filter { asset in
            guard selectedUIDs.contains(asset.uid), seen.insert(asset.uid).inserted else { return false }
            guard !isVideo(asset), fileURL(for: asset) != nil else { return false }
            let media = asset.mediaClass?.lowercased() ?? ""
            return media == "image" || media == "raw" || media.isEmpty
        }
    }

    func installEditedPreview(file: URL, jpeg: Data?) {
        let key = FolderEntry.cacheKey(for: file)
        let pool = listedAssets + reviewRows + duplicateGroups.flatMap(\.members)
        for asset in pool {
            guard let url = fileURL(for: asset), FolderEntry.cacheKey(for: url) == key else { continue }
            if let jpeg {
                editedJPEG[asset.uid] = jpeg
            } else {
                editedJPEG.removeValue(forKey: asset.uid)
            }
        }
    }

    func openSelected() {
        guard let selectedUID, let asset = listedAssets.first(where: { $0.uid == selectedUID }) else { return }
        openInEditor(asset)
    }

    /// A still opens in the editor. A video plays in the image view when `openVideo` is set.
    func openPrimary(_ asset: LibraryAsset) {
        if isVideo(asset) {
            guard let url = readableFileURL(for: asset) else { return }
            selectedUID = asset.uid
            if let openVideo {
                openVideo(url)
                return
            }
            openInQuickTime(asset)
            return
        }
        openInEditor(asset)
    }

    func openInQuickTime(_ asset: LibraryAsset) {
        guard isVideo(asset), let url = readableFileURL(for: asset) else { return }
        selectedUID = asset.uid
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: LibraryItemMenu.quickTimeBundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
    }

    var quickTimeAvailable: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: LibraryItemMenu.quickTimeBundleID) != nil
    }

    func fileURL(for asset: LibraryAsset) -> URL? {
        guard let relPath = asset.relPath else { return nil }
        return libraryRoot.appending(path: relPath)
    }

    /// The catalog file, the Organize rename of its event folder, or the subfolder a move put it in.
    /// The catalog path is left as stored.
    func readableFileURL(for asset: LibraryAsset) -> URL? {
        guard let relPath = asset.relPath else { return nil }
        return libraryRoot.appending(path: FolderLocate.resolve(stored: relPath, root: libraryRoot))
    }

    /// The path double-click opens, when that file is on disk.
    /// Nil when the catalog path, the renamed event folder, and the moved subfolder do not have it.
    func locatedRelative(for asset: LibraryAsset) -> String? {
        guard let relPath = asset.relPath else { return nil }
        let chosen = FolderLocate.resolve(stored: relPath, root: libraryRoot)
        guard Self.regularFile(libraryRoot.appending(path: chosen)) else { return nil }
        return chosen
    }

    private static func regularFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func directory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func openInEditor(_ asset: LibraryAsset) {
        guard canOpenInEditor(asset), let url = readableFileURL(for: asset) else { return }
        let relative = locatedRelative(for: asset) ?? asset.relPath
        if let relative, let openCatalogFile, MirrorCopy.safeUID(asset.uid) {
            openCatalogFile(url, asset.uid, relative)
            return
        }
        EditorHandoff.openFile(url, with: openFile)
    }

    func showInFinder(_ asset: LibraryAsset) {
        guard let url = readableFileURL(for: asset), Self.regularFile(url) else {
            notice = "Could not find this photo on disk."
            return
        }
        selectedUID = asset.uid
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Moves the open folder into an existing folder. The name stays.
    /// `Photos/2012 Misc` typed as `2012` lands at `Photos/2012/2012 Misc`.
    /// A library rescan keeps running. The catalog update is one prefix rewrite, so each photo keeps its id.
    /// The folder moves back when the helper refuses. A lost reply leaves the new place.
    func moveCurrentFolder(into typed: String, merge: Bool = false) async {
        guard !isMirror else { return }
        guard !moveBusy, !mergeBusy, !dateBusy, !organizeBusy, !removalBusy, !cleanBusy else { return }
        let folder = displayFolder
        guard FolderRename.catalogAllows(folder) else {
            notice = FolderRename.keptMessage(relative: folder)
            return
        }
        let name = (folder as NSString).lastPathComponent
        let place: FolderInto.Place
        switch FolderInto.placement(folder: folder, typed: typed, exists: { relative in
            FolderInto.isDirectory(libraryRoot: libraryRoot, relative: relative)
        }) {
        case .failure(.taken) where merge:
            let parent: String
            if case .success(let found) = FolderInto.holdingFolder(typed) {
                parent = found
            } else {
                notice = "That folder cannot hold this one."
                return
            }
            let destination = parent == DisplayFolder.root ? "\(DisplayFolder.root)/\(name)" : parent + "/" + name
            await mergeCurrentFolder(from: folder, into: destination, name: name)
            return
        case .failure(let problem):
            let parent: String
            if case .success(let found) = FolderInto.holdingFolder(typed) {
                parent = found
            } else {
                parent = ""
            }
            notice = FolderInto.message(for: problem, name: name, parent: parent)
            return
        case .success(let found):
            place = found
        }
        guard let source = FolderRename.libraryDirectory(libraryRoot: libraryRoot, relative: folder),
              let parentURL = FolderInto.directoryURL(libraryRoot: libraryRoot, relative: place.parent) else {
            notice = "The folder could not be moved."
            return
        }
        let destURL = parentURL.appendingPathComponent(place.name, isDirectory: true)
        guard case .success = FolderInto.moveDirectory(from: source, to: destURL) else {
            notice = "The folder could not be moved."
            return
        }
        // The directory is already in place. The catalog write can wait behind the library scan.
        // Move to Folder stays available for the next folder while that write is outstanding.
        let moved = "Moved \(place.name) into \(place.parent)."
        notice = moved
        switch await followRenamedFolder(from: folder, to: place.destination) {
        case .updated:
            await adoptMovedFolder(from: folder, to: place.destination)
            notice = moved
        case .unsettled:
            await adoptMovedFolder(from: folder, to: place.destination)
            notice = moved + " The catalog may still be catching up."
        case .restore:
            if FolderInto.putBack(from: destURL, to: source) {
                notice = "The folder stayed as it is. The catalog could not follow the move."
            } else {
                await adoptMovedFolder(from: folder, to: place.destination)
                notice = "Moved \(place.name) into \(place.parent). The catalog could not follow the move."
            }
        }
    }

    /// Moves the photos into a folder that already has this name. A matching file name gets -2, then -3.
    /// A file that cannot move stays in the source folder. The source folder stays so Clean can delete it.
    private func mergeCurrentFolder(from folder: String, into destination: String, name: String) async {
        guard let plan = FolderInto.filesToMerge(libraryRoot: libraryRoot, source: folder, destination: destination) else {
            notice = "The folder could not be moved."
            return
        }
        moveBusy = true
        var outcome = FolderMove.Outcome()
        let root = libraryRoot
        let total = plan.files.count
        for (index, file) in plan.files.enumerated() {
            notice = "Moving \(index + 1) of \(total) into \(destination)."
            await Task.yield()
            let step = await Task.detached(priority: .userInitiated) {
                FolderMove.perform(libraryRoot: root, items: [(file.sourceRel, file.destDir)])
            }.value
            outcome.moved += step.moved
            outcome.stayed += step.stayed
            outcome.left.append(contentsOf: step.left)
            outcome.placed.append(contentsOf: step.placed)
            for dir in step.directories where !outcome.directories.contains(dir) {
                outcome.directories.append(dir)
            }
        }
        outcome.stayed += plan.blocked
        moveBusy = false
        if outcome.moved > 0 {
            var directories = outcome.directories
            if !directories.contains(folder) { directories.append(folder) }
            refreshFolderTree(for: directories)
        }
        let done = FolderInto.mergeNotice(name: name, destination: destination, moved: outcome.moved, stayed: outcome.stayed)
        if rescanBusy {
            guard outcome.moved > 0 else {
                notice = done
                return
            }
            let left = outcome.left
            let placed = outcome.placed
            await Task.detached(priority: .utility) {
                LibraryRelocation.remember(from: left, to: placed, root: root)
                LibraryActivity.enqueue(paths: left + placed, root: root)
            }.value
            await drainActivities()
            let waiting = LibraryActivity.hasWork(root: libraryRoot)
            let line = waiting ? done + " The catalog will record this move when the rescan can write it." : done
            resetFolderPages()
            await reload(media: "photo")
            notice = line
            return
        }
        guard outcome.moved > 0 else {
            notice = done
            return
        }
        await rescanMovedFolders([folder, destination], notice: done)
    }

    /// The open folder follows a move into another parent. The tree rereads both parents.
    private func adoptMovedFolder(from oldRel: String, to newRel: String) async {
        await adoptRenamedCatalogFolder(from: oldRel, to: newRel)
        refreshFolderTree(for: [oldRel, newRel])
    }

    /// Gives one folder under Photos a new name. The catalog keeps each photo's id.
    /// Videos and photos are the same catalog rows. The folder moves back when the helper
    /// refuses the new name. A lost reply leaves the new name in place.
    func renameFolder(_ relative: String, to typed: String) async {
        guard !isMirror else { return }
        guard !moveBusy, !mergeBusy, !dateBusy, !organizeBusy, !removalBusy, !cleanBusy, !rescanBusy else {
            notice = "An export is already running."
            return
        }
        guard FolderRename.catalogAllows(relative) else {
            notice = FolderRename.keptMessage(relative: relative)
            return
        }
        guard let source = FolderRename.libraryDirectory(libraryRoot: libraryRoot, relative: relative) else {
            notice = "The folder could not be renamed."
            return
        }
        let label = folderRenameLabel(typed)
        switch FolderRename.perform(source: source, typed: typed) {
        case .failure(let problem):
            if let message = FolderRename.message(for: problem, name: label) {
                notice = message
            }
        case .success(let dest):
            guard let newRel = DisplayFolder.prefix(selected: dest, libraryRoot: libraryRoot), newRel != relative else {
                _ = FolderRename.restore(from: dest, to: source)
                notice = "The folder could not be renamed."
                return
            }
            moveBusy = true
            notice = "Renaming \(dest.lastPathComponent)…"
            defer { moveBusy = false }
            switch await followRenamedFolder(from: relative, to: newRel) {
            case .updated:
                await adoptRenamedCatalogFolder(from: relative, to: newRel)
                notice = "Renamed to \(dest.lastPathComponent)."
            case .unsettled:
                await adoptRenamedCatalogFolder(from: relative, to: newRel)
                notice = "Renamed to \(dest.lastPathComponent). The catalog may still be catching up."
            case .restore:
                if FolderRename.restore(from: dest, to: source) {
                    notice = "The folder stayed as it is. The catalog could not follow the new name."
                } else {
                    await adoptRenamedCatalogFolder(from: relative, to: newRel)
                    notice = "Renamed to \(dest.lastPathComponent). The catalog could not follow the new name."
                }
            }
        }
    }

    /// Records a folder the Disk tree already renamed. Asset ids stay. The caller moves the folder back on failure.
    func recordRenamedFolder(from old: URL, to dest: URL) async -> LibraryFolderRenameFollow {
        guard let oldRel = DisplayFolder.prefix(selected: old, libraryRoot: libraryRoot) else {
            return .outside
        }
        guard FolderRename.catalogAllows(oldRel),
              let newRel = DisplayFolder.prefix(selected: dest, libraryRoot: libraryRoot),
              newRel != oldRel else {
            return .failed
        }
        let held = moveBusy
        if !held { moveBusy = true }
        defer { if !held { moveBusy = false } }
        switch await followRenamedFolder(from: oldRel, to: newRel) {
        case .updated:
            await adoptRenamedCatalogFolder(from: oldRel, to: newRel)
            return .updated
        case .unsettled:
            await adoptRenamedCatalogFolder(from: oldRel, to: newRel)
            return .unsettled
        case .restore:
            return .failed
        }
    }

    /// Asks the helper to follow a directory that is already at its new name.
    /// A timed-out reply is asked once more. The directory stays put when that reply
    /// also fails to arrive, and when the second reply says the name is taken.
    private func followRenamedFolder(from oldRel: String, to newRel: String) async -> RenamedFolderReply {
        let reply: RenamedFolderReply
        switch await client.renameFolder(from: oldRel, to: newRel) {
        case .updated:
            reply = .updated
        case .timedOut:
            switch await client.renameFolder(from: oldRel, to: newRel) {
            case .updated, .refused:
                reply = .updated
            case .timedOut, .offline:
                reply = .unsettled
            case .unsupported:
                reply = .restore
            }
        case .offline, .refused, .unsupported:
            reply = .restore
        }
        noteMainRename(kind: MirrorQueue.folder, reply: reply, from: oldRel, to: newRel)
        return reply
    }

    /// A rename that stays on the main server is appended to the mirror's list.
    private func noteMainRename(kind: String, reply: RenamedFolderReply, from: String, to: String) {
        switch reply {
        case .updated, .unsettled:
            passMainRename(kind: kind, from: from, to: to)
        case .restore:
            break
        }
    }

    private enum RenamedFolderReply {
        case updated
        case restore
        case unsettled
    }

    private func folderRenameLabel(_ typed: String) -> String {
        if case .success(let cleaned) = FolderRename.cleaned(typed) {
            return cleaned
        }
        return typed
    }

    /// The open folder and the rows on screen follow a renamed directory. A reload reads the new path.
    private func adoptRenamedCatalogFolder(from oldRel: String, to newRel: String) async {
        func shiftAsset(_ asset: inout LibraryAsset) {
            guard let path = asset.relPath,
                  let next = FolderRename.shiftedRelative(path, from: oldRel, to: newRel) else { return }
            asset.relPath = next
        }
        for index in rows.indices { shiftAsset(&rows[index]) }
        for index in reviewRows.indices { shiftAsset(&reviewRows[index]) }
        for page in stillPages.indices {
            for index in stillPages[page].indices { shiftAsset(&stillPages[page][index]) }
        }
        for index in folderVideos.indices { shiftAsset(&folderVideos[index]) }
        for group in duplicateGroups.indices {
            if var keeper = duplicateGroups[group].keeper {
                shiftAsset(&keeper)
                duplicateGroups[group].keeper = keeper
            }
            for index in duplicateGroups[group].members.indices {
                shiftAsset(&duplicateGroups[group].members[index])
            }
        }
        let previous = displayFolder
        if let next = FolderRename.shiftedRelative(previous, from: oldRel, to: newRel) {
            displayFolder = next
        }
        refreshFolderTree(for: [newRel])
        if displayFolder != previous {
            resetFolderPages()
            await reload(media: "photo")
        }
    }

    /// Gives one catalog file a new name in its current folder. The asset id stays.
    /// A folder rescan is not used, because that inserts a second row for the new name.
    func rename(_ asset: LibraryAsset, to typed: String) {
        guard !isMirror else { return }
        guard !mergeBusy, !moveBusy, !dateBusy, !organizeBusy, !removalBusy, !cleanBusy else {
            notice = "An export is already running."
            return
        }
        guard let url = fileURL(for: asset), let relative = asset.relPath else {
            notice = "The file could not be renamed."
            return
        }
        switch FileRename.perform(source: url, typed: typed) {
        case .failure(let problem):
            let label: String
            if case .success(let cleaned) = FileRename.cleaned(typed) {
                label = cleaned
            } else {
                label = typed
            }
            if let message = FileRename.message(for: problem, name: label) {
                notice = message
            }
        case .success(let dest):
            let newRel = FileRename.relocatedPath(relative, fileName: dest.lastPathComponent)
            let originalName = url.lastPathComponent
            moveBusy = true
            notice = "Renaming \(dest.lastPathComponent)…"
            Task {
                await self.finishRenamedFile(
                    originalName: originalName,
                    dest: dest,
                    oldRel: relative,
                    newRel: newRel
                )
            }
        }
    }

    /// Records a file the Disk grid already renamed. The caller moves the file back when this fails.
    func recordRenamedFile(from old: URL, to dest: URL) async -> LibraryFolderRenameFollow {
        guard let oldRel = DisplayFolder.prefix(selected: old, libraryRoot: libraryRoot),
              let newRel = DisplayFolder.prefix(selected: dest, libraryRoot: libraryRoot),
              oldRel != newRel else {
            return .outside
        }
        let held = moveBusy
        if !held { moveBusy = true }
        defer { if !held { moveBusy = false } }
        switch await followRenamedFile(from: oldRel, to: newRel) {
        case .updated:
            await adoptRenamedFile(from: oldRel, to: newRel)
            return .updated
        case .unsettled:
            await adoptRenamedFile(from: oldRel, to: newRel)
            return .unsettled
        case .restore:
            return .failed
        }
    }

    private func finishRenamedFile(
        originalName: String,
        dest: URL,
        oldRel: String,
        newRel: String
    ) async {
        defer { moveBusy = false }
        let name = dest.lastPathComponent
        switch await followRenamedFile(from: oldRel, to: newRel) {
        case .updated:
            await adoptRenamedFile(from: oldRel, to: newRel)
            notice = "Renamed to \(name)."
        case .unsettled:
            await adoptRenamedFile(from: oldRel, to: newRel)
            notice = "Renamed to \(name). The catalog may still be catching up."
        case .restore:
            if case .success = FileRename.perform(source: dest, typed: originalName) {
                notice = "The file stayed as it is. The catalog could not follow the new name."
            } else {
                notice = "Renamed to \(name). The catalog could not follow the new name."
            }
        }
    }

    /// Asks the helper to follow a file that is already at its new name.
    /// A timed-out reply is asked once more. The file stays put when that reply
    /// also fails to arrive, and when the second reply says the name is taken.
    private func followRenamedFile(from oldRel: String, to newRel: String) async -> RenamedFolderReply {
        let reply: RenamedFolderReply
        switch await client.renameFile(from: oldRel, to: newRel) {
        case .updated:
            reply = .updated
        case .timedOut:
            switch await client.renameFile(from: oldRel, to: newRel) {
            case .updated, .refused:
                reply = .updated
            case .timedOut, .offline:
                reply = .unsettled
            case .unsupported:
                reply = .restore
            }
        case .offline, .refused, .unsupported:
            reply = .restore
        }
        noteMainRename(kind: MirrorQueue.file, reply: reply, from: oldRel, to: newRel)
        return reply
    }

    /// The open folder reads the new file name. The same asset id stays on the row.
    private func adoptRenamedFile(from oldRel: String, to newRel: String) async {
        let ext = (newRel as NSString).pathExtension
        func shift(_ asset: inout LibraryAsset) {
            guard asset.relPath == oldRel else { return }
            asset.relPath = newRel
            asset.ext = ext
        }
        rows.removeAll { $0.relPath == newRel }
        for index in rows.indices { shift(&rows[index]) }
        reviewRows.removeAll { $0.relPath == newRel }
        for index in reviewRows.indices { shift(&reviewRows[index]) }
        for page in stillPages.indices {
            stillPages[page].removeAll { $0.relPath == newRel }
            for index in stillPages[page].indices { shift(&stillPages[page][index]) }
        }
        folderVideos.removeAll { $0.relPath == newRel }
        for index in folderVideos.indices { shift(&folderVideos[index]) }
        for group in duplicateGroups.indices {
            if duplicateGroups[group].keeper?.relPath == newRel {
                duplicateGroups[group].keeper = nil
            }
            if var keeper = duplicateGroups[group].keeper {
                shift(&keeper)
                duplicateGroups[group].keeper = keeper
            }
            duplicateGroups[group].members.removeAll { $0.relPath == newRel }
            for index in duplicateGroups[group].members.indices {
                shift(&duplicateGroups[group].members[index])
            }
        }
        resetFolderPages()
        await reload(media: "photo")
    }

    /// Applications that can open this file. ZImager is first for a still. QuickTime Player is first for a video.
    /// The extension chooses the applications. Asking Launch Services about the file itself states the NAS once per photo while the grid is laying out.
    func openWithTargets(for asset: LibraryAsset) -> [LibraryOpenTarget] {
        let ext = (asset.ext ?? (asset.relPath as NSString?)?.pathExtension ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if isVideo(asset) {
            if let cached = Self.videoTargetsByExtension[ext] { return cached }
            let targets = LibraryItemMenu.videoApplications(
                quickTime: NSWorkspace.shared.urlForApplication(withBundleIdentifier: LibraryItemMenu.quickTimeBundleID),
                others: applications(forFilenameExtension: ext),
                editor: NSWorkspace.shared.urlForApplication(withBundleIdentifier: EditorHandoff.editorBundleID),
                names: Self.applicationName
            )
            Self.videoTargetsByExtension[ext] = targets
            return targets
        }
        if let cached = Self.stillTargetsByExtension[ext] { return cached }
        let targets = LibraryItemMenu.applications(
            zimage: NSWorkspace.shared.urlForApplication(withBundleIdentifier: EditorHandoff.editorBundleID),
            others: applications(forFilenameExtension: ext),
            names: Self.applicationName
        )
        Self.stillTargetsByExtension[ext] = targets
        return targets
    }

    private static var stillTargetsByExtension: [String: [LibraryOpenTarget]] = [:]
    private static var videoTargetsByExtension: [String: [LibraryOpenTarget]] = [:]

    private static func applicationName(_ url: URL) -> String {
        FileManager.default.displayName(atPath: url.path)
    }

    /// Apps that claim this extension. The photograph is not opened or stated.
    private func applications(forFilenameExtension ext: String) -> [URL] {
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return [] }
        return NSWorkspace.shared.urlsForApplications(toOpen: type)
    }

    func open(_ asset: LibraryAsset, with application: URL) {
        selectedUID = asset.uid
        if isZImageApplication(application) {
            openInEditor(asset)
            return
        }
        guard let url = fileURL(for: asset) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration)
    }

    func sizeLabel(for asset: LibraryAsset) -> String {
        guard let url = fileURL(for: asset) else { return LibraryItemMenu.sizeUnavailable }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        return LibraryItemMenu.sizeLabel(bytes: bytes)
    }

    /// Menu size already read for this page. Layout must not state the share once per photo.
    func listedSizeLabel(for asset: LibraryAsset) -> String {
        LibraryItemMenu.sizeLabel(bytes: listedFileBytes[asset.uid])
    }

    /// File sizes for the open menu. One file at a time, off the main thread.
    private func rememberListedFileSizes(for assets: [LibraryAsset]) {
        let key = folderListKey
        let token = folderListToken
        var jobs: [(uid: String, path: String)] = []
        for asset in assets {
            guard listedFileBytes[asset.uid] == nil, let url = fileURL(for: asset) else { continue }
            jobs.append((asset.uid, url.path))
        }
        guard !jobs.isEmpty else { return }
        Task { @MainActor in
            for job in jobs {
                if self.folderListKey != key || self.folderListToken != token { return }
                let uid = job.uid
                let path = job.path
                let bytes = await Task.detached(priority: .utility) { () -> Int? in
                    (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                }.value
                if self.folderListKey != key || self.folderListToken != token { return }
                if let bytes, self.listedFileBytes[uid] == nil {
                    self.listedFileBytes[uid] = bytes
                }
            }
        }
    }

    private func isZImageApplication(_ application: URL) -> Bool {
        if let bundle = Bundle(url: application), bundle.bundleIdentifier == EditorHandoff.editorBundleID {
            return true
        }
        return application.standardizedFileURL.path == NSWorkspace.shared.urlForApplication(withBundleIdentifier: EditorHandoff.editorBundleID)?.standardizedFileURL.path
    }

    /// Stills in the section on screen, in the order the grid shows them.
    func listedImages() -> [LibraryAsset] {
        let pool: [LibraryAsset]
        switch librarySection {
        case "Review":
            pool = reviewRows
        case "Duplicates":
            pool = duplicateGroups.flatMap(\.members)
        default:
            pool = rows
        }
        return pool.filter { canOpenInEditor($0) }
    }

    func canStepImage(by delta: Int, matching url: URL?) -> Bool {
        guard let url, let index = listedImages().firstIndex(where: { sameFile($0, as: url) }) else { return false }
        return listedImages().indices.contains(index + delta)
    }

    /// Opens the still delta places away and selects it in the grid.
    func stepImage(by delta: Int, matching url: URL?) {
        let images = listedImages()
        guard let url, let index = images.firstIndex(where: { sameFile($0, as: url) }) else { return }
        let next = index + delta
        guard images.indices.contains(next) else { return }
        let asset = images[next]
        selectRow(asset.uid, shift: false, order: images.map(\.uid))
        openInEditor(asset)
    }

    private func sameFile(_ asset: LibraryAsset, as url: URL) -> Bool {
        guard let file = fileURL(for: asset) else { return false }
        return FolderEntry.cacheKey(for: file) == FolderEntry.cacheKey(for: url)
    }

    func canOpenInEditor(_ asset: LibraryAsset) -> Bool {
        if isVideo(asset) { return false }
        let media = asset.mediaClass?.lowercased() ?? ""
        let ext = asset.ext?.lowercased() ?? ""
        if media == "pdf" || ext == "pdf" { return true }
        if media == "image" || media == "raw" { return true }
        return Self.openableImageExtension(ext)
    }

    func isVideo(_ asset: LibraryAsset) -> Bool {
        if asset.mediaClass?.lowercased() == "video" { return true }
        let ext = asset.ext?.lowercased() ?? ""
        return LibraryItemMenu.videoExtensions.contains(ext)
    }

    func filename(for asset: LibraryAsset) -> String {
        guard let relPath = asset.relPath else { return asset.uid }
        return URL(fileURLWithPath: relPath).lastPathComponent
    }

    /// True while a visible still has no picture yet. A preview already on screen is not waiting.
    /// `unknown` is a row the helper is allowed to try again.
    var awaitsPreviews: Bool {
        rows.contains { asset in
            wantsPreview(asset)
                && asset.thumbRel == nil
                && cells[asset.uid]?.imageData == nil
                && (asset.decodeSupport == nil || asset.decodeSupport == "unknown")
        }
    }

    /// Bar for a folder click. Indeterminate while the catalog page is still empty.
    /// Determinate while this page's pictures are still arriving.
    var folderGridMeter: TouchupMeter? {
        if folderPageCounting && rows.isEmpty {
            return TouchupMeter(title: FolderPreviewBuild.reading, done: 0, total: 0, fraction: nil)
        }
        var done = 0
        var total = 0
        for asset in rows where wantsPreview(asset) {
            if total >= FolderScanLimit.cap { break }
            total += 1
            if cells[asset.uid]?.imageData != nil {
                done += 1
            }
        }
        guard total > 0, done < total else { return nil }
        return TouchupMeter(
            title: "Reading previews.",
            done: done,
            total: total,
            fraction: Double(done) / Double(total)
        )
    }

    /// Shown under the slider while the page is still squares, and after oversized files stay empty.
    var previewStatus: String? {
        if awaitsPreviews {
            return "Reduced previews are still being written. These squares fill in as each one is stored."
        }
        if rows.contains(where: {
            wantsPreview($0) && $0.thumbRel == nil && cells[$0.uid]?.imageData == nil && $0.decodeSupport != nil
        }) {
            return "Some photos are over 32 million pixels or could not be reduced. Those squares stay empty."
        }
        return nil
    }

    func cellBadge(for asset: LibraryAsset) -> String? {
        if isVideo(asset) { return "Video" }
        if wantsPreview(asset), asset.thumbRel == nil, let support = asset.decodeSupport, support != "unknown" {
            return "No preview"
        }
        return nil
    }

    private func isStill(_ asset: LibraryAsset) -> Bool {
        let media = asset.mediaClass?.lowercased() ?? ""
        return media == "image" || media == "raw"
    }

    /// JPEG, TIFF, HEIC, camera raw, PICT, PSD, Radiance, OpenEXR, and X3F.
    /// PDF and video stay out. The catalog may still call these `other`.
    static func openableImageExtension(_ ext: String) -> Bool {
        let ext = ext.lowercased()
        if ext.isEmpty || ext == "pdf" { return false }
        if FolderListing.stillExtensions.contains(ext) { return true }
        return ProxyRenderer.rawExtensions.contains(ext)
    }

    /// A picture the editor can open, including one the catalog did not mark as a photo.
    private func wantsPreview(_ asset: LibraryAsset) -> Bool {
        if isVideo(asset) { return false }
        let ext = asset.ext?.lowercased() ?? ""
        if ext == "pdf" { return false }
        if isStill(asset) { return true }
        return Self.openableImageExtension(ext)
    }

    private func rememberEditedFile(for asset: LibraryAsset) {
        guard editedJPEG[asset.uid] == nil, let url = fileURL(for: asset) else { return }
        if let data = FolderPreviewCache.readEditedJPEG(for: url) {
            editedJPEG[asset.uid] = data
        }
    }

    /// Reads saved edit JPEGs off the main thread. A folder page does not stat the share while it is drawing.
    private func rememberEditedWorkingFiles(for assets: [LibraryAsset]) {
        let key = folderListKey
        let token = folderListToken
        var jobs: [(uid: String, working: String, source: String)] = []
        for asset in assets {
            guard editedJPEG[asset.uid] == nil, let source = fileURL(for: asset) else { continue }
            let working = libraryRoot
                .appendingPathComponent(".zimage", isDirectory: true)
                .appendingPathComponent("edits", isDirectory: true)
                .appendingPathComponent(asset.uid + ".zjpg")
            jobs.append((asset.uid, working.path, source.path))
        }
        guard !jobs.isEmpty else { return }
        Task { @MainActor in
            for job in jobs {
                if self.folderListKey != key || self.folderListToken != token { return }
                let uid = job.uid
                let workingPath = job.working
                let sourcePath = job.source
                let data = await Task.detached(priority: .utility) { () -> Data? in
                    guard FileManager.default.isReadableFile(atPath: workingPath) else { return nil }
                    return FolderPreviewCache.storeEditedJPEG(
                        fromWorkingFile: URL(fileURLWithPath: workingPath),
                        for: URL(fileURLWithPath: sourcePath)
                    )
                }.value
                if self.folderListKey != key || self.folderListToken != token { return }
                if let data, self.editedJPEG[uid] == nil {
                    self.editedJPEG[uid] = data
                }
            }
        }
    }

    private func loadThumbnails() async {
        let listed = rows
        let key = folderListKey
        let token = folderListToken
        var pending: [LibraryAsset] = []
        for asset in listed {
            rememberEditedFile(for: asset)
            if asset.thumbRel == nil {
                if cells[asset.uid]?.imageData != nil { continue }
                if let planted = plantedPreviewData(for: asset) {
                    cells[asset.uid] = LibraryGridCell(
                        imageData: planted,
                        thumbnailURL: nil,
                        badge: nil,
                        placeholder: false
                    )
                    continue
                }
                pending.append(asset)
                continue
            }
            if fetchedThumbs.contains(asset.uid) { continue }
            let url = thumbnailURL(uid: asset.uid)
            thumbnailRequestCount += 1
            do {
                let data = try await client.thumbnail(uid: asset.uid)
                fetchedThumbs.insert(asset.uid)
                cells[asset.uid] = LibraryGridCell(
                    imageData: data,
                    thumbnailURL: url,
                    badge: cellBadge(for: asset),
                    placeholder: false
                )
            } catch {
                if cells[asset.uid]?.imageData == nil {
                    cells[asset.uid] = LibraryGridCell(
                        imageData: nil,
                        thumbnailURL: nil,
                        badge: cellBadge(for: asset),
                        placeholder: true
                    )
                }
            }
        }
        for asset in pending {
            cells[asset.uid] = LibraryGridCell(
                imageData: nil,
                thumbnailURL: nil,
                badge: cellBadge(for: asset),
                placeholder: true
            )
        }
        let stills = pending.filter { wantsPreview($0) }
        var index = 0
        while index < stills.count {
            if Task.isCancelled || folderListKey != key || folderListToken != token { break }
            let end = min(index + 24, stills.count)
            let slice = Array(stills[index..<end])
            let found = await cachedThumbnails(for: slice)
            if folderListKey != key || folderListToken != token { break }
            for asset in slice {
                guard let data = found[asset.uid] else { continue }
                cells[asset.uid] = LibraryGridCell(
                    imageData: data,
                    thumbnailURL: nil,
                    badge: nil,
                    placeholder: false
                )
            }
            index = end
        }
        guard folderListKey == key, folderListToken == token else { return }
        rememberEditedWorkingFiles(for: listed)
        rememberListedFileSizes(for: listed)
    }

    private func storePreview(for asset: LibraryAsset) async {
        let url = thumbnailURL(uid: asset.uid)
        thumbnailRequestCount += 1
        do {
            let data = try await client.thumbnail(uid: asset.uid)
            fetchedThumbs.insert(asset.uid)
            cells[asset.uid] = LibraryGridCell(
                imageData: data,
                thumbnailURL: url,
                badge: cellBadge(for: asset),
                placeholder: false
            )
        } catch {
            if cells[asset.uid]?.imageData == nil {
                cells[asset.uid] = LibraryGridCell(
                    imageData: nil,
                    thumbnailURL: nil,
                    badge: cellBadge(for: asset),
                    placeholder: true
                )
            }
        }
    }

    private func loadDuplicateThumbnails() async {
        for asset in duplicateGroups.flatMap(\.members) {
            rememberEditedFile(for: asset)
            if asset.thumbRel == nil {
                cells[asset.uid] = LibraryGridCell(
                    imageData: nil,
                    thumbnailURL: nil,
                    badge: cellBadge(for: asset),
                    placeholder: true
                )
                if let data = await uncatalogedPreview(for: asset) {
                    cells[asset.uid] = LibraryGridCell(
                        imageData: data,
                        thumbnailURL: nil,
                        badge: cellBadge(for: asset),
                        placeholder: false
                    )
                }
                continue
            }
            if fetchedDuplicateThumbs.contains(asset.uid) { continue }
            let url = thumbnailURL(uid: asset.uid)
            duplicateThumbCount += 1
            do {
                let data = try await client.thumbnail(uid: asset.uid)
                fetchedDuplicateThumbs.insert(asset.uid)
                cells[asset.uid] = LibraryGridCell(
                    imageData: data,
                    thumbnailURL: url,
                    badge: cellBadge(for: asset),
                    placeholder: false
                )
            } catch {
                if cells[asset.uid]?.imageData == nil {
                    cells[asset.uid] = LibraryGridCell(
                        imageData: nil,
                        thumbnailURL: nil,
                        badge: cellBadge(for: asset),
                        placeholder: true
                    )
                }
            }
        }
        rememberEditedWorkingFiles(for: duplicateGroups.flatMap(\.members))
    }

    /// A preview kept on this Mac before the catalog records a thumbnail.
    private func plantedPreviewData(for asset: LibraryAsset) -> Data? {
        guard let path = asset.relPath else { return nil }
        if let planted = plantedPreview[path] {
            return planted
        }
        return plantedPreview.first { $0.key.caseInsensitiveCompare(path) == .orderedSame }?.value
    }

    /// The helper's preview file for these stills, read off the main thread.
    /// A catalog row with no thumbnail path still shows that file.
    private func cachedThumbnails(for assets: [LibraryAsset]) async -> [String: Data] {
        let root = libraryRoot
        let jobs: [(uid: String, relative: String)] = assets.compactMap { asset in
            guard wantsPreview(asset) else { return nil }
            let relative = MirrorCopy.thumbRelative(uid: asset.uid)
            guard !relative.isEmpty else { return nil }
            return (asset.uid, relative)
        }
        guard !jobs.isEmpty else { return [:] }
        return await Task.detached(priority: .userInitiated) { () -> [String: Data] in
            var found: [String: Data] = [:]
            for job in jobs {
                let url = root.appendingPathComponent(job.relative)
                guard FileManager.default.isReadableFile(atPath: url.path),
                      let data = try? Data(contentsOf: url),
                      !data.isEmpty,
                      data.count <= 2_000_000 else { continue }
                found[job.uid] = data
            }
            return found
        }.value
    }

    /// A preview kept for a photograph before the catalog records a thumbnail.
    private func uncatalogedPreview(for asset: LibraryAsset) async -> Data? {
        if let planted = plantedPreviewData(for: asset) { return planted }
        let found = await cachedThumbnails(for: [asset])
        return found[asset.uid]
    }

    private func thumbnailURL(uid: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = client.credentials.host
        parts.port = client.credentials.port
        parts.path = "/v1/assets/\(uid)/thumbnail"
        return parts.url
    }
}
