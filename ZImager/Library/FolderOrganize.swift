import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One page of a Server folder. A still with no capture date uses the file's modification date.
/// A still with neither date goes to `Photos/_Review`. A video with no container date stays put.
/// A catalog date, DateTimeOriginal, DateTimeDigitized, DateTime, or a movie container time goes to the one folder for that day.
/// A still uses `Photos/YYYY/YYYY-MM-DD`, or `YYYY-MM-DD` followed by a space and a short description.
/// The plain day folder is used when it exists. Several described folders and no plain day create that plain folder. One described folder is used when it is the only folder for that day.
/// A folder named `YYYY-MM-DD Video` is for movies. A still is not filed there. A dated video always uses that name.
/// A same-size neighbor, or a renamed collision, leaves a preview JPEG in `Photos/_Duplicates`.
nonisolated enum FolderOrganize {
    static let reviewFolder = "Photos/_Review"
    static let duplicatesFolder = "Photos/_Duplicates"
    private static let previewByteCap = 2_000_000

    struct Day: Equatable, Sendable {
        var year: Int
        var month: Int
        var day: Int

        var folder: String {
            String(format: "Photos/%04d/%04d-%02d-%02d", year, year, month, day)
        }

        var dateName: String {
            String(format: "%04d-%02d-%02d", year, month, day)
        }
    }

    /// One dated folder, or two folders of the same length that share the day.
    enum DatedFolder: Equatable, Sendable {
        case folder(String)
        case ambiguous
    }

    /// Names read from `Photos/YYYY`. An unreadable year is separate from a year that is not there yet.
    enum YearFolders: Equatable, Sendable {
        case names([String])
        case unreadable
    }

    struct Neighbor: Equatable, Sendable {
        var name: String
        var size: Int64
    }

    /// Photos, and a folder inside it. The duplicates store and the removal shelf stay put.
    static func allows(_ folder: String) -> Bool {
        let parts = folder.split(separator: "/").map(String.init)
        guard parts.first == "Photos", parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.isEmpty }) else {
            return false
        }
        if parts.contains("_Duplicates") || parts.contains("_Removed") { return false }
        return true
    }

    static func folder(for day: Day?) -> String {
        day?.folder ?? reviewFolder
    }

    /// `Photos/YYYY/YYYY-MM-DD Video`. Organize creates it when a dated video is not already there.
    static func videoFolder(for day: Day) -> String {
        "Photos/\(String(format: "%04d", day.year))/\(day.dateName) Video"
    }

    /// The folder Organize should use. No listed folder creates the plain day.
    /// The plain name wins when it is already there. `2010-05-31` wins over `2010-05-31 Video`.
    /// `2010-05-31 Video` alone still creates the plain day for a still. A video always uses the Video name.
    /// Several described names and no plain day create the plain day.
    /// One described name is used when it is the only still folder for that day.
    static func datedFolder(day: Day, childNames: [String], video: Bool = false) -> DatedFolder {
        if video {
            return .folder(videoFolder(for: day))
        }
        let videoName = day.dateName + " Video"
        let matches = childNames.filter { $0 != videoName && matchesDay($0, date: day.dateName) }
        if matches.contains(day.dateName) || matches.count != 1 {
            return .folder(day.folder)
        }
        let name = matches[0]
        return .folder("Photos/\(String(format: "%04d", day.year))/\(name)")
    }

    /// Directories inside `Photos/YYYY`. A missing year is an empty list. A year that cannot be read is unreadable.
    static func childFolders(libraryRoot: URL, year: Int) -> YearFolders {
        let yearURL = libraryRoot.appending(path: String(format: "Photos/%04d", year))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: yearURL.path, isDirectory: &isDir) else {
            return .names([])
        }
        guard isDir.boolValue else { return .unreadable }
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: yearURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return .unreadable
        }
        var names: [String] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            guard values?.isDirectory == true else { continue }
            names.append(url.lastPathComponent)
        }
        return .names(names)
    }

    /// The file is already inside the folder Organize chose.
    static func alreadyIn(path: String, destination: String) -> Bool {
        path.hasPrefix(destination + "/")
    }

    /// The file already lives in that day's folder, including one with a description, or in a folder inside it.
    static func alreadyPlaced(path: String, day: Day) -> Bool {
        let prefix = String(format: "Photos/%04d/", day.year)
        guard path.hasPrefix(prefix) else { return false }
        let rest = path.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return false }
        let name = String(rest[..<slash])
        guard !rest[rest.index(after: slash)...].isEmpty else { return false }
        return matchesDay(name, date: day.dateName)
    }

    /// The plain day, or that day, a space, and a description.
    static func matchesDay(_ name: String, date: String) -> Bool {
        if name == date { return true }
        let marker = date + " "
        guard name.hasPrefix(marker) else { return false }
        return !name.dropFirst(marker.count).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A dated event folder. The date is `YYYY-MM-DD` or eight digits. The destination is `Photos/YYYY/` plus the standard name.
    /// A plain `YYYY-MM-DD` and `YYYY-MM-DD Video` are not event folders. Those stay on the photo and video path.
    /// `100_PANA`, and any other whole `digits_PANA` token after the date, is dropped. An underscore after the date becomes a space.
    /// The rest of the event name is kept. A hyphen is kept unless it only introduces that camera token.
    struct EventFolder: Equatable, Sendable {
        var day: Day
        var name: String

        var relative: String {
            "Photos/\(String(format: "%04d", day.year))/\(name)"
        }
    }

    /// Where a whole event directory went. The files and folders inside it are not renamed.
    enum EventDirectoryMove: Equatable, Sendable {
        case moved(from: String, to: String)
        case stayed
        case blocked
        case failed
    }

    static func eventFolder(named raw: String) -> EventFolder? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return nil }
        if name.count >= 10, dashedDate(name) {
            return event(name: name, width: 10, compact: false)
        }
        return event(name: name, width: 8, compact: true)
    }

    /// Where Organize put this file when it renamed the event folder. The file name stays.
    /// A stored path is returned unchanged when none of its folders is an event folder.
    static func organizedRelatives(_ relative: String) -> [String] {
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return [] }
        var found: [String] = []
        for index in 0..<(parts.count - 1) {
            guard let event = eventFolder(named: parts[index]) else { continue }
            let rest = parts[(index + 1)...].joined(separator: "/")
            let candidate = event.relative + "/" + rest
            guard candidate != relative, !found.contains(candidate) else { continue }
            found.append(candidate)
        }
        return found
    }

    /// The catalog path when that file is still there. Otherwise the Organize destination, when that file is there.
    static func readableRelative(_ relative: String, exists: (String) -> Bool) -> String {
        if exists(relative) { return relative }
        for candidate in organizedRelatives(relative) where exists(candidate) {
            return candidate
        }
        return relative
    }

    /// Moves the directory onto `Photos/YYYY/`. A name already there is left alone. Nothing inside the directory is opened.
    static func placeEventDirectory(libraryRoot: URL, relative: String) -> EventDirectoryMove {
        guard allows(relative) else { return .failed }
        let folderName = (relative as NSString).lastPathComponent
        guard let event = eventFolder(named: folderName) else { return .failed }
        let destination = event.relative
        if destination == relative { return .stayed }
        if destination.hasPrefix(relative + "/") || relative.hasPrefix(destination + "/") { return .failed }
        guard let sourceURL = directoryInside(libraryRoot, relative: relative) else { return .failed }
        let parentRel = (destination as NSString).deletingLastPathComponent
        guard parentRel == "Photos/\(String(format: "%04d", event.day.year))" else { return .failed }
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let parentURL = root.appending(path: parentRel)
        guard parentURL.path.hasPrefix(rootPrefix) else { return .failed }
        if !ensureYearFolder(parentURL) { return .failed }
        let destURL = parentURL.appendingPathComponent(event.name, isDirectory: true)
        if FileManager.default.fileExists(atPath: destURL.path) { return .blocked }
        do {
            try FileManager.default.moveItem(at: sourceURL, to: destURL)
            return .moved(from: relative, to: destination)
        } catch {
            return .failed
        }
    }

    /// A real directory under the library. A symbolic link is not a source.
    private static func directoryInside(_ libraryRoot: URL, relative: String) -> URL? {
        guard let canonical = DisplayFolder.canonical(relative) else { return nil }
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var url = root
        for part in canonical.split(separator: "/").map(String.init) {
            url = url.appendingPathComponent(part, isDirectory: true)
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if values?.isSymbolicLink == true { return nil }
            guard values?.isDirectory == true else { return nil }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path == root.path || resolved.path.hasPrefix(rootPrefix) else { return nil }
            url = resolved
        }
        return url
    }

    private static func ensureYearFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            if !isDirectory.boolValue { return false }
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            return values?.isSymbolicLink != true
        }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }

    private static func dashedDate(_ name: String) -> Bool {
        let fourth = name.index(name.startIndex, offsetBy: 4)
        let seventh = name.index(name.startIndex, offsetBy: 7)
        return name[fourth] == "-" && name[seventh] == "-"
    }

    private static func event(name: String, width: Int, compact: Bool) -> EventFolder? {
        guard name.count >= width else { return nil }
        let head = String(name.prefix(width))
        let day: Day?
        if compact {
            guard head.count == 8, head.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            let dashed = "\(head.prefix(4))-\(head.dropFirst(4).prefix(2))-\(head.suffix(2))"
            day = parse(dashed)
        } else {
            day = parse(head)
        }
        guard let day else { return nil }
        if !compact, name == day.dateName || name == day.dateName + " Video" { return nil }
        let rest = String(name.dropFirst(width))
        guard let title = eventTitle(rest) else { return nil }
        let folderName = title.isEmpty ? day.dateName : day.dateName + " " + title
        return EventFolder(day: day, name: folderName)
    }

    /// Empty means the folder name is the plain day. Nil means this is not an event folder.
    private static func eventTitle(_ rest: String) -> String? {
        if rest.isEmpty { return "" }
        var body = rest
        if body.hasPrefix("-") {
            body.removeFirst()
            guard let token = cameraTokenLength(body) else { return nil }
            body = String(body.dropFirst(token))
            guard body.isEmpty || body.hasPrefix(" ") else { return nil }
            return stripDateSeparators(body)
        }
        guard body.hasPrefix(" ") || body.hasPrefix("_") else { return nil }
        body = stripDateSeparators(body)
        if let token = cameraTokenLength(body) {
            body = stripDateSeparators(String(body.dropFirst(token)))
        }
        return body
    }

    /// `100_PANA` at the start of the text. The count stops before the space that follows it.
    private static func cameraTokenLength(_ body: String) -> Int? {
        var index = body.startIndex
        var digits = 0
        while index < body.endIndex, body[index].isASCII, body[index].isNumber {
            digits += 1
            index = body.index(after: index)
        }
        guard digits > 0 else { return nil }
        let mark = "_PANA"
        guard body[index...].hasPrefix(mark) else { return nil }
        let after = body.index(index, offsetBy: mark.count)
        if after < body.endIndex, body[after] != " " { return nil }
        return body.distance(from: body.startIndex, to: after)
    }

    private static func stripDateSeparators(_ text: String) -> String {
        var result = text
        while let first = result.first, first == " " || first == "_" {
            result.removeFirst()
        }
        return result
    }

    /// DateTimeOriginal, then DateTimeDigitized, then DateTime, when that day is the folder day.
    /// A header that does not match is skipped. DateTime does not read the Original or Digitized line.
    static func headerMatches(day: Day, headerLines: [String]) -> Bool {
        for label in headerLabels {
            guard let value = headerValue(label: label, headerLines: headerLines) else { continue }
            if parse(value) == day { return true }
        }
        return false
    }

    /// Catalog confidence 0.00. A missing confidence is left alone.
    static func confidenceIsZero(_ confidence: Double?) -> Bool {
        confidence == 0
    }

    /// Catalog first, then DateTimeOriginal, DateTimeDigitized, DateTime, and a movie container time.
    /// A still with none of those uses the file modification date, then the creation date.
    /// A day that is not on the calendar, or a file date outside 1800...2100, is ignored.
    static func day(catalog: String?, headerLines: [String], fileURL: URL? = nil) -> Day? {
        if let catalog, let day = parse(catalog) { return day }
        for label in headerLabels {
            guard let value = headerValue(label: label, headerLines: headerLines) else { continue }
            if let day = parse(value) { return day }
        }
        guard let fileURL, let date = fileDate(of: fileURL) else { return nil }
        return day(on: date)
    }

    /// The modification date, or the creation date when the file has no modification date.
    static func fileDate(of url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        return values?.contentModificationDate ?? values?.creationDate
    }

    /// The calendar day of a file date in the current time zone.
    static func day(on date: Date) -> Day? {
        let calendar = fileCalendar()
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        guard (1800...2100).contains(year) else { return nil }
        var check = DateComponents()
        check.year = year
        check.month = month
        check.day = day
        guard let resolved = calendar.date(from: check),
              calendar.component(.year, from: resolved) == year,
              calendar.component(.month, from: resolved) == month,
              calendar.component(.day, from: resolved) == day else {
            return nil
        }
        return Day(year: year, month: month, day: day)
    }

    /// `yyyy-MM-dd HH:mm:ss` in the current time zone. The day matches `day(on:)`.
    static func fileStamp(_ date: Date) -> String {
        let calendar = fileCalendar()
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let hour = parts.hour, let minute = parts.minute, let second = parts.second else {
            return ""
        }
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d", year, month, day, hour, minute, second)
    }

    private static func fileCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// Another file of the same size, or a move that had to pick a new name.
    static func isDuplicate(sourceName: String, placedName: String, placedSize: Int64, neighbors: [Neighbor]) -> Bool {
        if sourceName != placedName { return true }
        guard placedSize > 0 else { return false }
        return neighbors.contains { $0.name != placedName && $0.size == placedSize }
    }

    static func referenceFileName(placedPath: String) -> String {
        let base = (placedPath as NSString).lastPathComponent
        let stem = (base as NSString).deletingPathExtension
        let name = stem.isEmpty ? "photo" : stem
        return name + ".jpg"
    }

    static func neighbors(of directory: URL) -> [Neighbor] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var listed: [Neighbor] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if values?.isDirectory == true { continue }
            listed.append(Neighbor(name: url.lastPathComponent, size: Int64(values?.fileSize ?? 0)))
        }
        return listed
    }

    /// A small JPEG for the catalog and for a duplicate reference. Nil when the file cannot be reduced.
    static func previewJPEG(from source: URL) -> Data? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            return nil
        }
        let storage = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            storage,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let jpeg = storage as Data
        guard !jpeg.isEmpty, jpeg.count <= previewByteCap else { return nil }
        return jpeg
    }

    /// Facts that store a preview and leave the date and the hash alone.
    static func previewFacts(jpeg: Data) -> Data? {
        guard !jpeg.isEmpty, jpeg.count <= previewByteCap else { return nil }
        let body: [String: String] = [
            "dhash": "",
            "thumbnail": jpeg.base64EncodedString(),
        ]
        return try? JSONSerialization.data(withJSONObject: body)
    }

    static func summary(
        reviewed: Int,
        dated: Int,
        duplicates: Int,
        stayed: Int,
        confirmed: Int = 0,
        pages: Int = 1,
        confidenceMissed: Bool = false,
        shared: Int = 0,
        stopped: Bool = false,
        eventMoved: Int = 0,
        eventBlocked: Int = 0,
        eventStayed: Int = 0,
        eventFailed: Int = 0
    ) -> String {
        let done = reviewed + dated + stayed
        if done == 0, eventMoved + eventBlocked + eventStayed + eventFailed > 0 {
            return eventSummary(moved: eventMoved, blocked: eventBlocked, stayed: eventStayed, failed: eventFailed, stopped: stopped)
        }
        let photos = done == 1 ? "photo" : "photos"
        let lead: String
        if stopped {
            lead = done == 0
                ? "Organize stopped before any photo was moved."
                : "Organize stopped after \(done) \(photos)."
        } else if pages > 1 {
            lead = "Organized \(pages) pages, \(done) \(photos)."
        } else {
            lead = "Organized the first page, \(done) \(photos)."
        }
        var parts = [lead]
        if reviewed > 0 {
            parts.append(reviewed == 1 ? "1 went to Photos/_Review." : "\(reviewed) went to Photos/_Review.")
        }
        if dated > 0 {
            parts.append(dated == 1 ? "1 went to a date folder." : "\(dated) went to date folders.")
        }
        if duplicates > 0 {
            parts.append(duplicates == 1 ? "1 duplicate preview was saved." : "\(duplicates) duplicate previews were saved.")
        }
        if confirmed > 0 {
            parts.append(confirmed == 1 ? "1 catalog confidence was set to 1.00." : "\(confirmed) catalog confidence values were set to 1.00.")
        }
        if confidenceMissed {
            parts.append("Catalog confidence was not stored.")
        }
        if stayed > 0 {
            parts.append(stayed == 1 ? "1 stayed." : "\(stayed) stayed.")
        }
        if shared > 0 {
            parts.append(shared == 1
                ? "1 photo has two folders for its date."
                : "\(shared) photos have two folders for their date.")
        }
        if stopped, done > 0 {
            parts.append("The rest were left in place.")
        }
        let events = eventSummary(moved: eventMoved, blocked: eventBlocked, stayed: 0, failed: eventFailed, stopped: false)
        if !events.isEmpty {
            parts.append(events)
        }
        return parts.joined(separator: " ")
    }

    private static func eventSummary(moved: Int, blocked: Int, stayed: Int, failed: Int, stopped: Bool) -> String {
        var parts: [String] = []
        if moved > 0 {
            parts.append(moved == 1
                ? "Moved 1 event folder into its year folder."
                : "Moved \(moved) event folders into their year folders.")
        }
        if blocked > 0 {
            parts.append(blocked == 1
                ? "1 event folder was left because that name is already in the year folder."
                : "\(blocked) event folders were left because that name is already in the year folder.")
        }
        if failed > 0 {
            parts.append(failed == 1
                ? "1 event folder could not be moved."
                : "\(failed) event folders could not be moved.")
        }
        if moved == 0, blocked == 0, failed == 0, stayed > 0 {
            parts.append(stayed == 1
                ? "The event folder is already in its year folder."
                : "The event folders are already in their year folders.")
        }
        if stopped, moved > 0 {
            parts.append("The rest were left in place.")
        }
        if stopped, moved == 0, blocked == 0, failed == 0, stayed == 0 {
            return "Organize stopped before any event folder was moved."
        }
        return parts.joined(separator: " ")
    }

    private static let headerLabels = ["DateTimeOriginal ", "DateTimeDigitized ", "DateTime ", "Container created "]

    /// The text after that label. The DateTime label leaves Original and Digitized for their own labels.
    private static func headerValue(label: String, headerLines: [String]) -> String? {
        for line in headerLines {
            guard line.hasPrefix(label) else { continue }
            if label == "DateTime ", line.hasPrefix("DateTimeOriginal ") || line.hasPrefix("DateTimeDigitized ") {
                continue
            }
            return String(line.dropFirst(label.count))
        }
        return nil
    }

    private static func parse(_ text: String) -> Day? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        let head = trimmed.prefix(10)
        let separator: Character
        if head[head.index(head.startIndex, offsetBy: 4)] == "-", head[head.index(head.startIndex, offsetBy: 7)] == "-" {
            separator = "-"
        } else if head[head.index(head.startIndex, offsetBy: 4)] == ":", head[head.index(head.startIndex, offsetBy: 7)] == ":" {
            separator = ":"
        } else {
            return nil
        }
        let pieces = head.split(separator: separator, omittingEmptySubsequences: false)
        guard pieces.count == 3, let year = Int(pieces[0]), let month = Int(pieces[1]), let day = Int(pieces[2]) else {
            return nil
        }
        guard (1800...2100).contains(year) else { return nil }
        var parts = DateComponents()
        parts.year = year
        parts.month = month
        parts.day = day
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        guard let date = calendar.date(from: parts),
              calendar.component(.year, from: date) == year,
              calendar.component(.month, from: date) == month,
              calendar.component(.day, from: date) == day else {
            return nil
        }
        return Day(year: year, month: month, day: day)
    }
}
