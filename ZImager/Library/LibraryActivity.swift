import Foundation

/// Catalog updates that still have to be written.
/// A library rescan keeps running. A move or a rename does not wait for it.
/// The list is the file `.zimage/mac-activities.json` under the library root, so it is still there after ZImager quits.
nonisolated enum LibraryActivity {
    struct Page: Codable, Equatable, Sendable {
        var prefix: String
        var paths: [String]
    }

    private struct Document: Codable {
        var pages: [Page]
    }

    /// The helper examines at most this many paths in one page.
    static let pageLimit = 2000
    private static let fileName = ".zimage/mac-activities.json"
    private static let fileLock = NSLock()

    static func hasWork(root: URL) -> Bool {
        !load(root: root).isEmpty
    }

    /// One page per folder. Paths past the page limit spill into another page. A path outside Photos is left out.
    static func pages(paths: [String]) -> [Page] {
        var folders: [String] = []
        var grouped: [String: [String]] = [:]
        for raw in paths {
            guard let target = LibraryFlattenAdmit.target(relativePath: raw) else { continue }
            if grouped[target.folder] == nil {
                folders.append(target.folder)
                grouped[target.folder] = []
            }
            if grouped[target.folder]?.contains(target.relativePath) == false {
                grouped[target.folder]?.append(target.relativePath)
            }
        }
        var pages: [Page] = []
        for folder in folders {
            let listed = grouped[folder] ?? []
            var index = 0
            while index < listed.count {
                let end = min(index + pageLimit, listed.count)
                pages.append(Page(prefix: folder, paths: Array(listed[index..<end])))
                index = end
            }
        }
        return pages
    }

    static func load(root: URL) -> [Page] {
        fileLock.lock()
        defer { fileLock.unlock() }
        let url = root.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(Document.self, from: data) else { return [] }
        return document.pages
    }

    /// Adds these files to the list and writes it. Paths already listed stay once.
    static func enqueue(paths: [String], root: URL) {
        fileLock.lock()
        defer { fileLock.unlock() }
        let url = root.appendingPathComponent(fileName)
        let prior = read(url).flatMap(\.paths)
        let merged = pages(paths: prior + paths)
        write(merged, url: url)
    }

    /// Drops paths the catalog has recorded.
    static func remove(paths: [String], root: URL) {
        fileLock.lock()
        defer { fileLock.unlock() }
        let url = root.appendingPathComponent(fileName)
        let drop = Set(paths)
        let kept = pages(paths: read(url).flatMap(\.paths).filter { !drop.contains($0) })
        write(kept, url: url)
    }

    private static func read(_ url: URL) -> [Page] {
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(Document.self, from: data) else { return [] }
        return document.pages
    }

    private static func write(_ pages: [Page], url: URL) {
        if pages.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(Document(pages: pages)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// A move the catalog has not recorded yet. The key is the old path. The value is where the file is now.
nonisolated enum LibraryRelocation {
    private struct Document: Codable {
        var moved: [String: String]
    }

    private static let fileName = ".zimage/mac-relocations.json"
    private static let fileLock = NSLock()

    static func remember(from sources: [String], to destinations: [String], root: URL) {
        guard !sources.isEmpty, sources.count == destinations.count else { return }
        fileLock.lock()
        defer { fileLock.unlock() }
        let url = root.appendingPathComponent(fileName)
        var moved = read(url)
        for index in sources.indices {
            let source = sources[index]
            let destination = destinations[index]
            guard source != destination else { continue }
            moved[source] = destination
        }
        moved = moved.filter { _, destination in
            FolderLocate.regularFile(root: root, relative: destination)
        }
        write(moved, url: url)
    }

    static func lookup(_ stored: String, root: URL) -> String? {
        fileLock.lock()
        defer { fileLock.unlock() }
        return read(root.appendingPathComponent(fileName))[stored]
    }

    static func forget(_ stored: String, root: URL) {
        fileLock.lock()
        defer { fileLock.unlock() }
        let url = root.appendingPathComponent(fileName)
        var moved = read(url)
        guard moved.removeValue(forKey: stored) != nil else { return }
        write(moved, url: url)
    }

    private static func read(_ url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(Document.self, from: data) else { return [:] }
        return document.moved
    }

    private static func write(_ moved: [String: String], url: URL) {
        if moved.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(Document(moved: moved)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// The file double-click opens. The catalog path is used when that file is still there.
/// A move into a subfolder is used when the catalog still names the old folder.
nonisolated enum FolderLocate {
    static func resolve(stored: String, root: URL) -> String {
        if regularFile(root: root, relative: stored) {
            LibraryRelocation.forget(stored, root: root)
            return stored
        }
        let renamed = FolderOrganize.readableRelative(stored) { candidate in
            regularFile(root: root, relative: candidate)
        }
        if renamed != stored, regularFile(root: root, relative: renamed) {
            return renamed
        }
        if let mapped = LibraryRelocation.lookup(stored, root: root) {
            if regularFile(root: root, relative: mapped) { return mapped }
            LibraryRelocation.forget(stored, root: root)
        }
        if let pending = pendingMatch(stored: stored, root: root) {
            LibraryRelocation.remember(from: [stored], to: [pending], root: root)
            return pending
        }
        if let nested = nestedMatch(stored: stored, root: root) {
            LibraryRelocation.remember(from: [stored], to: [nested], root: root)
            return nested
        }
        return stored
    }

    static func regularFile(root: URL, relative: String) -> Bool {
        guard let url = fileURL(root: root, relative: relative) else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func pendingMatch(stored: String, root: URL) -> String? {
        let name = (stored as NSString).lastPathComponent
        var found: String?
        for page in LibraryActivity.load(root: root) {
            for path in page.paths {
                guard path != stored, sameFileName(path, name), regularFile(root: root, relative: path) else { continue }
                if found != nil { return nil }
                found = path
            }
        }
        return found
    }

    /// One level under the catalog folder, then one level under its parent.
    /// Two copies of the same name stay unresolved.
    private static func nestedMatch(stored: String, root: URL) -> String? {
        let name = (stored as NSString).lastPathComponent
        let parent = (stored as NSString).deletingLastPathComponent
        switch uniqueChildFile(root: root, folder: parent, name: name) {
        case .found(let path):
            return path
        case .ambiguous:
            return nil
        case .none:
            break
        }
        let grandparent = (parent as NSString).deletingLastPathComponent
        guard grandparent != parent, grandparent != "Photos", !grandparent.isEmpty else { return nil }
        if case .found(let path) = uniqueChildFile(root: root, folder: grandparent, name: name) {
            return path
        }
        return nil
    }

    private enum ChildFind {
        case none
        case ambiguous
        case found(String)
    }

    private static func uniqueChildFile(root: URL, folder: String, name: String) -> ChildFind {
        guard let directory = fileURL(root: root, relative: folder) else { return .none }
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return .none }
        var found: String?
        for url in urls {
            let child = url.lastPathComponent
            if child.hasPrefix(".") || child == "_Removed" || child == "_Duplicates" || child == "_Review" { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
            let candidate = folder + "/" + child + "/" + name
            guard regularFile(root: root, relative: candidate) else { continue }
            if found != nil { return .ambiguous }
            found = candidate
        }
        if let found { return .found(found) }
        return .none
    }

    private static func sameFileName(_ path: String, _ name: String) -> Bool {
        (path as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame
    }

    private static func fileURL(root: URL, relative: String) -> URL? {
        guard relative.hasPrefix("Photos/"), !relative.contains(".."), !relative.contains("\\") else { return nil }
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.isEmpty }) else { return nil }
        return root.appending(path: relative)
    }
}
