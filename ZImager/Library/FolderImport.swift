import Foundation

/// Where an imported photograph goes. The original file stays where it was.
nonisolated enum FolderImport {
    static let shelfNotice = "Choose a folder other than Photos/_Removed or Photos/_Duplicates."
    static let rootNotice = "Select a folder inside Photos, or import each photo into its date folder."
    static let busyNotice = "An import is already copying files."

    /// One year folder listing, kept for the copies that follow in this import.
    final class YearCache: @unchecked Sendable {
        private var stored: [Int: FolderOrganize.YearFolders] = [:]

        func names(libraryRoot: URL, year: Int) -> FolderOrganize.YearFolders {
            if let stored = stored[year] { return stored }
            let read = FolderOrganize.childFolders(libraryRoot: libraryRoot, year: year)
            stored[year] = read
            return read
        }
    }

    /// The folder Organize would use. A photo with no date goes to Photos/_Review.
    /// An unreadable year is nil, so that photo is not copied.
    static func destination(day: FolderOrganize.Day?, names: FolderOrganize.YearFolders) -> String? {
        guard let day else { return FolderOrganize.reviewFolder }
        switch names {
        case .unreadable:
            return nil
        case .names(let listed):
            switch FolderOrganize.datedFolder(day: day, childNames: listed) {
            case .folder(let path):
                return path
            case .ambiguous:
                return day.folder
            }
        }
    }

    static func folder(for url: URL, libraryRoot: URL, cache: YearCache) -> String? {
        let lines = ReviewHeaderFacts.read(url).lines
        let day = FolderOrganize.day(catalog: nil, headerLines: lines, fileURL: url)
        let names = day.map { cache.names(libraryRoot: libraryRoot, year: $0.year) } ?? .names([])
        return destination(day: day, names: names)
    }

    /// Photos/_Removed and Photos/_Duplicates are not import destinations.
    static func shelf(_ folder: String) -> Bool {
        if DisplayFolder.isRemovedShelf(folder) { return true }
        let parts = folder.split(separator: "/").map(String.init)
        return parts.contains("_Duplicates") || parts.contains("_Removed")
    }

    static func summary(outcome: FolderDrop.Outcome) -> String {
        if outcome.directories.count > 1, !outcome.copied.isEmpty {
            var parts = ["Copied \(outcome.copied.count) files into \(outcome.directories.count) folders."]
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
            return parts.joined(separator: " ")
        }
        let folder = outcome.directories.first ?? "Photos"
        return FolderDrop.finished(folder: folder, outcome: outcome)
    }

    /// Copies one file. `folder` nil uses that photo's date and creates the day folder.
    static func copyOne(
        url: URL,
        libraryRoot: URL,
        folder: String?,
        cache: YearCache,
        fileManager: FileManager = .default
    ) -> FolderDrop.Outcome {
        let destination: String
        let create: Bool
        if let folder {
            destination = folder
            create = false
        } else if let dated = self.folder(for: url, libraryRoot: libraryRoot, cache: cache) {
            destination = dated
            create = true
        } else {
            var outcome = FolderDrop.Outcome()
            outcome.failed = 1
            return outcome
        }
        return FolderDrop.copy(
            urls: [url],
            libraryRoot: libraryRoot,
            folder: destination,
            createMissing: create,
            fileManager: fileManager
        )
    }
}
