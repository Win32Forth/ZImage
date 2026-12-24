import Foundation

/// One directory under Photos. The grid lists the files. The tree does not.
struct LibraryFolderNode: Identifiable, Equatable, Sendable {
    let rel: String
    let name: String
    var id: String { rel }
}

/// Child directories of one folder. A click loads the next level. The whole share is not scanned.
enum LibraryFolderScan {
    nonisolated static func childFolders(libraryRoot: URL, parent: String) -> [LibraryFolderNode] {
        let directory = libraryRoot.appending(path: parent)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var folders: [LibraryFolderNode] = []
        for url in urls {
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
            let rel = parent + "/" + name
            guard let prefix = DisplayFolder.prefix(selected: url, libraryRoot: libraryRoot), prefix == rel else { continue }
            folders.append(LibraryFolderNode(rel: rel, name: name))
        }
        return folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Up and down move through the folders currently shown in the tree.
enum FolderArrow {
    /// Positive `delta` is the next visible folder. Negative is the previous one.
    nonisolated static func neighbor(of current: String, in rows: [String], by delta: Int) -> String? {
        guard delta != 0, let index = rows.firstIndex(of: current) else { return nil }
        let next = index + (delta > 0 ? 1 : -1)
        guard rows.indices.contains(next) else { return nil }
        return rows[next]
    }

    /// Down opens a closed folder the way a click does. Up leaves it closed.
    nonisolated static func shouldOpen(_ delta: Int, alreadyOpen: Bool) -> Bool {
        delta > 0 && !alreadyOpen
    }
}

/// Stills and videos in the clicked folder. One directory listing. Subfolders stay unopened.
struct FolderMediaList: Sendable, Equatable {
    var stills: [LibraryAsset]
    var videos: [LibraryAsset]
}

enum FolderMediaScan {
    /// `nil` when the directory cannot be read or sits outside the library. An empty folder is an empty list.
    nonisolated static func list(libraryRoot: URL, folder: String, name: String?) -> FolderMediaList? {
        guard let relative = DisplayFolder.canonical(folder) else { return nil }
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let directory = root.appending(path: relative).standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard directory.path.hasPrefix(rootPrefix) else { return nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        let query = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        var stills: [LibraryAsset] = []
        var videos: [LibraryAsset] = []
        for fileName in names {
            if fileName.hasPrefix(".") || fileName == "." || fileName == ".." { continue }
            let ext = (fileName as NSString).pathExtension.lowercased()
            let video = LibraryItemMenu.videoExtensions.contains(ext)
            let url = directory.appending(path: fileName)
            let still = !video && FolderListing.isStill(url)
            guard video || still else { continue }
            if let query, !query.isEmpty, !FolderNameFilter.matches(fileName, query: query) { continue }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(rootPrefix) else { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isDirectory == true || values?.isSymbolicLink == true { continue }
            let rel = relative + "/" + fileName
            if video {
                videos.append(LibraryAsset(
                    uid: "folder-video:" + rel,
                    relPath: rel,
                    ext: ext,
                    mediaClass: "video"
                ))
            } else {
                let raw = ProxyRenderer.rawExtensions.contains(ext)
                stills.append(LibraryAsset(
                    uid: "folder-still:" + rel,
                    relPath: rel,
                    ext: ext,
                    mediaClass: raw ? "raw" : "image"
                ))
            }
        }
        stills.sort { ($0.relPath ?? $0.uid).localizedStandardCompare($1.relPath ?? $1.uid) == .orderedAscending }
        videos.sort { ($0.relPath ?? $0.uid).localizedStandardCompare($1.relPath ?? $1.uid) == .orderedAscending }
        return FolderMediaList(stills: stills, videos: videos)
    }
}

/// Videos in the clicked folder. One directory listing. Subfolders stay unopened.
enum FolderVideoScan {
    nonisolated static func videos(libraryRoot: URL, folder: String, name: String?) -> [LibraryAsset] {
        FolderMediaScan.list(libraryRoot: libraryRoot, folder: folder, name: name)?.videos ?? []
    }
}
