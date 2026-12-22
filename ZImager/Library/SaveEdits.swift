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
    static func record(
        client: HelperClient,
        file: URL,
        target: Target,
        digest: String?,
        byteSize: Int?
    ) async -> Record? {
        // This reads every sidecar. Callers run it off the main thread so the progress bar can draw.
        if let recovered = FlattenedMaster.libraryWrite(
            file: file,
            uid: nil,
            relativePath: nil,
            blake3: digest,
            byteSize: byteSize
        ) {
            return Record(
                uid: recovered.uid,
                relativePath: recovered.relativePath,
                digest: recovered.blake3,
                byteSize: recovered.byteSize
            )
        }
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
        if let existing = try? await client.asset(atRelativePath: target.relativePath),
           let made = record(from: existing, measured: measured) {
            return made
        }
        let call = await client.startFolderPageRescan(prefix: target.folder, paths: [target.relativePath])
        guard case .status(let status) = call, status.applied, status.runState == "completed" else {
            return nil
        }
        for _ in 0..<4 {
            if let existing = try? await client.asset(atRelativePath: target.relativePath),
               let made = record(from: existing, measured: measured) {
                return made
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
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
