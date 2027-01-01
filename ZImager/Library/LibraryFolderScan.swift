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
    /// Child folders Organize may enter. `_Duplicates` and `_Removed` are omitted.
    var subfolders: [String]
}

enum FolderMediaScan {
    /// `nil` when the directory cannot be read or sits outside the library. An empty folder is an empty list.
    /// A name looks through the folders inside this one. The file name and each folder name are matched.
    /// `_Duplicates` and `_Removed` are not entered. A symbolic link is not followed.
    nonisolated static func list(libraryRoot: URL, folder: String, name: String?) -> FolderMediaList? {
        guard let relative = DisplayFolder.canonical(folder) else { return nil }
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let directory = root.appending(path: relative).standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard directory.path.hasPrefix(rootPrefix) else { return nil }
        let query = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let query, !query.isEmpty {
            return search(root: root, folder: relative, rootPrefix: rootPrefix, query: query)
        }
        guard let listed = readDirectory(
            directory: directory,
            relative: relative,
            rootPrefix: rootPrefix,
            query: nil,
            descend: false
        ) else { return nil }
        return sorted(listed)
    }

    /// Files under `folder` whose path contains `query`. The open directory's own children stay in `subfolders`.
    private nonisolated static func search(root: URL, folder: String, rootPrefix: String, query: String) -> FolderMediaList? {
        var stills: [LibraryAsset] = []
        var videos: [LibraryAsset] = []
        var subfolders: [String] = []
        var pending = [folder]
        var seen: Set<String> = []
        var opened = false
        while !pending.isEmpty {
            let current = pending.removeLast()
            guard seen.insert(current).inserted else { continue }
            guard let relative = DisplayFolder.canonical(current) else { continue }
            let directory = root.appending(path: relative).standardizedFileURL.resolvingSymlinksInPath()
            guard directory.path.hasPrefix(rootPrefix) else { continue }
            guard let listed = readDirectory(
                directory: directory,
                relative: relative,
                rootPrefix: rootPrefix,
                query: query,
                descend: true
            ) else {
                if !opened { return nil }
                continue
            }
            opened = true
            stills.append(contentsOf: listed.stills)
            videos.append(contentsOf: listed.videos)
            if current == folder {
                subfolders = listed.subfolders.filter { FolderOrganize.allows($0) }
            }
            for child in listed.subfolders.reversed() {
                let name = (child as NSString).lastPathComponent
                if name == "_Duplicates" || name == "_Removed" { continue }
                pending.append(child)
            }
        }
        return sorted(FolderMediaList(stills: stills, videos: videos, subfolders: subfolders))
    }

    private nonisolated static func sorted(_ listed: FolderMediaList) -> FolderMediaList {
        var listed = listed
        listed.stills.sort { ($0.relPath ?? $0.uid).localizedStandardCompare($1.relPath ?? $1.uid) == .orderedAscending }
        listed.videos.sort { ($0.relPath ?? $0.uid).localizedStandardCompare($1.relPath ?? $1.uid) == .orderedAscending }
        listed.subfolders.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return listed
    }

    /// One directory. `descend` keeps every child folder so a name search can enter it.
    /// Without `descend`, only a folder Organize may enter is kept.
    private nonisolated static func readDirectory(
        directory: URL,
        relative: String,
        rootPrefix: String,
        query: String?,
        descend: Bool
    ) -> FolderMediaList? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        var stills: [LibraryAsset] = []
        var videos: [LibraryAsset] = []
        var subfolders: [String] = []
        for fileName in names {
            if fileName.hasPrefix(".") || fileName == "." || fileName == ".." { continue }
            let url = directory.appending(path: fileName)
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(rootPrefix) else { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            let rel = relative + "/" + fileName
            if values?.isDirectory == true {
                if descend || FolderOrganize.allows(rel) {
                    subfolders.append(rel)
                }
                continue
            }
            let ext = (fileName as NSString).pathExtension.lowercased()
            let video = LibraryItemMenu.videoExtensions.contains(ext)
            let still = !video && FolderListing.isStill(url)
            guard video || still else { continue }
            if let query, !query.isEmpty, !FolderNameFilter.matchesPath(rel, query: query) { continue }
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
        return FolderMediaList(stills: stills, videos: videos, subfolders: subfolders)
    }

    /// Photos and videos in folders under `folder`. Files sitting directly in `folder` are not included.
    /// `_Duplicates` and `_Removed` are not entered. A dated event folder is not entered.
    /// A symbolic link is not followed.
    /// `fileLimit` stops the walk once that many photos and videos have been collected.
    nonisolated static func nested(libraryRoot: URL, folder: String, fileLimit: Int?) -> [FolderMediaList] {
        guard DisplayFolder.canonical(folder) != nil else { return [] }
        if FolderOrganize.eventFolder(named: (folder as NSString).lastPathComponent) != nil { return [] }
        var pending = [folder]
        var seen: Set<String> = []
        var result: [FolderMediaList] = []
        var collected = 0
        while !pending.isEmpty {
            let current = pending.removeLast()
            guard seen.insert(current).inserted else { continue }
            guard let listed = list(libraryRoot: libraryRoot, folder: current, name: nil) else { continue }
            if current != folder {
                var stills = listed.stills
                var videos = listed.videos
                if let fileLimit {
                    let room = fileLimit - collected
                    if room <= 0 { break }
                    if stills.count > room {
                        stills = Array(stills.prefix(room))
                        videos = []
                    } else if stills.count + videos.count > room {
                        videos = Array(videos.prefix(room - stills.count))
                    }
                }
                let count = stills.count + videos.count
                if count > 0 {
                    result.append(FolderMediaList(stills: stills, videos: videos, subfolders: []))
                    collected += count
                }
                if let fileLimit, collected >= fileLimit { break }
            }
            pending.append(contentsOf: listed.subfolders.reversed().filter { !isEventFolder($0) })
        }
        return result
    }

    /// Dated event folders under `folder`, in the order a depth-first walk meets them.
    /// The folder itself is not included. An event folder is not entered, so a folder inside it stays there.
    /// `limit` stops the walk once that many event folders have been listed.
    nonisolated static func eventFolders(libraryRoot: URL, folder: String, limit: Int?) -> [String] {
        guard DisplayFolder.canonical(folder) != nil else { return [] }
        if isEventFolder(folder) { return [] }
        var pending = [folder]
        var seen: Set<String> = []
        var result: [String] = []
        while !pending.isEmpty {
            let current = pending.removeLast()
            guard seen.insert(current).inserted else { continue }
            guard let listed = list(libraryRoot: libraryRoot, folder: current, name: nil) else { continue }
            var descend: [String] = []
            for child in listed.subfolders {
                if isEventFolder(child) {
                    result.append(child)
                    if let limit, result.count >= limit { return result }
                } else {
                    descend.append(child)
                }
            }
            pending.append(contentsOf: descend.reversed())
        }
        return result
    }

    private nonisolated static func isEventFolder(_ relative: String) -> Bool {
        FolderOrganize.eventFolder(named: (relative as NSString).lastPathComponent) != nil
    }
}

/// Videos in the clicked folder. One directory listing. Subfolders stay unopened.
enum FolderVideoScan {
    nonisolated static func videos(libraryRoot: URL, folder: String, name: String?) -> [LibraryAsset] {
        FolderMediaScan.list(libraryRoot: libraryRoot, folder: folder, name: name)?.videos ?? []
    }
}
