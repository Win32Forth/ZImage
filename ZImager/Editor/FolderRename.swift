import AppKit
import Foundation
import SwiftUI

/// A new name for one folder that stays in the folder it is already in.
enum FolderRename {
    enum Problem: Equatable, Error {
        case empty
        case unchanged
        case invalid
        case taken
        case missing
        case failed
        case link
    }

    /// Photos, and the three shelves the library looks up by name, keep those names.
    static let shelves = ["Photos/_Removed", "Photos/_Duplicates", "Photos/_Review"]

    private static let reservedNames: Set<String> = ["_Removed", "_Duplicates", "_Review"]

    /// The name that would be written. Spaces inside the name stay. The edges are trimmed.
    static func cleaned(_ typed: String) -> Result<String, Problem> {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.empty) }
        if trimmed == "." || trimmed == ".." { return .failure(.invalid) }
        if trimmed.utf8.count > 255 { return .failure(.invalid) }
        if reservedNames.contains(trimmed) { return .failure(.invalid) }
        if trimmed.contains(where: { $0 == "/" || $0 == ":" || $0 == "\0" || $0.isNewline }) {
            return .failure(.invalid)
        }
        return .success(trimmed)
    }

    /// A folder under Photos, other than Photos itself and the three shelves.
    static func catalogAllows(_ relative: String) -> Bool {
        if relative == DisplayFolder.root || shelves.contains(relative) { return false }
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts.first == DisplayFolder.root else { return false }
        return parts.allSatisfy { $0 != "." && $0 != ".." && !$0.contains("\0") }
    }

    static func keptMessage(relative: String) -> String {
        if relative == DisplayFolder.root {
            return "Photos stays at the top of the library."
        }
        return "That folder keeps its name."
    }

    /// Replaces `oldPrefix` with `newPrefix` when `path` is that folder or a file inside it.
    nonisolated static func shiftedRelative(_ path: String, from oldPrefix: String, to newPrefix: String) -> String? {
        if path == oldPrefix { return newPrefix }
        guard path.hasPrefix(oldPrefix + "/") else { return nil }
        return newPrefix + path.dropFirst(oldPrefix.count)
    }

    /// The same replacement for a file path. Several spellings of the old folder are accepted.
    static func shiftedPath(_ path: String, from old: URL, to new: URL) -> String? {
        let pairs = [
            (FolderEntry.cacheKey(for: old), FolderEntry.cacheKey(for: new)),
            (old.standardizedFileURL.path, new.standardizedFileURL.path),
            (old.path, new.path),
        ]
        for (fromPath, toPath) in pairs {
            if path == fromPath { return toPath }
            if path.hasPrefix(fromPath + "/") {
                return toPath + path.dropFirst(fromPath.count)
            }
        }
        return nil
    }

    /// The URL `path` would have after the folder rename. Nil when `path` is outside that folder.
    static func shifted(_ url: URL, from old: URL, to new: URL) -> URL? {
        guard let path = shiftedPath(FolderEntry.cacheKey(for: url), from: old, to: new) else { return nil }
        if path == FolderEntry.cacheKey(for: new) { return new }
        return URL(fileURLWithPath: path)
    }

    /// Where the folder would land. A case-only change is allowed when that path is this same folder.
    static func destination(from source: URL, typed: String, occupied: (URL) -> Bool) -> Result<URL, Problem> {
        switch cleaned(typed) {
        case .failure(let problem):
            return .failure(problem)
        case .success(let newName):
            if newName == source.lastPathComponent { return .failure(.unchanged) }
            let dest = source.deletingLastPathComponent().appendingPathComponent(newName, isDirectory: true)
            let sameFolder = newName.compare(source.lastPathComponent, options: String.CompareOptions.caseInsensitive) == .orderedSame
            if !sameFolder, occupied(dest) { return .failure(.taken) }
            return .success(dest)
        }
    }

    static func message(for problem: Problem, name: String) -> String? {
        switch problem {
        case .empty:
            return "Type a folder name."
        case .unchanged:
            return nil
        case .invalid:
            return "That name cannot be used."
        case .taken:
            return "A folder named \(name) is already here."
        case .missing, .failed, .link:
            return "The folder could not be renamed."
        }
    }

    /// The directory for a catalog path. A symbolic link, or a path that leaves the library, is refused.
    static func libraryDirectory(libraryRoot: URL, relative: String) -> URL? {
        guard catalogAllows(relative) else { return nil }
        let parts = relative.split(separator: "/").map(String.init)
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var url = root
        for part in parts {
            url = url.appendingPathComponent(part, isDirectory: true)
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if values?.isSymbolicLink == true { return nil }
            guard values?.isDirectory == true else { return nil }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(rootPrefix) else { return nil }
            url = resolved
        }
        return url
    }

    /// Renames the folder. A case-only change goes through a temporary name. A symbolic link is left in place.
    static func perform(source: URL, typed: String) -> Result<URL, Problem> {
        let decision = destination(from: source, typed: typed) { url in
            FileManager.default.fileExists(atPath: url.path)
        }
        guard case .success(let dest) = decision else {
            if case .failure(let problem) = decision { return .failure(problem) }
            return .failure(.failed)
        }
        let values = try? source.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if values?.isSymbolicLink == true { return .failure(.link) }
        guard values?.isDirectory == true else { return .failure(.missing) }
        let folderAccess = source.startAccessingSecurityScopedResource()
        let directory = source.deletingLastPathComponent()
        let directoryAccess = directory.startAccessingSecurityScopedResource()
        defer {
            if folderAccess { source.stopAccessingSecurityScopedResource() }
            if directoryAccess { directory.stopAccessingSecurityScopedResource() }
        }
        guard FileManager.default.fileExists(atPath: source.path) else { return .failure(.missing) }
        let caseOnly = dest.lastPathComponent.compare(source.lastPathComponent, options: String.CompareOptions.caseInsensitive) == .orderedSame
        do {
            if caseOnly {
                let temporary = directory.appendingPathComponent(".zimage-rename-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.moveItem(at: source, to: temporary)
                do {
                    try FileManager.default.moveItem(at: temporary, to: dest)
                } catch {
                    try? FileManager.default.moveItem(at: temporary, to: source)
                    return .failure(.failed)
                }
            } else {
                try FileManager.default.moveItem(at: source, to: dest)
            }
            return .success(dest)
        } catch {
            return .failure(.failed)
        }
    }

    /// Puts a renamed folder back at its previous URL. The parent stays the same.
    static func restore(from dest: URL, to original: URL) -> Bool {
        guard case .success = perform(source: dest, typed: original.lastPathComponent) else { return false }
        return true
    }
}

/// The open folder, placed inside a folder the user names. The folder keeps its name.
/// A bare name is looked up under Photos. The named folder has to exist already.
enum FolderInto {
    struct Place: Equatable {
        /// The folder after the move, such as `Photos/2012/2012 Misc`.
        var destination: String
        /// The folder that holds it, such as `Photos/2012`.
        var parent: String
        var name: String
    }

    private static let reservedNames: Set<String> = ["_Removed", "_Duplicates", "_Review"]

    /// The folder the typed text names. `2012` is `Photos/2012`. `photos/2012` is the same folder.
    static func holdingFolder(_ typed: String) -> Result<String, FolderRename.Problem> {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.empty) }
        if trimmed.contains("\\") || trimmed.contains(":") || trimmed.contains("\0") || trimmed.contains(where: { $0.isNewline }) {
            return .failure(.invalid)
        }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.isEmpty { return .failure(.invalid) }
        if parts.contains(where: { $0 == "." || $0 == ".." || $0.utf8.count > 255 }) {
            return .failure(.invalid)
        }
        let spelled: String
        if parts[0].caseInsensitiveCompare(DisplayFolder.root) == .orderedSame {
            spelled = parts.joined(separator: "/")
        } else {
            spelled = ([DisplayFolder.root] + parts).joined(separator: "/")
        }
        guard let canonical = DisplayFolder.canonical(spelled) else { return .failure(.invalid) }
        return .success(canonical)
    }

    /// Where the open folder would land. `exists` is true when that catalog path is a directory.
    static func placement(folder: String, typed: String, exists: (String) -> Bool) -> Result<Place, FolderRename.Problem> {
        guard FolderRename.catalogAllows(folder) else { return .failure(.invalid) }
        let parent: String
        switch holdingFolder(typed) {
        case .failure(let problem):
            return .failure(problem)
        case .success(let found):
            parent = found
        }
        if parent == folder || parent.hasPrefix(folder + "/") { return .failure(.invalid) }
        let name = (folder as NSString).lastPathComponent
        let destination = parent == DisplayFolder.root ? "\(DisplayFolder.root)/\(name)" : parent + "/" + name
        if destination.caseInsensitiveCompare(folder) == .orderedSame { return .failure(.unchanged) }
        if reservedNames.contains(name) || !FolderRename.catalogAllows(destination) { return .failure(.invalid) }
        if !exists(parent) { return .failure(.missing) }
        if exists(destination) { return .failure(.taken) }
        return .success(Place(destination: destination, parent: parent, name: name))
    }

    static func message(for problem: FolderRename.Problem, name: String, parent: String) -> String {
        switch problem {
        case .empty:
            return "Type the folder it should move into."
        case .missing:
            return "That folder is not in the library."
        case .taken:
            return "A folder named \(name) is already in \(parent)."
        case .unchanged:
            return "\(name) is already in that folder."
        case .invalid:
            return "That folder cannot hold this one."
        case .failed, .link:
            return "The folder could not be moved."
        }
    }

    /// A real directory under the library. Photos itself is allowed. A symbolic link is not.
    static func directoryURL(libraryRoot: URL, relative: String) -> URL? {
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

    static func isDirectory(libraryRoot: URL, relative: String) -> Bool {
        directoryURL(libraryRoot: libraryRoot, relative: relative) != nil
    }

    /// Moves the directory. The destination's parent has to exist. The destination itself must not.
    static func moveDirectory(from source: URL, to dest: URL) -> Result<URL, FolderRename.Problem> {
        let values = try? source.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if values?.isSymbolicLink == true { return .failure(.link) }
        guard values?.isDirectory == true else { return .failure(.missing) }
        let sourceAccess = source.startAccessingSecurityScopedResource()
        let parent = dest.deletingLastPathComponent()
        let parentAccess = parent.startAccessingSecurityScopedResource()
        defer {
            if sourceAccess { source.stopAccessingSecurityScopedResource() }
            if parentAccess { parent.stopAccessingSecurityScopedResource() }
        }
        var parentDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &parentDirectory), parentDirectory.boolValue else {
            return .failure(.missing)
        }
        if FileManager.default.fileExists(atPath: dest.path) { return .failure(.taken) }
        do {
            try FileManager.default.moveItem(at: source, to: dest)
            return .success(dest)
        } catch {
            return .failure(.failed)
        }
    }

    struct MergeFile: Equatable, Sendable {
        var sourceRel: String
        var destDir: String
    }

    struct MergeList: Equatable, Sendable {
        var files: [MergeFile]
        /// Symbolic links left in the source folder.
        var blocked: Int
    }

    /// Files under `source`, aimed at the same relative place inside `destination`.
    /// Hidden clutter stays, so Clean can remove it. A symbolic link stays.
    /// The source directory itself stays.
    static func filesToMerge(libraryRoot: URL, source: String, destination: String) -> MergeList? {
        if destination == source || destination.hasPrefix(source + "/") { return nil }
        guard let sourceURL = directoryURL(libraryRoot: libraryRoot, relative: source),
              directoryURL(libraryRoot: libraryRoot, relative: destination) != nil else {
            return nil
        }
        let sourcePrefix = sourceURL.path.hasSuffix("/") ? sourceURL.path : sourceURL.path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: sourceURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var files: [MergeFile] = []
        var blocked = 0
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if values?.isSymbolicLink == true {
                blocked += 1
                // skipDescendants on a file is applied to the next directory, so a link
                // earlier in the folder would hide the photos inside it.
                if values?.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            if values?.isDirectory == true { continue }
            let path = item.standardizedFileURL.path
            guard path.hasPrefix(sourcePrefix) else { continue }
            let suffix = String(path.dropFirst(sourcePrefix.count))
            let parts = suffix.split(separator: "/").map(String.init)
            guard !parts.isEmpty, parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains("\0") }) else { continue }
            if EmptyFolderClean.isClutter(parts[parts.count - 1]) { continue }
            let parent = parts.dropLast().joined(separator: "/")
            let destDir = parent.isEmpty ? destination : destination + "/" + parent
            files.append(MergeFile(sourceRel: source + "/" + parts.joined(separator: "/"), destDir: destDir))
        }
        files.sort { $0.sourceRel.localizedStandardCompare($1.sourceRel) == .orderedAscending }
        return MergeList(files: files, blocked: blocked)
    }

    static func mergeNotice(name: String, destination: String, moved: Int, stayed: Int) -> String {
        if moved == 0 && stayed == 0 {
            return "\(name) is already empty."
        }
        if moved == 0 {
            return stayed == 1 ? "The file stayed where it is." : "The files stayed where they are."
        }
        let line = moved == 1
            ? "Merged 1 file into \(destination)."
            : "Merged \(moved.formatted()) files into \(destination)."
        guard stayed > 0 else { return line }
        let stay = stayed == 1 ? "1 stayed." : "\(stayed.formatted()) stayed."
        return line + " " + stay
    }

    /// Puts the directory back at the URL it had before the move. The parent may differ.
    static func putBack(from dest: URL, to original: URL) -> Bool {
        let destAccess = dest.startAccessingSecurityScopedResource()
        let parent = original.deletingLastPathComponent()
        let parentAccess = parent.startAccessingSecurityScopedResource()
        defer {
            if destAccess { dest.stopAccessingSecurityScopedResource() }
            if parentAccess { parent.stopAccessingSecurityScopedResource() }
        }
        do {
            try FileManager.default.moveItem(at: dest, to: original)
            return true
        } catch {
            return false
        }
    }
}

/// What the catalog did after the folder moved on disk.
enum LibraryFolderRenameFollow: Equatable, Sendable {
    /// The folder is not inside the paired library.
    case outside
    /// Catalog paths now use the new folder name. Asset ids stayed.
    case updated
    /// The catalog still has the old name, so the folder should move back.
    case failed
    /// The reply never arrived. The new directory stays, because the catalog write may still finish.
    case unsettled
}

/// Right-click commands for one folder row. Rename stays first. Open in Finder follows it.
enum FolderTreeMenu {
    static let openInFinder = "Open in Finder"

    /// A folder that cannot be renamed still opens in Finder.
    static func titles(renameAllowed: Bool) -> [String] {
        var titles: [String] = []
        if renameAllowed {
            titles.append(LibraryItemMenu.rename)
        }
        titles.append(openInFinder)
        return titles
    }

    /// Opens that folder in Finder.
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

/// Right-click Rename on one folder row, then Open in Finder.
struct FolderRenameMenu: ViewModifier {
    var allowed: Bool
    var enabled: Bool
    var start: () -> Void
    var openInFinder: () -> Void

    func body(content: Content) -> some View {
        content.contextMenu {
            if allowed {
                Button(LibraryItemMenu.rename, action: start)
                    .disabled(!enabled)
                    .accessibilityIdentifier("Rename folder")
                    .help("Gives this folder a new name in the same place.")
            }
            Button(FolderTreeMenu.openInFinder, action: openInFinder)
                .accessibilityIdentifier("Open folder in Finder")
        }
    }
}
