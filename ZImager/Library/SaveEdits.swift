import Foundation

/// Save edits writes a `catalogRef` sidecar to the helper.
/// Save and Save As stay on `fileRef` and do not call the helper.
nonisolated enum SaveEdits {
    static let maxBytes = 256 * 1024 * 1024

    /// The File menu omits Save edits while the helper is down.
    static func showsCommand(helperUp: Bool) -> Bool {
        helperUp
    }

    /// Save edits stays disabled until the helper is up and the open photo is a catalog asset.
    static func isEnabled(helperUp: Bool, assetUID: String?, mirrorLocked: Bool = false) -> Bool {
        helperUp && !mirrorLocked && assetUID?.isEmpty == false
    }

    static func fileRefBytes(
        log: HistoryLog,
        original: Data,
        pathHint: String,
        bookmark: Data?,
        uti: String,
        previewJPEG: Data
    ) throws -> Data {
        try ZImgRaw.bytesForSavePanel(
            log: log,
            original: original,
            pathHint: pathHint,
            bookmark: bookmark,
            uti: uti,
            previewJPEG: previewJPEG
        )
    }

    static func catalogBytes(
        log: HistoryLog,
        blake3: String,
        byteSize: Int,
        uti: String,
        assetUID: String,
        relativePathHint: String,
        previewJPEG: Data
    ) throws -> Data {
        try ZImgRaw.encode(ZImgRaw.catalogRefDocument(
            log: log,
            blake3: blake3,
            byteSize: byteSize,
            uti: uti,
            assetUID: assetUID,
            relativePathHint: relativePathHint,
            previewJPEG: previewJPEG
        ))
    }

    /// The longest catalog path that is a suffix of the open file wins.
    /// Opening a photo does not use this. A short path such as `944.jpg` is also a suffix of
    /// `Photos/1964-11-24/944.jpg`, so a name search can attach a different photograph.
    static func matchingAsset(filePath: String, rows: [LibraryAsset]) -> LibraryAsset? {
        let path = filePath.replacingOccurrences(of: "\\", with: "/")
        var best: LibraryAsset?
        var bestLength = -1
        for row in rows {
            guard let rel = row.relPath, !rel.isEmpty else { continue }
            let suffix = rel.hasPrefix("/") ? rel : "/" + rel
            if path.hasSuffix(suffix), rel.count > bestLength {
                best = row
                bestLength = rel.count
            }
        }
        return best
    }

    /// True when `relativePath` is this file, not another file that ends with the same name.
    static func namesThisFile(filePath: String, fileName: String, relativePath: String) -> Bool {
        let path = filePath.replacingOccurrences(of: "\\", with: "/")
        let name = (relativePath as NSString).lastPathComponent
        guard !fileName.isEmpty, name == fileName else { return false }
        let suffix = relativePath.hasPrefix("/") ? relativePath : "/" + relativePath
        return path.hasSuffix(suffix)
    }
}

/// A flattened TIFF may replace the open photograph only when the sidecar is that file.
nonisolated enum FlattenAdopt {
    static func allows(
        filePath: String,
        fileName: String,
        uid: String,
        relativePath: String,
        fileDigest: String?,
        sidecar: ZImgBase?
    ) -> Bool {
        guard MirrorCopy.safeUID(uid),
              SaveEdits.namesThisFile(filePath: filePath, fileName: fileName, relativePath: relativePath),
              let sidecar, sidecar.assetUID == uid else { return false }
        if let hint = sidecar.relativePathHint, !hint.isEmpty,
           !SaveEdits.namesThisFile(filePath: filePath, fileName: fileName, relativePath: hint) {
            return false
        }
        if let fileDigest, !fileDigest.isEmpty, sidecar.blake3 != fileDigest { return false }
        return true
    }
}

/// A photograph inside Photos that Flatten can add to the catalog, then store as a library TIFF.
nonisolated enum LibraryFlattenAdmit {
    struct Target: Equatable, Sendable {
        var relativePath: String
        var folder: String
        var fileName: String
    }

    struct Record: Equatable, Sendable {
        var uid: String
        var relativePath: String
        var digest: String
        var byteSize: Int
    }

    /// The catalog path of one file under Photos. The Photos root, a folder-cell id, and a path outside Photos are nil.
    static func target(relativePath: String?) -> Target? {
        guard let relativePath, FolderPageRescan.safe(relativePath) != nil,
              relativePath.hasPrefix("Photos/") else { return nil }
        let folder = (relativePath as NSString).deletingLastPathComponent
        let fileName = (relativePath as NSString).lastPathComponent
        guard FolderPageRescan.safe(folder) != nil,
              folder == "Photos" || folder.hasPrefix("Photos/"),
              !fileName.isEmpty else { return nil }
        return Target(relativePath: relativePath, folder: folder, fileName: fileName)
    }

    /// The catalog row for this exact path. A folder-cell id cannot name a flattened TIFF.
    static func asset(relativePath: String, rows: [LibraryAsset]) -> LibraryAsset? {
        rows.first { $0.relPath == relativePath && MirrorCopy.safeUID($0.uid) }
    }

    /// The catalog row for this file. A missing row is added by checking that one path, then read back.
    /// The edits folder is not listed. Once the id is known, the TIFF path is that one sidecar.
    static func record(
        client: HelperClient,
        file: URL,
        target: Target,
        digest: String?,
        byteSize: Int?
    ) async -> Record? {
        let measured: (digest: String, count: Int)?
        if let digest, !digest.isEmpty, let byteSize {
            measured = (digest, byteSize)
        } else {
            let url = file
            measured = await Task.detached {
                guard let bytes = try? Data(contentsOf: url) else { return nil }
                return (Blake3.hex(bytes), bytes.count)
            }.value
        }
        guard let measured else { return nil }
        // A helper that just started is still walking the library and holds the catalog write.
        // The exact read is tried again. A one-file add that did not finish is tried once more,
        // then the path is read again, because the row can land after the first answer.
        var silences = 0
        var rescans = 0
        while silences < 3 && rescans < 2 {
            switch await lookup(client: client, relativePath: target.relativePath, measured: measured) {
            case .found(let made):
                return made
            case .legacy:
                return nil
            case .unanswered:
                silences += 1
                try? await Task.sleep(for: .seconds(2))
                continue
            case .absent:
                break
            }
            rescans += 1
            let call = await client.startFolderPageRescan(
                prefix: target.folder,
                paths: [target.relativePath],
                timeout: 180
            )
            if case .found(let made) = await lookup(client: client, relativePath: target.relativePath, measured: measured) {
                return made
            }
            let settled = Self.rescanSettled(call)
            if settled {
                try? await Task.sleep(for: .milliseconds(250))
                if case .found(let made) = await lookup(client: client, relativePath: target.relativePath, measured: measured) {
                    return made
                }
                return nil
            }
            try? await Task.sleep(for: .seconds(2))
        }
        return nil
    }

    /// The page write finished. A busy or silent answer can still be followed by the new row.
    private static func rescanSettled(_ call: FolderScanCall) -> Bool {
        guard case .status(let status) = call else { return false }
        return status.applied && status.runState == "completed"
    }

    /// A timed-out catalog read is not a missing row. Rescan runs only after the helper answers and the path is absent.
    /// A helper that ignores `path` returns some other photograph. That is not this file, and it is not a reason to read the whole catalog.
    private enum Lookup: Sendable {
        case found(Record)
        case absent
        case legacy
        case unanswered
    }

    private static func lookup(
        client: HelperClient,
        relativePath: String,
        measured: (digest: String, count: Int)
    ) async -> Lookup {
        do {
            let listed = try await client.assets(media: "photo", path: relativePath, timeout: 30, limit: 1)
            if let existing = asset(relativePath: relativePath, rows: listed.rows),
               let made = record(from: existing, measured: measured) {
                return .found(made)
            }
            if listed.rows.isEmpty {
                return .absent
            }
            return .legacy
        } catch {
            return .unanswered
        }
    }

    private static func record(from asset: LibraryAsset, measured: (digest: String, count: Int)) -> Record? {
        guard let relative = asset.relPath, MirrorCopy.safeUID(asset.uid) else { return nil }
        return Record(uid: asset.uid, relativePath: relative, digest: measured.digest, byteSize: measured.count)
    }
}

/// The editor reads the helper the library paired. A missing pin leaves Save edits off.
enum EditorHelper {
    static func client() -> HelperClient? {
        guard let host = KeychainTokenStore.currentHost(),
              HelperClient.isIPv4(host),
              let secret = try? KeychainTokenStore.load(host: host),
              let pin = Data(base64Encoded: secret.pinBase64) else {
            return nil
        }
        let pinned = PinnedHelperSession(pin: pin)
        return HelperClient(
            credentials: HelperCredentials(host: host, pin: pin, token: secret.token),
            send: { request in
                try await pinned.send(request)
            }
        )
    }
}
