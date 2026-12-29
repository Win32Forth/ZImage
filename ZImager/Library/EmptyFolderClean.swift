import Darwin
import Foundation

/// Deletes the selected folder and the folders inside it when they contain no files.
/// Thumbs.db, desktop.ini, .DS_Store, and AppleDouble files are deleted first.
/// A file with no extension is deleted when its header is not a photo or a video.
/// A photo, a video, and any other named file keep the folder. Photos itself stays.
/// A symbolic link is left in place and is not followed. `rmdir` refuses a folder that is not empty.
nonisolated enum EmptyFolderClean {
    struct Outcome: Equatable, Sendable {
        var removed: [String] = []
        var removedFiles = 0
        var removedPlain = 0
        var failed = 0
        var missing = false
    }

    static func allows(_ folder: String) -> Bool {
        let parts = folder.split(separator: "/").map(String.init)
        return parts.first == "Photos" && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }
    }

    static func removeEmpty(libraryRoot: URL, folder: String) -> Outcome {
        guard allows(folder), let directory = resolve(libraryRoot: libraryRoot, relative: folder) else {
            return Outcome(failed: 1)
        }
        let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values?.isSymbolicLink == true {
            return Outcome(failed: 1)
        }
        guard values?.isDirectory == true else {
            return Outcome(missing: true)
        }
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard directory.path.hasPrefix(rootPrefix) else { return Outcome(failed: 1) }
        var outcome = Outcome()
        _ = sweep(
            url: directory,
            relative: folder,
            rootPrefix: rootPrefix,
            deleteSelf: folder != "Photos",
            outcome: &outcome
        )
        return outcome
    }

    /// The last component has no extension. `photo.` and `kodak` qualify. `photo.jpg` does not.
    /// A hidden name such as `.keep` stays. `.DS_Store` is removed by name, not by this check.
    static func lacksExtension(_ name: String) -> Bool {
        guard !name.hasPrefix(".") else { return false }
        return (name as NSString).pathExtension.isEmpty
    }

    /// JPEG, PNG, GIF, BMP, TIFF, WebP, HEIC, AVIF, PSD, PICT, or a movie header.
    /// An unreadable file stays, so Clean does not delete a photo it could not inspect.
    static func isImageOrVideo(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 64)) ?? Data()
        if imageOrVideo(head) { return true }
        guard head.count >= 32, head.prefix(32).allSatisfy({ $0 == 0 }) else { return false }
        do {
            try handle.seek(toOffset: 512)
        } catch {
            return true
        }
        let pict = (try? handle.read(upToCount: 16)) ?? Data()
        return pictVersion(pict)
    }

    /// A leftover catalog file. A photograph, a video, and any other name stay.
    static func isClutter(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower == "thumbs.db" || lower == "ehthumbs.db" || lower == "ehthumbs_vista.db" || lower == "desktop.ini" || lower == ".ds_store" {
            return true
        }
        return name.hasPrefix("._") && name.count > 2
    }

    static func summary(removed: Int, failed: Int, files: Int = 0, plain: Int = 0) -> String {
        if files == 0 && plain == 0 {
            if removed == 0 && failed == 0 {
                return "No empty folders were deleted."
            }
            if removed == 0 {
                return "Empty folders could not be deleted."
            }
            let line = removed == 1 ? "Deleted 1 empty folder." : "Deleted \(removed.formatted()) empty folders."
            guard failed > 0 else { return line }
            let stay = failed == 1 ? "1 folder could not be deleted." : "\(failed.formatted()) folders could not be deleted."
            return line + " " + stay
        }
        var parts: [String] = []
        if removed > 0 {
            parts.append(removed == 1 ? "Deleted 1 empty folder." : "Deleted \(removed.formatted()) empty folders.")
        }
        if files > 0 {
            parts.append(files == 1 ? "Deleted 1 hidden file." : "Deleted \(files.formatted()) hidden files.")
        }
        if plain > 0 {
            parts.append(plain == 1 ? "Deleted 1 file with no extension." : "Deleted \(plain.formatted()) files with no extension.")
        }
        if failed > 0 {
            parts.append(failed == 1 ? "1 folder could not be deleted." : "\(failed.formatted()) folders could not be deleted.")
        }
        return parts.joined(separator: " ")
    }

    /// True when `url` is gone.
    private static func sweep(
        url: URL,
        relative: String,
        rootPrefix: String,
        deleteSelf: Bool,
        outcome: inout Outcome
    ) -> Bool {
        guard url.path.hasPrefix(rootPrefix) else {
            outcome.failed += 1
            return false
        }
        let prefix = url.path.hasSuffix("/") ? url.path : url.path + "/"
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            outcome.failed += 1
            return false
        }
        var blocked = false
        for item in items {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                blocked = true
                continue
            }
            let name = item.lastPathComponent
            if values?.isDirectory != true {
                if isClutter(name), removeClutterFile(item) {
                    outcome.removedFiles += 1
                    continue
                }
                if lacksExtension(name), !isImageOrVideo(at: item), removeClutterFile(item) {
                    outcome.removedPlain += 1
                    continue
                }
                blocked = true
                continue
            }
            guard name != ".", name != "..", !name.contains("/") else {
                blocked = true
                continue
            }
            let resolved = item.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(prefix) else {
                blocked = true
                continue
            }
            let gone = sweep(
                url: resolved,
                relative: relative + "/" + name,
                rootPrefix: rootPrefix,
                deleteSelf: true,
                outcome: &outcome
            )
            if !gone { blocked = true }
        }
        guard !blocked, deleteSelf else { return false }
        let left = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
        guard let left, left.isEmpty else {
            outcome.failed += 1
            return false
        }
        if removeEmptyDirectory(url) {
            outcome.removed.append(relative)
            return true
        }
        outcome.failed += 1
        return false
    }

    /// `rmdir` deletes a directory only when it has no entries.
    private static func removeEmptyDirectory(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else { return false }
            return rmdir(pointer) == 0
        }
    }

    /// `unlink` removes one file. It does not remove a directory.
    private static func removeClutterFile(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else { return false }
            return unlink(pointer) == 0
        }
    }

    /// The folder must already exist and stay inside the library. A symlink stops the walk.
    private static func resolve(libraryRoot: URL, relative: String) -> URL? {
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.first == "Photos", parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            return nil
        }
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var url = root
        for (index, part) in parts.enumerated() {
            url = url.appendingPathComponent(part, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                return index == parts.count - 1 ? url : nil
            }
            if index == parts.count - 1 {
                guard url.path.hasPrefix(rootPrefix) else { return nil }
                return url
            }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(rootPrefix) else { return nil }
            url = resolved
        }
        return nil
    }

    private static func imageOrVideo(_ head: Data) -> Bool {
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return true }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return true }
        if head.starts(with: Data("GIF87a".utf8)) || head.starts(with: Data("GIF89a".utf8)) { return true }
        if head.starts(with: Data("BM".utf8)) { return true }
        if head.starts(with: [0x49, 0x49, 0x2A, 0x00]) || head.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return true }
        if head.starts(with: Data("8BPS".utf8)) { return true }
        if head.count >= 12, head.prefix(4) == Data("RIFF".utf8) {
            let kind = head.subdata(in: 8..<12)
            if kind == Data("WEBP".utf8) || kind == Data("AVI ".utf8) { return true }
        }
        if head.count >= 4, head.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return true }
        if let brand = ftypBrand(head) {
            let images: Set<String> = ["heic", "heix", "hevc", "hevx", "heim", "heis", "avif", "mif1", "msf1"]
            let videos: Set<String> = ["qt  ", "mp41", "mp42", "isom", "iso2", "M4V ", "M4VH", "MSNV"]
            return images.contains(brand) || videos.contains(brand)
        }
        return false
    }

    /// The 4-character brand after `ftyp`, when those bytes are present.
    private static func ftypBrand(_ head: Data) -> String? {
        guard head.count >= 12 else { return nil }
        let window = head.prefix(16)
        guard let range = window.range(of: Data("ftyp".utf8)), range.lowerBound >= 4 else { return nil }
        let start = range.upperBound
        guard start + 4 <= head.count else { return nil }
        return String(data: head.subdata(in: start..<(start + 4)), encoding: .ascii)
    }

    /// A PICT version opcode after the 512-byte file header and the picture frame.
    private static func pictVersion(_ pict: Data) -> Bool {
        guard pict.count >= 14 else { return false }
        return pict[10] == 0x00 && pict[11] == 0x11 && pict[12] == 0x02 && pict[13] == 0xFF
    }
}
