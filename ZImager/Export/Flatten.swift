import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Full-size flatten. ZImager renders the finished pixels and writes them.
/// The helper never sees this frame.
nonisolated enum FlattenError: Error, LocalizedError {
    case cannotRead(String)
    case cannotWrite(String)

    var errorDescription: String? {
        switch self {
        case .cannotRead(let name):
            return "Could not read \(name)."
        case .cannotWrite(let name):
            return "Could not write \(name)."
        }
    }
}

/// The flattened TIFF and its working JPEG live in `.zimage/edits` on the library.
nonisolated enum FlattenedMaster {
    struct Identity: Sendable, Equatable {
        var uid: String
        var relativePath: String
        var editsFolder: URL
    }

    /// The hint's own sidecar, when the id can be a file name. This does not list the other sidecars.
    static func identity(file: URL, hint: CatalogEditTarget?) -> Identity? {
        let file = file.standardizedFileURL.resolvingSymlinksInPath()
        guard let hint, MirrorCopy.safeUID(hint.uid),
              let folder = editsFolder(file: file, relativePath: hint.relativePath) else { return nil }
        return Identity(uid: hint.uid, relativePath: hint.relativePath, editsFolder: folder)
    }

    /// The grid passes `hint` when it already knows the catalog row. Otherwise the edits folder is searched.
    static func find(file: URL, hint: CatalogEditTarget?) -> Identity? {
        if let known = identity(file: file, hint: hint) { return known }
        return findByScanningEdits(of: file)
    }

    /// Where Continue writes the library TIFF. A second flatten can run when the open photo never reread the original: the digest then comes from the `.zimg` header.
    /// A digest that is already known stays. The original file is not opened.
    struct LibraryWrite: Sendable, Equatable {
        var uid: String
        var relativePath: String
        var editsFolder: URL
        var blake3: String
        var byteSize: Int
        /// True when `<uid>.zflat` is already readable. Continue replaces that file.
        var replacesExistingTIFF: Bool
    }

    static func libraryWrite(
        file: URL,
        uid: String?,
        relativePath: String?,
        blake3: String?,
        byteSize: Int?
    ) -> LibraryWrite? {
        let file = file.standardizedFileURL.resolvingSymlinksInPath()
        let givenUID = uid.flatMap { MirrorCopy.safeUID($0) ? $0 : nil }
        let givenRel = relativePath.flatMap { $0.isEmpty ? nil : $0 }
        let located: (uid: String, relativePath: String, editsFolder: URL)?
        if let givenUID, let givenRel, let folder = editsDirectory(file: file, relativePath: givenRel) {
            located = (givenUID, givenRel, folder)
        } else if let found = find(file: file, hint: nil) {
            located = (found.uid, found.relativePath, found.editsFolder)
        } else {
            located = nil
        }
        guard let located else { return nil }
        var digest = blake3.flatMap { $0.isEmpty ? nil : $0 }
        var count = byteSize
        if digest == nil || count == nil {
            let header = located.editsFolder.appendingPathComponent(located.uid + ".zimg")
            if let base = ZImgRaw.peekCatalogBase(at: header), !base.blake3.isEmpty, base.byteSize > 0 {
                let digestAgrees = digest == nil || digest == base.blake3
                let countAgrees = count == nil || count == base.byteSize
                if digestAgrees && countAgrees {
                    if digest == nil { digest = base.blake3 }
                    if count == nil { count = base.byteSize }
                }
            }
        }
        guard let digest, let count else { return nil }
        return LibraryWrite(
            uid: located.uid,
            relativePath: located.relativePath,
            editsFolder: located.editsFolder,
            blake3: digest,
            byteSize: count,
            replacesExistingTIFF: tiffURL(uid: located.uid, editsFolder: located.editsFolder) != nil
        )
    }

    /// `.zimage/edits` for this library path. The directory does not have to exist yet.
    static func editsDirectory(file: URL, relativePath: String) -> URL? {
        let relative = relativePath.hasPrefix("/") ? String(relativePath.dropFirst()) : relativePath
        guard !relative.isEmpty else { return nil }
        let sourcePath = file.standardizedFileURL.resolvingSymlinksInPath().path
        let suffix = "/" + relative
        guard sourcePath.hasSuffix(suffix) else { return nil }
        let root = String(sourcePath.dropLast(suffix.count))
        return URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent(".zimage/edits", isDirectory: true)
    }

    static func editsFolder(file: URL, relativePath: String) -> URL? {
        guard let edits = editsDirectory(file: file, relativePath: relativePath) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: edits.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return edits
    }

    /// Working picture for later edits. The file is PNG for a new flatten and JPEG for an older one. Both flatten files have to be present.
    static func workingJPEG(for identity: Identity) -> Data? {
        let tiff = identity.editsFolder.appendingPathComponent(identity.uid + ".zflat")
        let jpeg = identity.editsFolder.appendingPathComponent(identity.uid + ".zjpg")
        guard FileManager.default.isReadableFile(atPath: tiff.path),
              FileManager.default.isReadableFile(atPath: jpeg.path) else { return nil }
        return try? Data(contentsOf: jpeg)
    }

    /// The working picture. Opening a flattened photo uses this and skips the library file.
    static func workingImage(for identity: Identity) -> CGImage? {
        guard let data = workingJPEG(for: identity),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 1, image.height > 1 else { return nil }
        return image
    }

    /// The readable `<uid>.zflat` beside this photo's edits.
    static func tiffURL(uid: String, editsFolder: URL) -> URL? {
        guard !uid.isEmpty else { return nil }
        let url = editsFolder.appendingPathComponent(uid + ".zflat")
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }

    static func tiffURL(for identity: Identity) -> URL? {
        tiffURL(uid: identity.uid, editsFolder: identity.editsFolder)
    }

    /// Writes an empty edit list, then removes the flattened TIFF and its working JPEG.
    /// The original photograph is left in place.
    static func revertToOriginal(
        uid: String,
        editsFolder: URL,
        previewJPEG: Data,
        blake3: String,
        byteSize: Int,
        uti: String,
        relativePath: String
    ) throws {
        guard !uid.isEmpty else { throw FlattenError.cannotWrite("edits") }
        let zimg = editsFolder.appendingPathComponent(uid + ".zimg")
        let bytes = try SaveEdits.catalogBytes(
            log: HistoryLog(),
            blake3: blake3,
            byteSize: byteSize,
            uti: uti,
            assetUID: uid,
            relativePathHint: relativePath,
            previewJPEG: previewJPEG
        )
        try bytes.write(to: zimg, options: .atomic)
        for name in [uid + ".zjpg", uid + ".zflat"] {
            let url = editsFolder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// `.zimage/edits` above this file, when the library folder is within a few parents.
    static func editsFolder(near file: URL) -> URL? {
        editsFolderByWalking(from: file)
    }

    /// One pass over the edit sidecars. Each row is the catalog path and its `.zflat`.
    static func flattenedMatches(in folder: URL) -> [(relative: String, tiff: URL)] {
        guard let names = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var matches: [(relative: String, tiff: URL)] = []
        for url in names where url.pathExtension.lowercased() == "zimg" {
            guard let base = ZImgRaw.peekCatalogBase(at: url),
                  let uid = base.assetUID, !uid.isEmpty,
                  let relative = base.relativePathHint, !relative.isEmpty else { continue }
            matches.append((relative, folder.appendingPathComponent(uid + ".zflat")))
        }
        return matches
    }

    private static func findByScanningEdits(of file: URL) -> Identity? {
        let file = file.standardizedFileURL.resolvingSymlinksInPath()
        guard let folder = editsFolderByWalking(from: file) else { return nil }
        let root = folder
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
        let filePath = file.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard filePath.hasPrefix(prefix) else { return nil }
        guard let names = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var best: (Identity, Int)?
        for url in names where url.pathExtension.lowercased() == "zimg" {
            guard let base = ZImgRaw.peekCatalogBase(at: url),
                  let uid = base.assetUID, !uid.isEmpty,
                  let relative = base.relativePathHint, !relative.isEmpty else { continue }
            let hintName = (relative as NSString).lastPathComponent
            guard hintName == file.lastPathComponent else { continue }
            let suffix = relative.hasPrefix("/") ? relative : "/" + relative
            guard filePath.hasSuffix(suffix), relative.count > (best?.1 ?? -1) else { continue }
            best = (Identity(uid: uid, relativePath: relative, editsFolder: folder), relative.count)
        }
        return best?.0
    }

    private static func editsFolderByWalking(from file: URL) -> URL? {
        var directory = file.deletingLastPathComponent()
        for _ in 0..<8 {
            let edits = directory.appendingPathComponent(".zimage/edits", isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: edits.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return edits
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return nil }
            directory = parent
        }
        return nil
    }
}

/// One look through each edits folder. Folder export asks here for a `.zflat`.
nonisolated final class FlattenSidecarIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var byFolder: [String: [(relative: String, tiff: URL)]] = [:]

    func tiff(for file: URL) -> URL? {
        let file = file.standardizedFileURL.resolvingSymlinksInPath()
        guard let folder = FlattenedMaster.editsFolder(near: file) else { return nil }
        let key = folder.standardizedFileURL.resolvingSymlinksInPath().path
        let path = file.path
        var best: (count: Int, url: URL)?
        for match in cachedMatches(folder: folder, key: key) {
            let hintName = (match.relative as NSString).lastPathComponent
            guard hintName == file.lastPathComponent else { continue }
            let suffix = match.relative.hasPrefix("/") ? match.relative : "/" + match.relative
            guard path.hasSuffix(suffix), match.relative.count > (best?.count ?? -1) else { continue }
            best = (match.relative.count, match.tiff)
        }
        guard let url = best?.url, FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }

    private func cachedMatches(folder: URL, key: String) -> [(relative: String, tiff: URL)] {
        lock.lock()
        if let cached = byFolder[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let loaded = FlattenedMaster.flattenedMatches(in: folder)
        lock.lock()
        if byFolder[key] == nil {
            byFolder[key] = loaded
        }
        let matches = byFolder[key] ?? loaded
        lock.unlock()
        return matches
    }
}

nonisolated enum FlattenWriter {
    struct Product: Sendable {
        var previewJPEG: Data
        var workingJPEG: Data
        var bitDepth: Int
        var pixelWidth: Int
        var pixelHeight: Int
    }

    /// 16 when the file can hold more than 8 bits per channel. JPEG and other 8-bit files stay 8.
    static func bitDepth(of url: URL) -> Int {
        let ext = url.pathExtension.lowercased()
        let uti = UTType(filenameExtension: ext)?.identifier ?? "public.data"
        if ProxyRenderer.isCameraRAW(fileExtension: ext, uti: uti) || ext == "x3f" {
            return 16
        }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return 8
        }
        if let depth = props[kCGImagePropertyDepth] as? Int, depth > 8 {
            return 16
        }
        return 8
    }

    /// Renders `state` onto `pixels` at full size, writes an LZW TIFF to `tiff`, and returns the two JPEGs.
    /// `depthFrom` chooses 8-bit or 16-bit. A second flatten passes the existing `.zflat` as `pixels`.
    /// `bitDepth` forces 8 (sRGB) or 16 (Display P3) when Edit Copy In already chose one. Nil keeps `depthFrom`.
    /// `heading` is the progress title. Flatten and Duplicate each pass their own.
    /// `writing` is the title while the TIFF itself is encoded.
    /// `replacing` is false for a beside-file TIFF, so an existing name is left alone.
    static func produce(
        pixels: URL,
        depthFrom: URL,
        state: EditState,
        tiff: URL,
        heading: String = "Flattening the photograph",
        bitDepth forcedDepth: Int? = nil,
        writing: String = "Writing the flattened TIFF",
        replacing: Bool = true,
        progress: @escaping @Sendable (String, Int, Int, Double?) -> Void
    ) throws -> Product {
        try InpaintPipeline.validateForExport(state)
        progress(heading, 0, 0, nil)
        if pixels.pathExtension.lowercased() == "x3f" {
            progress("Developing the X3F.", 0, 0, nil)
        }
        let image = try fullImage(pixels)
        let depth: Int
        if let forcedDepth, forcedDepth == 8 || forcedDepth == 16 {
            depth = forcedDepth
        } else {
            depth = bitDepth(of: depthFrom)
        }
        var request = ExportRequest.standard(.tiff)
        request.bitDepth = depth
        request.tiffCompression = .lzw
        let context = TonePipeline.makeContext()
        let shaped = CropRect.apply(GeometryPipeline.apply(base: image, geometry: state.geometry), crop: state.crop)
        let filled = InpaintPipeline.applyInteractive(
            base: shaped,
            operations: state.inpaints,
            displayTurns: state.geometry.quarterTurns,
            flipHorizontal: state.geometry.flipHorizontal,
            flipVertical: state.geometry.flipVertical,
            context: context,
            progress: { fraction, done, total in
                let shown = total > 0 ? min(1, max(0, fraction)) : nil
                progress(heading, done, total, shown)
            }
        )
        let longEdge = max(filled.extent.width, filled.extent.height)
        let toned = TonePipeline.apply(base: filled, tone: state.tone, longEdge: max(longEdge, 1))
        let rendered = try StillExporter.rendered(image: toned, request: request, context: context) { done, total in
            let fraction = total > 0 ? Double(done) / Double(total) : nil
            progress(writing, done, total, fraction)
        }
        let temp = tiff.appendingPathExtension("partial")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            try StillExporter.write(rendered, request: request, to: temp)
            if replacing {
                try replace(temp, with: tiff)
            } else if FileManager.default.fileExists(atPath: tiff.path) {
                throw FlattenError.cannotWrite(tiff.lastPathComponent)
            } else {
                try FileManager.default.moveItem(at: temp, to: tiff)
            }
        } catch {
            try? FileManager.default.removeItem(at: tiff.appendingPathExtension("partial"))
            throw error
        }
        guard let previewJPEG = ZImgRaw.jpegPreview(from: rendered),
              let workingJPEG = ZImgRaw.jpegPreview(from: rendered, maxLongEdge: ProxyRenderer.maxLongEdge) else {
            throw FlattenError.cannotWrite(tiff.lastPathComponent)
        }
        return Product(
            previewJPEG: previewJPEG,
            workingJPEG: workingJPEG,
            bitDepth: depth,
            pixelWidth: rendered.width,
            pixelHeight: rendered.height
        )
    }

    /// Full-size pixels at the depth stored in the file. A `.zflat` is a TIFF under that extension.
    /// A full-size thumbnail can reduce a 16-bit TIFF to 8-bit, so this reads the image itself.
    static func masterImage(_ url: URL) throws -> CIImage {
        let loaded = try masterCGImage(url)
        var image = CIImage(cgImage: loaded.image)
        if loaded.orientation > 1 {
            image = image.oriented(forExifOrientation: loaded.orientation)
        }
        let origin = image.extent.origin
        if origin.x != 0 || origin.y != 0 {
            image = image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
        }
        return image
    }

    static func masterCGImage(_ url: URL) throws -> (image: CGImage, orientation: Int32) {
        let name = url.lastPathComponent
        var sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldAllowFloat: true,
        ]
        if url.pathExtension.lowercased() == "zflat" {
            sourceOptions[kCGImageSourceTypeIdentifierHint] = UTType.tiff.identifier as CFString
            if #available(macOS 27.0, *) {
                sourceOptions[kCGImageSourceAllowableTypes] = [UTType.tiff.identifier as CFString]
            }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            throw FlattenError.cannotRead(name)
        }
        let imageOptions = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldAllowFloat: true,
        ] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, imageOptions) else {
            throw FlattenError.cannotRead(name)
        }
        let orientation: Int32
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            orientation = storedOrientation(props)
        } else {
            orientation = 1
        }
        return (image, orientation)
    }

    private static func storedOrientation(_ props: [CFString: Any]) -> Int32 {
        if let value = orientationNumber(props[kCGImagePropertyOrientation]), value > 0 {
            return value
        }
        let tiff = props[kCGImagePropertyTIFFDictionary]
        if let typed = tiff as? [CFString: Any],
           let value = orientationNumber(typed[kCGImagePropertyTIFFOrientation]), value > 0 {
            return value
        }
        if let dictionary = tiff as? NSDictionary,
           let value = orientationNumber(dictionary[kCGImagePropertyTIFFOrientation]), value > 0 {
            return value
        }
        return 1
    }

    private static func orientationNumber(_ value: Any?) -> Int32? {
        switch value {
        case let number as Int:
            return Int32(number)
        case let number as NSNumber:
            return number.int32Value
        default:
            return nil
        }
    }

    /// Oriented full-size image. RAW is scaled at 1. A still uses a thumbnail the size of the file so orientation is applied.
    private static func fullImage(_ url: URL) throws -> CIImage {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        let uti = UTType(filenameExtension: ext)?.identifier ?? "public.data"
        if ProxyRenderer.isCameraRAW(fileExtension: ext, uti: uti) {
            guard let filter = CIRAWFilter(imageURL: url) else {
                throw FlattenError.cannotRead(name)
            }
            filter.scaleFactor = 1
            guard let output = filter.outputImage else {
                throw FlattenError.cannotRead(name)
            }
            return output
        }
        if ext == "x3f" {
            if let developed = X3FSensor.developedImage(url: url) {
                return developed
            }
            if let preview = try? X3FPreview.open(url: url).proxy.image {
                return CIImage(cgImage: preview)
            }
            throw FlattenError.cannotRead(name)
        }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            throw FlattenError.cannotRead(name)
        }
        var maxPixel = 1
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            maxPixel = max(width, height, 1)
        }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw FlattenError.cannotRead(name)
        }
        return CIImage(cgImage: image)
    }

    private static func replace(_ temp: URL, with destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
    }
}

/// A flattened TIFF beside the original photograph. The original name gains `-2`, then `-3`.
nonisolated enum FlattenDuplicate {
    /// `Day-2.tiff` beside `Day.jpg`. A name that is already there takes the next number.
    /// Nil when every number through 999 is taken.
    static func fileName(sourceName: String, taken: (String) -> Bool) -> String? {
        var stem = (sourceName as NSString).deletingPathExtension
        if stem.isEmpty || stem == "." || stem == ".." { stem = "Photo" }
        if stem.count > 200 { stem = String(stem.prefix(200)) }
        for number in 2..<1000 {
            let name = "\(stem)-\(number).tiff"
            if !taken(name) { return name }
        }
        return nil
    }
}
