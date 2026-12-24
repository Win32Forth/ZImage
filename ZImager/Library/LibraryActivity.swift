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
