import CoreGraphics
import Foundation
import ImageIO

/// Stacks 2, 3, 5, or 7 stills into one 16-bit TIFF.
/// Exposure time, then ISO, orders the frames dark to bright. A frame with no
/// exposure time takes its place from median brightness. The middle frame stays
/// put. The others get a shift and a rotation measured on a small copy, then
/// applied to the full photograph. A frame that does not line up is left out.
/// JPEG values are display-encoded, so the blend undoes that curve, keeps the
/// bright parts of the dark frame and the dark parts of the bright frame, and
/// writes the result encoded again for Tone. Only one full photograph is held
/// while the stack is built.
nonisolated enum HDRMerge {
    static let matchEdge = 480

    struct Report: Sendable, Equatable {
        var fileName: String
        var omitted: [String]
        var note: String
    }

    /// One selected still, before sorting.
    struct FrameFacts: Sendable, Equatable {
        var name: String
        var exposureTime: Double?
        var iso: Double?
        var median: Double
    }

    /// Maps a point in the moving match image onto the reference match image.
    /// `pRef = R * pMov + (tx, ty)`, with Y downward and the origin at the top left.
    struct Fit: Sendable, Equatable {
        var tx: Float
        var ty: Float
        var radians: Float
    }

    static func allows(_ count: Int) -> Bool {
        count == 2 || count == 3 || count == 5 || count == 7
    }

    /// Nil when this many stills can be merged.
    static func refusal(count: Int) -> String? {
        if allows(count) { return nil }
        if count == 0 { return "Select 2, 3, 5, or 7 photos." }
        let noun = count == 1 ? "photo is" : "photos are"
        return "Select 2, 3, 5, or 7 photos. \(count) \(noun) selected."
    }

    /// `{HDR-stem}.tiff`, then `HDR-stem-2.tiff` when that name is taken.
    static func fileName(reference: String, taken: (String) -> Bool) -> String {
        var stem = (reference as NSString).deletingPathExtension
        if stem.isEmpty { stem = "Photo" }
        if stem.count > 180 { stem = String(stem.prefix(180)) }
        let base = "HDR-\(stem)"
        for number in 1..<1000 {
            let name = number == 1 ? "\(base).tiff" : "\(base)-\(number).tiff"
            if !taken(name) { return name }
        }
        return "\(base)-1000.tiff"
    }

    /// Dark to bright. Exposure time wins. ISO breaks a tie. Median brightness
    /// places only a frame that has no exposure time.
    static func sorted(_ frames: [FrameFacts]) -> [FrameFacts] {
        let indexed = frames.enumerated().map { (offset: $0.offset, frame: $0.element) }
        let exposed = indexed.filter { $0.frame.exposureTime != nil }.sorted { a, b in
            let ta = a.frame.exposureTime ?? 0
            let tb = b.frame.exposureTime ?? 0
            if ta != tb { return ta < tb }
            let ia = a.frame.iso ?? 0
            let ib = b.frame.iso ?? 0
            if ia != ib { return ia < ib }
            return a.offset < b.offset
        }
        let bare = indexed.filter { $0.frame.exposureTime == nil }.sorted { a, b in
            if a.frame.median != b.frame.median { return a.frame.median < b.frame.median }
            return a.offset < b.offset
        }
        if exposed.isEmpty { return bare.map(\.frame) }
        var merged = exposed
        for item in bare {
            let slot = merged.firstIndex { $0.frame.median > item.frame.median } ?? merged.endIndex
            merged.insert(item, at: slot)
        }
        return merged.map(\.frame)
    }

    /// The line under HDR. Names run dark to bright and name the middle frame.
    static func orderLine(urls: [URL]) -> String {
        var frames: [FrameFacts] = []
        for url in urls {
            guard let facts = facts(for: url) else {
                return "\(url.lastPathComponent) could not be read."
            }
            frames.append(facts)
        }
        return describe(sorted(frames))
    }

    static func describe(_ frames: [FrameFacts]) -> String {
        guard !frames.isEmpty else { return "Select 2, 3, 5, or 7 photos." }
        let parts = frames.map { frame -> String in
            guard let time = frame.exposureTime else { return frame.name }
            var exposure = exposureLabel(time)
            if let iso = frame.iso, iso > 0 {
                exposure += ", ISO \(Int(iso.rounded()))"
            }
            return "\(frame.name) (\(exposure))"
        }
        let middle = frames[frames.count / 2].name
        return "Dark to bright: \(parts.joined(separator: ", ")). Middle: \(middle)."
    }

    /// Display-encoded channel, 0...1, to linear light.
    static func linear(fromEncoded channel: Float) -> Float {
        let c = min(max(channel, 0), 1)
        if c <= 0.04045 { return c / 12.92 }
        return pow((c + 0.055) / 1.055, 2.4)
    }

    /// Linear light to the display encoding Tone already expects.
    static func encoded(fromLinear channel: Float) -> Float {
        let value = min(max(channel, 0), 1)
        if value <= 0.0031308 { return value * 12.92 }
        return 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    /// Peaks at middle gray and falls off in the blacks and the clipped whites.
    static func exposureWeight(_ linear: Float) -> Float {
        let target: Float = 0.18
        let sigma: Float = 0.20
        let delta = linear - target
        var weight = exp(-(delta * delta) / (2 * sigma * sigma))
        if linear <= 0.004 || linear >= 0.985 { weight *= 0.05 }
        return weight
    }

    /// True when this pixel does not belong to the same subject as the middle frame.
    static func isGhost(frame: Float, reference: Float, scale: Float) -> Bool {
        let predicted = frame * scale
        let span = max(predicted, reference)
        let limit = max(Float(0.08), 0.45 * span)
        return abs(predicted - reference) > limit
    }

    /// Blends already aligned gray frames. `undoEncoding` turns JPEG values into
    /// linear light first. The result is linear.
    static func fuseGray(
        frames: [[Float]],
        width: Int,
        height: Int,
        referenceIndex: Int,
        deghost: Bool,
        undoEncoding: Bool
    ) -> [Float] {
        let count = width * height
        guard frames.indices.contains(referenceIndex), frames.allSatisfy({ $0.count == count }) else {
            return []
        }
        let linearFrames = frames.map { frame in
            frame.map { sample -> Float in
                undoEncoding ? linear(fromEncoded: sample) : min(max(sample, 0), 1)
            }
        }
        var scales = [Float](repeating: 1, count: frames.count)
        if deghost {
            let reference = linearFrames[referenceIndex]
            for index in linearFrames.indices where index != referenceIndex {
                scales[index] = exposureRatio(reference: reference, frame: linearFrames[index])
            }
        }
        var sum = [Float](repeating: 0, count: count)
        var weight = [Float](repeating: 0, count: count)
        for index in linearFrames.indices {
            let frame = linearFrames[index]
            let reference = linearFrames[referenceIndex]
            for pixel in 0..<count {
                if deghost, index != referenceIndex,
                   isGhost(frame: frame[pixel], reference: reference[pixel], scale: scales[index]) {
                    continue
                }
                let sampleWeight = exposureWeight(frame[pixel])
                sum[pixel] += frame[pixel] * sampleWeight
                weight[pixel] += sampleWeight
            }
        }
        for pixel in 0..<count where weight[pixel] > 0 {
            sum[pixel] /= weight[pixel]
        }
        return sum
    }

    /// Shift and rotation that land `moving` on `reference`. Both buffers share
    /// a size. Nil when the pictures do not agree across the frame.
    static func fit(reference: [Float], moving: [Float], width: Int, height: Int) -> Fit? {
        let count = width * height
        guard width >= 24, height >= 24, reference.count == count, moving.count == count else { return nil }
        let coarse = coarseShift(reference: reference, moving: moving, width: width, height: height)
        let found = corners(gray: moving, width: width, height: height)
        var matches: [Correspondence] = []
        matches.reserveCapacity(found.count)
        for corner in found {
            guard let match = match(
                corner: corner,
                moving: moving,
                reference: reference,
                width: width,
                height: height,
                coarseX: coarse.0,
                coarseY: coarse.1
            ) else { continue }
            matches.append(match)
        }
        guard matches.count >= 8 else { return nil }
        var bestFit = Fit(tx: Float(coarse.0), ty: Float(coarse.1), radians: 0)
        var bestInliers = inlierIndexes(matches, fit: bestFit)
        let step = max(1, matches.count / 10)
        var trials = 0
        var i = 0
        while i < matches.count && trials < 60 {
            var j = i + step
            while j < matches.count && trials < 60 {
                if let candidate = model(matches[i], matches[j]),
                   abs(candidate.radians) <= 0.18 {
                    let inliers = inlierIndexes(matches, fit: candidate)
                    if inliers.count > bestInliers.count {
                        bestFit = candidate
                        bestInliers = inliers
                    }
                    trials += 1
                }
                j += step
            }
            i += step
        }
        guard bestInliers.count >= 6 else { return nil }
        let refined = kabsch(matches, indexes: bestInliers)
        guard abs(refined.radians) <= 0.18 else { return nil }
        let refinedInliers = inlierIndexes(matches, fit: refined)
        guard refinedInliers.count >= 6, refinedInliers.count * 3 >= matches.count else { return nil }
        return refined
    }

    /// Samples `source` through `fit`. Pixels with no source are -1.
    /// Scales are match-pixels per full pixel. Pass 1 when `fit` is already in full pixels.
    static func warp(
        _ source: [Float],
        width: Int,
        height: Int,
        fit: Fit,
        intoWidth: Int,
        intoHeight: Int,
        movingScaleX: Float,
        movingScaleY: Float,
        referenceScaleX: Float,
        referenceScaleY: Float
    ) -> [Float] {
        guard width > 1, height > 1, intoWidth > 0, intoHeight > 0,
              movingScaleX > 0, movingScaleY > 0 else {
            return [Float](repeating: -1, count: max(intoWidth, 0) * max(intoHeight, 0))
        }
        var dest = [Float](repeating: -1, count: intoWidth * intoHeight)
        let cosine = cos(fit.radians)
        let sine = sin(fit.radians)
        for y in 0..<intoHeight {
            let py = Float(y) * referenceScaleY
            let row = y * intoWidth
            for x in 0..<intoWidth {
                let px = Float(x) * referenceScaleX
                let dx = px - fit.tx
                let dy = py - fit.ty
                let matchX = cosine * dx + sine * dy
                let matchY = -sine * dx + cosine * dy
                let srcX = matchX / movingScaleX
                let srcY = matchY / movingScaleY
                if let sample = sample(source, width, height, srcX, srcY) {
                    dest[row + x] = sample
                }
            }
        }
        return dest
    }

    /// Writes the TIFF beside the stills. The originals stay.
    static func perform(files: [URL], directory: URL, deghost: Bool) -> Result<Report, HDRMergeFailure> {
        if let reason = refusal(count: files.count) {
            return .failure(.wrongCount(files.count, reason))
        }
        let accesses = files.map { $0.startAccessingSecurityScopedResource() }
        let directoryAccess = directory.startAccessingSecurityScopedResource()
        defer {
            for (url, open) in zip(files, accesses) where open {
                url.stopAccessingSecurityScopedResource()
            }
            if directoryAccess { directory.stopAccessingSecurityScopedResource() }
        }
        let folder = directory.standardizedFileURL.resolvingSymlinksInPath()
        var seen = Set<String>()
        for file in files {
            let path = file.standardizedFileURL.resolvingSymlinksInPath()
            let parent = path.deletingLastPathComponent()
            guard parent == folder else { return .failure(.differentFolders) }
            guard seen.insert(path.path).inserted else { return .failure(.samePhoto) }
        }
        var frames: [FrameFacts] = []
        frames.reserveCapacity(files.count)
        for file in files {
            guard let facts = facts(for: file) else {
                return .failure(.unreadable(file.lastPathComponent))
            }
            frames.append(facts)
        }
        let order = sorted(frames)
        let referenceName = order[order.count / 2].name
        var prepared: [Prepared] = []
        prepared.reserveCapacity(order.count)
        for frame in order {
            guard let file = files.first(where: { $0.lastPathComponent == frame.name }) else {
                return .failure(.unreadable(frame.name))
            }
            guard let plane = prepare(file) else { return .failure(.unreadable(frame.name)) }
            prepared.append(plane)
        }
        let referenceIndex = prepared.count / 2
        let reference = prepared[referenceIndex]
        var placed: [Placed] = []
        var omitted: [String] = []
        for index in prepared.indices {
            let plane = prepared[index]
            if index == referenceIndex {
                placed.append(Placed(
                    url: plane.url,
                    name: plane.name,
                    fit: nil,
                    exposureScale: 1,
                    fullWidth: plane.fullWidth,
                    fullHeight: plane.fullHeight,
                    movingScaleX: Float(reference.matchWidth) / Float(plane.fullWidth),
                    movingScaleY: Float(reference.matchHeight) / Float(plane.fullHeight)
                ))
                continue
            }
            let gray = resample(
                plane.gray,
                width: plane.matchWidth,
                height: plane.matchHeight,
                toWidth: reference.matchWidth,
                toHeight: reference.matchHeight
            )
            guard let found = fit(
                reference: reference.gray,
                moving: gray,
                width: reference.matchWidth,
                height: reference.matchHeight
            ) else {
                omitted.append(plane.name)
                continue
            }
            let scale: Float
            if deghost {
                let warped = warp(
                    gray,
                    width: reference.matchWidth,
                    height: reference.matchHeight,
                    fit: found,
                    intoWidth: reference.matchWidth,
                    intoHeight: reference.matchHeight,
                    movingScaleX: 1,
                    movingScaleY: 1,
                    referenceScaleX: 1,
                    referenceScaleY: 1
                )
                let referenceLinear = reference.gray.map { linear(fromEncoded: $0) }
                let movingLinear = warped.map { $0 < 0 ? Float(-1) : linear(fromEncoded: $0) }
                scale = exposureRatio(reference: referenceLinear, frame: movingLinear, skipNegative: true)
            } else {
                scale = 1
            }
            placed.append(Placed(
                url: plane.url,
                name: plane.name,
                fit: found,
                exposureScale: scale,
                fullWidth: plane.fullWidth,
                fullHeight: plane.fullHeight,
                movingScaleX: Float(reference.matchWidth) / Float(plane.fullWidth),
                movingScaleY: Float(reference.matchHeight) / Float(plane.fullHeight)
            ))
        }
        guard placed.count >= 2 else {
            return .failure(.didNotLineUp(omitted.isEmpty ? prepared.map(\.name) : omitted))
        }
        let referenceScaleX = Float(reference.matchWidth) / Float(reference.fullWidth)
        let referenceScaleY = Float(reference.matchHeight) / Float(reference.fullHeight)
        guard let referenceImage = linearImage(at: reference.url),
              referenceImage.width == reference.fullWidth,
              referenceImage.height == reference.fullHeight else {
            return .failure(.unreadable(reference.name))
        }
        let outWidth = referenceImage.width
        let outHeight = referenceImage.height
        var sumRed = [Float](repeating: 0, count: outWidth * outHeight)
        var sumGreen = [Float](repeating: 0, count: sumRed.count)
        var sumBlue = [Float](repeating: 0, count: sumRed.count)
        var sumWeight = [Float](repeating: 0, count: sumRed.count)
        let referenceLuma = luma(referenceImage)
        for item in placed {
            let image: LinearImage
            if item.url == reference.url {
                image = referenceImage
            } else if let loaded = linearImage(at: item.url) {
                image = loaded
            } else {
                return .failure(.unreadable(item.name))
            }
            blend(
                image: image,
                destinationWidth: outWidth,
                destinationHeight: outHeight,
                fit: item.fit,
                movingScaleX: item.movingScaleX,
                movingScaleY: item.movingScaleY,
                referenceScaleX: referenceScaleX,
                referenceScaleY: referenceScaleY,
                exposureScale: item.exposureScale,
                deghost: deghost && item.fit != nil,
                referenceLuma: referenceLuma,
                sumRed: &sumRed,
                sumGreen: &sumGreen,
                sumBlue: &sumBlue,
                sumWeight: &sumWeight
            )
        }
        for pixel in sumWeight.indices where sumWeight[pixel] > 0 {
            sumRed[pixel] /= sumWeight[pixel]
            sumGreen[pixel] /= sumWeight[pixel]
            sumBlue[pixel] /= sumWeight[pixel]
        }
        guard let merged = image16(
            red: sumRed,
            green: sumGreen,
            blue: sumBlue,
            width: reference.fullWidth,
            height: reference.fullHeight
        ) else {
            return .failure(.cannotWrite)
        }
        let name = fileName(reference: referenceName) { candidate in
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path)
        }
        let url = directory.appendingPathComponent(name)
        var request = ExportRequest.standard(.tiff)
        request.bitDepth = 16
        do {
            try StillExporter.write(merged, request: request, to: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return .failure(.cannotWrite)
        }
        let note = finishedNote(fileName: name, omitted: omitted)
        return .success(Report(fileName: name, omitted: omitted, note: note))
    }

    static func exposureLabel(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        if seconds >= 0.3 {
            return String(format: "%g s", seconds)
        }
        let denom = max(1, Int((1.0 / seconds).rounded()))
        return "1/\(denom) s"
    }

    static func finishedNote(fileName: String, omitted: [String]) -> String {
        let saved = "Merged HDR into \(fileName)."
        guard !omitted.isEmpty else { return saved }
        return saved + " " + leftOut(omitted)
    }

    static func leftOut(_ names: [String]) -> String {
        guard let last = names.last else { return "The photos did not line up." }
        if names.count == 1 {
            return "Left out \(last). It did not line up."
        }
        let head = names.dropLast().joined(separator: ", ")
        return "Left out \(head) and \(last). They did not line up."
    }

    private struct Correspondence {
        var mx: Float
        var my: Float
        var rx: Float
        var ry: Float
    }

    private struct Corner {
        var x: Int
        var y: Int
        var score: Float
    }

    private struct Prepared {
        var url: URL
        var name: String
        var gray: [Float]
        var matchWidth: Int
        var matchHeight: Int
        var fullWidth: Int
        var fullHeight: Int
    }

    private struct Placed {
        var url: URL
        var name: String
        var fit: Fit?
        var exposureScale: Float
        var fullWidth: Int
        var fullHeight: Int
        var movingScaleX: Float
        var movingScaleY: Float
    }

    private struct LinearImage {
        var width: Int
        var height: Int
        var red: [Float]
        var green: [Float]
        var blue: [Float]
    }

    private static func facts(for url: URL) -> FrameFacts? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        return FrameFacts(
            name: url.lastPathComponent,
            exposureTime: exposureTime(exif),
            iso: iso(exif),
            median: medianBrightness(source)
        )
    }

    private static func exposureTime(_ exif: [CFString: Any]?) -> Double? {
        guard let exif else { return nil }
        if let time = number(exif[kCGImagePropertyExifExposureTime]), time > 0 { return time }
        if let apex = number(exif[kCGImagePropertyExifShutterSpeedValue]) {
            let time = pow(2.0, -apex)
            if time > 0, time.isFinite { return time }
        }
        return nil
    }

    private static func iso(_ exif: [CFString: Any]?) -> Double? {
        guard let exif else { return nil }
        if let values = exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let first = values.first, first.doubleValue > 0 {
            return first.doubleValue
        }
        if let values = exif[kCGImagePropertyExifISOSpeedRatings] as? [Double], let first = values.first, first > 0 {
            return first
        }
        if let value = exif[kCGImagePropertyExifISOSpeedRatings] as? NSNumber, value.doubleValue > 0 {
            return value.doubleValue
        }
        if let value = number(exif[kCGImagePropertyExifISOSpeed]), value > 0 {
            return value
        }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String {
            return Double(value.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static func medianBrightness(_ source: CGImageSource) -> Double {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 48,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let field = rgba(image, width: image.width, height: image.height) else { return 0 }
        var samples: [Float] = []
        samples.reserveCapacity(field.count / 4)
        var index = 0
        while index + 3 < field.count {
            let red = Float(field[index]) / 255
            let green = Float(field[index + 1]) / 255
            let blue = Float(field[index + 2]) / 255
            samples.append(0.2126 * red + 0.7152 * green + 0.0722 * blue)
            index += 4
        }
        samples.sort()
        guard !samples.isEmpty else { return 0 }
        return Double(samples[samples.count / 2])
    }

    private static func prepare(_ url: URL) -> Prepared? {
        guard let image = PhotoMerge.loadImage(at: url), image.width > 1, image.height > 1 else { return nil }
        let long = max(image.width, image.height)
        let edge = min(matchEdge, long)
        let scale = Float(edge) / Float(long)
        let width = max(1, Int((Float(image.width) * scale).rounded()))
        let height = max(1, Int((Float(image.height) * scale).rounded()))
        guard let field = rgba(image, width: width, height: height) else { return nil }
        var gray = [Float](repeating: 0, count: width * height)
        for pixel in 0..<(width * height) {
            let offset = pixel * 4
            let red = Float(field[offset]) / 255
            let green = Float(field[offset + 1]) / 255
            let blue = Float(field[offset + 2]) / 255
            gray[pixel] = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        }
        return Prepared(
            url: url,
            name: url.lastPathComponent,
            gray: gray,
            matchWidth: width,
            matchHeight: height,
            fullWidth: image.width,
            fullHeight: image.height
        )
    }

    private static func linearImage(at url: URL) -> LinearImage? {
        guard let image = PhotoMerge.loadImage(at: url), image.width > 1, image.height > 1 else { return nil }
        if image.bitsPerComponent >= 16 {
            return linear16(image)
        }
        guard let field = rgba(image, width: image.width, height: image.height) else { return nil }
        let count = image.width * image.height
        var red = [Float](repeating: 0, count: count)
        var green = [Float](repeating: 0, count: count)
        var blue = [Float](repeating: 0, count: count)
        for pixel in 0..<count {
            let offset = pixel * 4
            let alpha = field[offset + 3]
            var r = Float(field[offset]) / 255
            var g = Float(field[offset + 1]) / 255
            var b = Float(field[offset + 2]) / 255
            if alpha == 0 {
                r = 0
                g = 0
                b = 0
            } else if alpha < 255 {
                let scale = 255 / Float(alpha)
                r *= scale
                g *= scale
                b *= scale
            }
            red[pixel] = linear(fromEncoded: r)
            green[pixel] = linear(fromEncoded: g)
            blue[pixel] = linear(fromEncoded: b)
        }
        return LinearImage(width: image.width, height: image.height, red: red, green: green, blue: blue)
    }

    private static func linear16(_ image: CGImage) -> LinearImage? {
        let width = image.width
        let height = image.height
        var words = [UInt16](repeating: 0, count: width * height * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let context = CGContext(
            data: &words,
            width: width,
            height: height,
            bitsPerComponent: 16,
            bytesPerRow: width * 8,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: info
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let count = width * height
        var red = [Float](repeating: 0, count: count)
        var green = [Float](repeating: 0, count: count)
        var blue = [Float](repeating: 0, count: count)
        for pixel in 0..<count {
            let offset = pixel * 4
            let alpha = words[offset + 3]
            var r = Float(words[offset]) / 65535
            var g = Float(words[offset + 1]) / 65535
            var b = Float(words[offset + 2]) / 65535
            if alpha == 0 {
                r = 0
                g = 0
                b = 0
            } else if alpha < 65535 {
                let scale = 65535 / Float(alpha)
                r *= scale
                g *= scale
                b *= scale
            }
            red[pixel] = linear(fromEncoded: r)
            green[pixel] = linear(fromEncoded: g)
            blue[pixel] = linear(fromEncoded: b)
        }
        return LinearImage(width: width, height: height, red: red, green: green, blue: blue)
    }

    private static func luma(_ image: LinearImage) -> [Float] {
        var samples = [Float](repeating: 0, count: image.red.count)
        for pixel in samples.indices {
            samples[pixel] = 0.2126 * image.red[pixel] + 0.7152 * image.green[pixel] + 0.0722 * image.blue[pixel]
        }
        return samples
    }

    private static func blend(
        image: LinearImage,
        destinationWidth: Int,
        destinationHeight: Int,
        fit: Fit?,
        movingScaleX: Float,
        movingScaleY: Float,
        referenceScaleX: Float,
        referenceScaleY: Float,
        exposureScale: Float,
        deghost: Bool,
        referenceLuma: [Float],
        sumRed: inout [Float],
        sumGreen: inout [Float],
        sumBlue: inout [Float],
        sumWeight: inout [Float]
    ) {
        let red: [Float]
        let green: [Float]
        let blue: [Float]
        if let fit {
            red = warp(
                image.red, width: image.width, height: image.height, fit: fit,
                intoWidth: destinationWidth, intoHeight: destinationHeight,
                movingScaleX: movingScaleX, movingScaleY: movingScaleY,
                referenceScaleX: referenceScaleX, referenceScaleY: referenceScaleY
            )
            green = warp(
                image.green, width: image.width, height: image.height, fit: fit,
                intoWidth: destinationWidth, intoHeight: destinationHeight,
                movingScaleX: movingScaleX, movingScaleY: movingScaleY,
                referenceScaleX: referenceScaleX, referenceScaleY: referenceScaleY
            )
            blue = warp(
                image.blue, width: image.width, height: image.height, fit: fit,
                intoWidth: destinationWidth, intoHeight: destinationHeight,
                movingScaleX: movingScaleX, movingScaleY: movingScaleY,
                referenceScaleX: referenceScaleX, referenceScaleY: referenceScaleY
            )
        } else if image.width == destinationWidth, image.height == destinationHeight {
            red = image.red
            green = image.green
            blue = image.blue
        } else {
            return
        }
        guard red.count == sumRed.count else { return }
        for pixel in red.indices {
            let r = red[pixel]
            let g = green[pixel]
            let b = blue[pixel]
            if r < 0 || g < 0 || b < 0 { continue }
            let sampleLuma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            if deghost, pixel < referenceLuma.count,
               isGhost(frame: sampleLuma, reference: referenceLuma[pixel], scale: exposureScale) {
                continue
            }
            let weight = exposureWeight(sampleLuma)
            sumRed[pixel] += r * weight
            sumGreen[pixel] += g * weight
            sumBlue[pixel] += b * weight
            sumWeight[pixel] += weight
        }
    }

    private static func image16(red: [Float], green: [Float], blue: [Float], width: Int, height: Int) -> CGImage? {
        guard red.count == width * height, green.count == red.count, blue.count == red.count else { return nil }
        var words = [UInt16](repeating: 0, count: width * height * 4)
        for pixel in red.indices {
            let offset = pixel * 4
            words[offset] = quantize(red[pixel])
            words[offset + 1] = quantize(green[pixel])
            words[offset + 2] = quantize(blue[pixel])
            words[offset + 3] = 65535
        }
        let data = words.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 64,
            bytesPerRow: width * 8,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: info),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private static func quantize(_ linear: Float) -> UInt16 {
        let encoded = min(max(encoded(fromLinear: linear), 0), 1)
        return UInt16((encoded * 65535).rounded())
    }

    private static func rgba(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = width == image.width && height == image.height ? .none : .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    private static func exposureRatio(reference: [Float], frame: [Float], skipNegative: Bool = false) -> Float {
        guard reference.count == frame.count, !reference.isEmpty else { return 1 }
        var samples: [Float] = []
        let step = max(1, reference.count / 3000)
        var index = 0
        while index < reference.count {
            let ref = reference[index]
            let sample = frame[index]
            if !(skipNegative && sample < 0), ref > 0.05, ref < 0.75, sample > 0.05, sample < 0.75 {
                samples.append(ref / sample)
            }
            index += step
        }
        guard !samples.isEmpty else { return 1 }
        samples.sort()
        return samples[samples.count / 2]
    }

    private static func coarseShift(
        reference: [Float],
        moving: [Float],
        width: Int,
        height: Int
    ) -> (Int, Int) {
        let factor = max(1, max(width, height) / 40)
        let coarseWidth = max(1, width / factor)
        let coarseHeight = max(1, height / factor)
        let ref = box(reference, width, height, factor, coarseWidth, coarseHeight)
        let mov = box(moving, width, height, factor, coarseWidth, coarseHeight)
        let radius = 6
        var bestDX = 0
        var bestDY = 0
        var best = Float.greatestFiniteMagnitude
        let need = max(1, (coarseWidth * coarseHeight) / 3)
        for dy in -radius...radius {
            for dx in -radius...radius {
                var sad: Float = 0
                var seen = 0
                for y in 0..<coarseHeight {
                    let sourceY = y - dy
                    if sourceY < 0 || sourceY >= coarseHeight { continue }
                    for x in 0..<coarseWidth {
                        let sourceX = x - dx
                        if sourceX < 0 || sourceX >= coarseWidth { continue }
                        sad += abs(ref[y * coarseWidth + x] - mov[sourceY * coarseWidth + sourceX])
                        seen += 1
                    }
                }
                guard seen >= need else { continue }
                let mean = sad / Float(seen)
                if mean < best {
                    best = mean
                    bestDX = dx
                    bestDY = dy
                }
            }
        }
        return (bestDX * factor, bestDY * factor)
    }

    private static func box(
        _ source: [Float],
        _ width: Int,
        _ height: Int,
        _ factor: Int,
        _ coarseWidth: Int,
        _ coarseHeight: Int
    ) -> [Float] {
        var out = [Float](repeating: 0, count: coarseWidth * coarseHeight)
        for y in 0..<coarseHeight {
            for x in 0..<coarseWidth {
                var sum: Float = 0
                var seen: Float = 0
                for oy in 0..<factor {
                    let sy = y * factor + oy
                    if sy >= height { continue }
                    for ox in 0..<factor {
                        let sx = x * factor + ox
                        if sx >= width { continue }
                        sum += source[sy * width + sx]
                        seen += 1
                    }
                }
                out[y * coarseWidth + x] = seen > 0 ? sum / seen : 0
            }
        }
        return out
    }

    private static func corners(gray: [Float], width: Int, height: Int) -> [Corner] {
        var gradientX = [Float](repeating: 0, count: width * height)
        var gradientY = [Float](repeating: 0, count: width * height)
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let index = y * width + x
                gradientX[index] = gray[index + 1] - gray[index - 1]
                gradientY[index] = gray[index + width] - gray[index - width]
            }
        }
        // The match window cannot use the outer band, and a hard border there
        // would otherwise take every corner slot.
        let margin = 15
        guard width > margin * 2 + 8, height > margin * 2 + 8 else { return [] }
        var response = [Float](repeating: 0, count: width * height)
        var peak: Float = 0
        for y in 2..<(height - 2) {
            for x in 2..<(width - 2) {
                var xx: Float = 0
                var yy: Float = 0
                var xy: Float = 0
                for oy in -1...1 {
                    for ox in -1...1 {
                        let index = (y + oy) * width + (x + ox)
                        let gx = gradientX[index]
                        let gy = gradientY[index]
                        xx += gx * gx
                        yy += gy * gy
                        xy += gx * gy
                    }
                }
                let score = xx * yy - xy * xy - 0.04 * (xx + yy) * (xx + yy)
                response[y * width + x] = score
                if x >= margin, y >= margin, x < width - margin, y < height - margin, score > peak {
                    peak = score
                }
            }
        }
        guard peak > 1e-8 else { return [] }
        let floor = peak * 0.08
        var candidates: [Corner] = []
        for y in margin..<(height - margin) {
            for x in margin..<(width - margin) {
                let score = response[y * width + x]
                guard score >= floor, isLocalMax(response, width: width, x: x, y: y) else { continue }
                candidates.append(Corner(x: x, y: y, score: score))
            }
        }
        candidates.sort { $0.score > $1.score }
        var picked: [Corner] = []
        for corner in candidates {
            let crowded = picked.contains { abs($0.x - corner.x) < 8 && abs($0.y - corner.y) < 8 }
            if crowded { continue }
            picked.append(corner)
            if picked.count == 48 { break }
        }
        return picked
    }

    private static func isLocalMax(_ response: [Float], width: Int, x: Int, y: Int) -> Bool {
        let score = response[y * width + x]
        for oy in -2...2 {
            for ox in -2...2 {
                if response[(y + oy) * width + (x + ox)] > score { return false }
            }
        }
        return true
    }

    private static func match(
        corner: Corner,
        moving: [Float],
        reference: [Float],
        width: Int,
        height: Int,
        coarseX: Int,
        coarseY: Int
    ) -> Correspondence? {
        let patch = 5
        let search = 10
        let margin = patch + search
        guard corner.x >= margin, corner.y >= margin, corner.x < width - margin, corner.y < height - margin else {
            return nil
        }
        let centerX = corner.x + coarseX
        let centerY = corner.y + coarseY
        guard centerX >= margin, centerY >= margin, centerX < width - margin, centerY < height - margin else {
            return nil
        }
        var best = Float(-1)
        var bestX = centerX
        var bestY = centerY
        for oy in -search...search {
            for ox in -search...search {
                let x = centerX + ox
                let y = centerY + oy
                let score = ncc(
                    moving, corner.x, corner.y, width,
                    reference, x, y, width,
                    radius: patch
                )
                if score > best {
                    best = score
                    bestX = x
                    bestY = y
                }
            }
        }
        guard best >= 0.62 else { return nil }
        return Correspondence(
            mx: Float(corner.x),
            my: Float(corner.y),
            rx: Float(bestX),
            ry: Float(bestY)
        )
    }

    private static func ncc(
        _ moving: [Float], _ mx: Int, _ my: Int, _ width: Int,
        _ reference: [Float], _ rx: Int, _ ry: Int, _ referenceWidth: Int,
        radius: Int
    ) -> Float {
        let side = radius * 2 + 1
        var sumMoving: Float = 0
        var sumReference: Float = 0
        for oy in -radius...radius {
            for ox in -radius...radius {
                sumMoving += moving[(my + oy) * width + (mx + ox)]
                sumReference += reference[(ry + oy) * referenceWidth + (rx + ox)]
            }
        }
        let count = Float(side * side)
        let meanMoving = sumMoving / count
        let meanReference = sumReference / count
        var dot: Float = 0
        var movingEnergy: Float = 0
        var referenceEnergy: Float = 0
        for oy in -radius...radius {
            for ox in -radius...radius {
                let left = moving[(my + oy) * width + (mx + ox)] - meanMoving
                let right = reference[(ry + oy) * referenceWidth + (rx + ox)] - meanReference
                dot += left * right
                movingEnergy += left * left
                referenceEnergy += right * right
            }
        }
        let denom = sqrt(movingEnergy * referenceEnergy)
        if denom < 1e-6 { return -1 }
        return dot / denom
    }

    /// Two point pairs fix a rotation and a shift. A large scale change is rejected.
    private static func model(_ first: Correspondence, _ second: Correspondence) -> Fit? {
        let movingX = second.mx - first.mx
        let movingY = second.my - first.my
        let referenceX = second.rx - first.rx
        let referenceY = second.ry - first.ry
        let movingLength = hypot(movingX, movingY)
        let referenceLength = hypot(referenceX, referenceY)
        guard movingLength >= 12, referenceLength >= 12 else { return nil }
        let ratio = referenceLength / movingLength
        guard ratio > 0.85, ratio < 1.18 else { return nil }
        let radians = atan2(referenceY, referenceX) - atan2(movingY, movingX)
        var wrapped = radians
        if wrapped > Float.pi { wrapped -= 2 * Float.pi }
        if wrapped < -Float.pi { wrapped += 2 * Float.pi }
        guard abs(wrapped) <= 0.18 else { return nil }
        let cosine = cos(wrapped)
        let sine = sin(wrapped)
        let tx = first.rx - (cosine * first.mx - sine * first.my)
        let ty = first.ry - (sine * first.mx + cosine * first.my)
        return Fit(tx: tx, ty: ty, radians: wrapped)
    }

    private static func inlierIndexes(_ matches: [Correspondence], fit: Fit) -> [Int] {
        let cosine = cos(fit.radians)
        let sine = sin(fit.radians)
        var indexes: [Int] = []
        for (index, match) in matches.enumerated() {
            let x = cosine * match.mx - sine * match.my + fit.tx
            let y = sine * match.mx + cosine * match.my + fit.ty
            if hypot(x - match.rx, y - match.ry) <= 2.5 {
                indexes.append(index)
            }
        }
        return indexes
    }

    /// Rotation and shift that best carry the inliers onto the reference.
    private static func kabsch(_ matches: [Correspondence], indexes: [Int]) -> Fit {
        var movingX: Float = 0
        var movingY: Float = 0
        var referenceX: Float = 0
        var referenceY: Float = 0
        for index in indexes {
            movingX += matches[index].mx
            movingY += matches[index].my
            referenceX += matches[index].rx
            referenceY += matches[index].ry
        }
        let count = Float(indexes.count)
        movingX /= count
        movingY /= count
        referenceX /= count
        referenceY /= count
        var parallel: Float = 0
        var cross: Float = 0
        for index in indexes {
            let mx = matches[index].mx - movingX
            let my = matches[index].my - movingY
            let rx = matches[index].rx - referenceX
            let ry = matches[index].ry - referenceY
            parallel += mx * rx + my * ry
            cross += mx * ry - my * rx
        }
        let radians = atan2(cross, parallel)
        let cosine = cos(radians)
        let sine = sin(radians)
        let tx = referenceX - (cosine * movingX - sine * movingY)
        let ty = referenceY - (sine * movingX + cosine * movingY)
        return Fit(tx: tx, ty: ty, radians: radians)
    }

    private static func resample(
        _ source: [Float],
        width: Int,
        height: Int,
        toWidth: Int,
        toHeight: Int
    ) -> [Float] {
        if width == toWidth, height == toHeight { return source }
        var dest = [Float](repeating: 0, count: toWidth * toHeight)
        guard width > 1, height > 1, toWidth > 1, toHeight > 1 else { return dest }
        for y in 0..<toHeight {
            let srcY = Float(y) * Float(height - 1) / Float(toHeight - 1)
            for x in 0..<toWidth {
                let srcX = Float(x) * Float(width - 1) / Float(toWidth - 1)
                dest[y * toWidth + x] = sample(source, width, height, srcX, srcY) ?? 0
            }
        }
        return dest
    }

    private static func sample(_ plane: [Float], _ width: Int, _ height: Int, _ x: Float, _ y: Float) -> Float? {
        if x < 0 || y < 0 || x > Float(width - 1) || y > Float(height - 1) { return nil }
        let x0 = Int(x)
        let y0 = Int(y)
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        let fx = x - Float(x0)
        let fy = y - Float(y0)
        let top = plane[y0 * width + x0] + (plane[y0 * width + x1] - plane[y0 * width + x0]) * fx
        let bottom = plane[y1 * width + x0] + (plane[y1 * width + x1] - plane[y1 * width + x0]) * fx
        return top + (bottom - top) * fy
    }
}

nonisolated enum HDRMergeFailure: Error, Equatable, Sendable {
    case wrongCount(Int, String)
    case unreadable(String)
    case samePhoto
    case differentFolders
    case cannotWrite
    case didNotLineUp([String])

    var message: String {
        switch self {
        case .wrongCount(_, let reason):
            return reason
        case .unreadable(let name):
            return "\(name) could not be read."
        case .samePhoto:
            return "Select different photos."
        case .differentFolders:
            return "Select photos in the same folder."
        case .cannotWrite:
            return "The merged TIFF could not be saved."
        case .didNotLineUp(let names):
            return HDRMerge.leftOut(names)
        }
    }
}
