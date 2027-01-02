import CoreGraphics
import Foundation
import ImageIO

/// Stitches 2 to 12 stills into one TIFF. The photos stay in the order they were
/// selected. The first is the start of the sweep. Each later photo is lined up
/// on the one before it by matching small features, then a similarity: one
/// scale, a small turn, and a shift. A frame that would have to be sheared is
/// left out. The blend feathers the seam. Only one full photograph is held
/// while the picture is built.
nonisolated enum PanoramaMerge {
    static let minimumCount = 2
    static let maximumCount = 12
    static let matchEdge = 420

    struct Report: Sendable, Equatable {
        var fileName: String
        var omitted: [String]
        var note: String
    }

    /// Maps a point in the moving picture onto the reference. Y grows downward.
    /// `m` is a 3×3 matrix, row by row. A panorama placement uses one scale, a turn, and a shift.
    struct Map: Sendable, Equatable {
        var m: [Float]

        static let identity = Map(m: [1, 0, 0, 0, 1, 0, 0, 0, 1])

        func point(x: Float, y: Float) -> (Float, Float)? {
            guard m.count == 9 else { return nil }
            let w = m[6] * x + m[7] * y + m[8]
            if abs(w) < 1e-5 { return nil }
            return ((m[0] * x + m[1] * y + m[2]) / w, (m[3] * x + m[4] * y + m[5]) / w)
        }

        /// `self` maps an intermediate point into the destination.
        /// `local` maps the source into that intermediate. The result maps the source.
        func composed(after local: Map) -> Map? {
            guard m.count == 9, local.m.count == 9 else { return nil }
            var out = [Float](repeating: 0, count: 9)
            for row in 0..<3 {
                for col in 0..<3 {
                    var sum: Float = 0
                    for k in 0..<3 {
                        sum += m[row * 3 + k] * local.m[k * 3 + col]
                    }
                    out[row * 3 + col] = sum
                }
            }
            return Map(m: out).normalized()
        }

        /// Moves the mapped picture by `dx` and `dy` in destination pixels.
        func translated(dx: Float, dy: Float) -> Map {
            guard m.count == 9 else { return self }
            var next = m
            next[0] += dx * m[6]
            next[1] += dx * m[7]
            next[2] += dx * m[8]
            next[3] += dy * m[6]
            next[4] += dy * m[7]
            next[5] += dy * m[8]
            return Map(m: next)
        }

        func normalized() -> Map {
            guard m.count == 9 else { return self }
            let scale = abs(m[8]) > 1e-8 ? m[8] : (m.max { abs($0) < abs($1) } ?? 1)
            guard abs(scale) > 1e-8 else { return self }
            return Map(m: m.map { $0 / scale })
        }

        func inverted() -> Map? {
            guard m.count == 9 else { return nil }
            let a = m.map(Double.init)
            let c00 = a[4] * a[8] - a[5] * a[7]
            let c01 = a[5] * a[6] - a[3] * a[8]
            let c02 = a[3] * a[7] - a[4] * a[6]
            let c10 = a[2] * a[7] - a[1] * a[8]
            let c11 = a[0] * a[8] - a[2] * a[6]
            let c12 = a[1] * a[6] - a[0] * a[7]
            let c20 = a[1] * a[5] - a[2] * a[4]
            let c21 = a[2] * a[3] - a[0] * a[5]
            let c22 = a[0] * a[4] - a[1] * a[3]
            let det = a[0] * c00 + a[1] * c01 + a[2] * c02
            if abs(det) < 1e-12 { return nil }
            let inv = 1 / det
            return Map(m: [
                Float(c00 * inv), Float(c10 * inv), Float(c20 * inv),
                Float(c01 * inv), Float(c11 * inv), Float(c21 * inv),
                Float(c02 * inv), Float(c12 * inv), Float(c22 * inv),
            ]).normalized()
        }
    }

    /// One feature pair. The moving point lands on the reference point.
    struct Correspondence: Sendable, Equatable {
        var mx: Float
        var my: Float
        var rx: Float
        var ry: Float
    }

    static func allows(_ count: Int) -> Bool {
        count >= minimumCount && count <= maximumCount
    }

    /// Nil when this many stills can be merged.
    static func refusal(count: Int) -> String? {
        if allows(count) { return nil }
        if count == 0 { return "Select 2 to 12 photos." }
        let noun = count == 1 ? "photo is" : "photos are"
        return "Select 2 to 12 photos. \(count) \(noun) selected."
    }

    /// The line under Panorama merge. Names follow the selection.
    static func status(names: [String]) -> String {
        if let reason = refusal(count: names.count) { return reason }
        guard let start = names.first else { return "Select 2 to 12 photos." }
        if names.count == 2, let next = names.last {
            return "Start: \(start). Then \(next)."
        }
        return "Start: \(start). \(names.count) photos in the order selected."
    }

    /// `Pano-stem.tiff`, then `Pano-stem-2.tiff` when that name is taken.
    static func fileName(reference: String, taken: (String) -> Bool) -> String {
        var stem = (reference as NSString).deletingPathExtension
        if stem.isEmpty { stem = "Photo" }
        if stem.count > 180 { stem = String(stem.prefix(180)) }
        let base = "Pano-\(stem)"
        for number in 1..<1000 {
            let name = number == 1 ? "\(base).tiff" : "\(base)-\(number).tiff"
            if !taken(name) { return name }
        }
        return "\(base)-1000.tiff"
    }

    static func finishedNote(fileName: String, placed: Int, omitted: [String]) -> String {
        let photos = placed == 1 ? "1 photo" : "\(placed) photos"
        let saved = "Merged \(photos) into \(fileName)."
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

    /// Similarity that carries `moving` onto `reference`. Nil when the pictures do not share a placement that agrees.
    static func fit(
        reference: [Float],
        referenceWidth: Int,
        referenceHeight: Int,
        moving: [Float],
        movingWidth: Int,
        movingHeight: Int
    ) -> Map? {
        let referenceCount = referenceWidth * referenceHeight
        let movingCount = movingWidth * movingHeight
        guard referenceWidth >= 48, referenceHeight >= 48, movingWidth >= 48, movingHeight >= 48,
              reference.count == referenceCount, moving.count == movingCount else { return nil }
        let scales: [Float] = [1, 0.92, 1.09, 0.84, 1.18]
        var best: (map: Map, score: Int, scaleDistance: Float)?
        for scale in scales {
            let scaledWidth = max(48, Int((Float(movingWidth) * scale).rounded()))
            let scaledHeight = max(48, Int((Float(movingHeight) * scale).rounded()))
            let scaled: [Float]
            if scale == 1 {
                scaled = moving
            } else {
                scaled = resample(moving, width: movingWidth, height: movingHeight, toWidth: scaledWidth, toHeight: scaledHeight)
            }
            let pairs = correspondences(
                reference: reference,
                referenceWidth: referenceWidth,
                referenceHeight: referenceHeight,
                moving: scaled,
                movingWidth: scaledWidth,
                movingHeight: scaledHeight
            )
            let sx = Float(scaledWidth) / Float(movingWidth)
            let sy = Float(scaledHeight) / Float(movingHeight)
            guard sx > 0, sy > 0 else { continue }
            let converted = pairs.map {
                Correspondence(mx: $0.mx / sx, my: $0.my / sy, rx: $0.rx, ry: $0.ry)
            }
            guard let found = map(matching: converted) else { continue }
            guard sweeps(
                found,
                movingWidth: movingWidth,
                movingHeight: movingHeight,
                referenceWidth: referenceWidth,
                referenceHeight: referenceHeight
            ) else { continue }
            guard overlaps(
                found,
                movingWidth: movingWidth,
                movingHeight: movingHeight,
                referenceWidth: referenceWidth,
                referenceHeight: referenceHeight
            ) else { continue }
            let score = inlierIndexes(converted, map: found).count
            let distance = abs(scale - 1)
            let better: Bool
            if let best {
                better = score > best.score + 1 || (score >= best.score && distance < best.scaleDistance)
            } else {
                better = true
            }
            if better {
                best = (found, score, distance)
            }
            if scale == 1, score >= 18 { break }
        }
        guard let best else { return nil }
        return best.map
    }

    /// Similarity from feature pairs, in the same pixel space as those pairs.
    /// The result turns, scales evenly, and shifts. It does not shear.
    static func map(matching pairs: [Correspondence]) -> Map? {
        guard pairs.count >= 6 else { return nil }
        var bestMap: Map?
        var bestInliers: [Int] = []
        for i in 0..<(pairs.count - 1) {
            for j in (i + 1)..<pairs.count {
                let a = pairs[i]
                let b = pairs[j]
                if hypot(a.mx - b.mx, a.my - b.my) < 12 { continue }
                if hypot(a.rx - b.rx, a.ry - b.ry) < 12 { continue }
                guard let candidate = similarity(from: [a, b]) else { continue }
                let inliers = inlierIndexes(pairs, map: candidate)
                if inliers.count > bestInliers.count {
                    bestMap = candidate
                    bestInliers = inliers
                }
            }
        }
        guard let bestMap, accepted(bestInliers, among: pairs) else { return nil }
        let chosen = pairsAt(pairs, bestInliers)
        guard let refined = similarity(from: chosen) else { return bestMap }
        let refinedInliers = inlierIndexes(pairs, map: refined)
        if accepted(refinedInliers, among: pairs) {
            return refined
        }
        return bestMap
    }

    /// Match-pixel placement, rewritten in full photo pixels.
    static func fullMap(
        _ match: Map,
        movingFullWidth: Int,
        movingFullHeight: Int,
        movingMatchWidth: Int,
        movingMatchHeight: Int,
        referenceFullWidth: Int,
        referenceFullHeight: Int,
        referenceMatchWidth: Int,
        referenceMatchHeight: Int
    ) -> Map? {
        guard movingFullWidth > 1, movingFullHeight > 1, referenceFullWidth > 1, referenceFullHeight > 1,
              movingMatchWidth > 0, movingMatchHeight > 0, referenceMatchWidth > 0, referenceMatchHeight > 0 else {
            return nil
        }
        let smx = Float(movingMatchWidth) / Float(movingFullWidth)
        let smy = Float(movingMatchHeight) / Float(movingFullHeight)
        let srx = Float(referenceMatchWidth) / Float(referenceFullWidth)
        let sry = Float(referenceMatchHeight) / Float(referenceFullHeight)
        guard smx > 0, smy > 0, srx > 0, sry > 0 else { return nil }
        let toMatch = Map(m: [smx, 0, 0, 0, smy, 0, 0, 0, 1])
        let fromMatch = Map(m: [1 / srx, 0, 0, 0, 1 / sry, 0, 0, 0, 1])
        return fromMatch.composed(after: match)?.composed(after: toMatch)
    }

    /// Writes the TIFF beside the stills. The originals stay.
    static func perform(files: [URL], directory: URL) -> Result<Report, PanoramaMergeFailure> {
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
            guard path.deletingLastPathComponent() == folder else { return .failure(.differentFolders) }
            guard seen.insert(path.path).inserted else { return .failure(.samePhoto) }
        }
        var prepared: [Prepared] = []
        prepared.reserveCapacity(files.count)
        for file in files {
            guard let plane = prepare(file) else { return .failure(.unreadable(file.lastPathComponent)) }
            prepared.append(plane)
        }
        guard let anchor = prepared.first else { return .failure(.cannotWrite) }
        var placed: [Placed] = [Placed(plane: anchor, toAnchor: .identity, gain: 1)]
        var omitted: [String] = []
        for plane in prepared.dropFirst() {
            var attached = false
            let bases = placed.count > 1 ? [placed[placed.count - 1], placed[0]] : [placed[0]]
            for base in bases where !attached {
                guard let matchMap = fit(
                    reference: base.plane.gray,
                    referenceWidth: base.plane.matchWidth,
                    referenceHeight: base.plane.matchHeight,
                    moving: plane.gray,
                    movingWidth: plane.matchWidth,
                    movingHeight: plane.matchHeight
                ) else { continue }
                guard let toBase = fullMap(
                    matchMap,
                    movingFullWidth: plane.fullWidth,
                    movingFullHeight: plane.fullHeight,
                    movingMatchWidth: plane.matchWidth,
                    movingMatchHeight: plane.matchHeight,
                    referenceFullWidth: base.plane.fullWidth,
                    referenceFullHeight: base.plane.fullHeight,
                    referenceMatchWidth: base.plane.matchWidth,
                    referenceMatchHeight: base.plane.matchHeight
                ), let toAnchor = base.toAnchor.composed(after: toBase) else { continue }
                let gain = base.gain * pairGain(
                    reference: base.plane.gray,
                    referenceWidth: base.plane.matchWidth,
                    referenceHeight: base.plane.matchHeight,
                    moving: plane.gray,
                    movingWidth: plane.matchWidth,
                    movingHeight: plane.matchHeight,
                    map: matchMap
                )
                placed.append(Placed(plane: plane, toAnchor: toAnchor, gain: gain))
                attached = true
            }
            if !attached { omitted.append(plane.name) }
        }
        guard placed.count >= 2 else {
            return .failure(.didNotLineUp(omitted.isEmpty ? prepared.map(\.name) : omitted))
        }
        let leveled = straighten(placed)
        guard let canvas = canvas(for: leveled) else { return .failure(.cannotWrite) }
        guard let merged = paint(leveled, canvas: canvas) else { return .failure(.cannotWrite) }
        guard let image = image8(red: merged.red, green: merged.green, blue: merged.blue, width: merged.width, height: merged.height) else {
            return .failure(.cannotWrite)
        }
        let name = fileName(reference: anchor.name) { candidate in
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path)
        }
        let url = directory.appendingPathComponent(name)
        var request = ExportRequest.standard(.tiff)
        request.bitDepth = 8
        do {
            try StillExporter.write(image, request: request, to: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return .failure(.cannotWrite)
        }
        let note = finishedNote(fileName: name, placed: placed.count, omitted: omitted)
        return .success(Report(fileName: name, omitted: omitted, note: note))
    }

    private struct Feature {
        var x: Float
        var y: Float
        var values: [Float]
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
        var plane: Prepared
        var toAnchor: Map
        var gain: Float
    }

    private struct Canvas {
        var width: Int
        var height: Int
        var maps: [Map]
    }

    private struct Painted {
        var red: [Float]
        var green: [Float]
        var blue: [Float]
        var width: Int
        var height: Int
    }

    private static func prepare(_ url: URL) -> Prepared? {
        guard let image = PhotoMerge.loadImage(at: url), image.width > 1, image.height > 1 else { return nil }
        let size = matchSize(fullWidth: image.width, fullHeight: image.height)
        guard let gray = grayPlane(image, width: size.0, height: size.1) else { return nil }
        return Prepared(
            url: url,
            name: url.lastPathComponent,
            gray: gray,
            matchWidth: size.0,
            matchHeight: size.1,
            fullWidth: image.width,
            fullHeight: image.height
        )
    }

    private static func matchSize(fullWidth: Int, fullHeight: Int) -> (Int, Int) {
        let long = max(fullWidth, fullHeight)
        guard long > matchEdge else { return (max(fullWidth, 1), max(fullHeight, 1)) }
        let scale = Float(matchEdge) / Float(long)
        return (
            max(1, Int((Float(fullWidth) * scale).rounded())),
            max(1, Int((Float(fullHeight) * scale).rounded()))
        )
    }

    private static func canvas(for placed: [Placed]) -> Canvas? {
        var minX = Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        for item in placed {
            let width = Float(item.plane.fullWidth - 1)
            let height = Float(item.plane.fullHeight - 1)
            let corners = [(Float(0), Float(0)), (width, Float(0)), (Float(0), height), (width, height)]
            for corner in corners {
                guard let point = item.toAnchor.point(x: corner.0, y: corner.1) else { return nil }
                minX = min(minX, point.0)
                minY = min(minY, point.1)
                maxX = max(maxX, point.0)
                maxY = max(maxY, point.1)
            }
        }
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return nil }
        let originX = floor(minX)
        let originY = floor(minY)
        var width = Int(ceil(maxX - originX)) + 1
        var height = Int(ceil(maxY - originY)) + 1
        guard width > 1, height > 1, width < 100_000, height < 100_000 else { return nil }
        var maps = placed.map { $0.toAnchor.translated(dx: -originX, dy: -originY) }
        let long = max(width, height)
        let pixels = Int64(width) * Int64(height)
        var shrink: Float = 1
        if long > 12_000 { shrink = min(shrink, 12_000 / Float(long)) }
        if pixels > 36_000_000 {
            shrink = min(shrink, sqrt(36_000_000 / Float(pixels)))
        }
        if shrink < 0.999 {
            width = max(1, Int((Float(width) * shrink).rounded(.down)))
            height = max(1, Int((Float(height) * shrink).rounded(.down)))
            maps = maps.map { item in
                var next = item.m
                for index in 0..<6 { next[index] *= shrink }
                return Map(m: next).normalized()
            }
        }
        guard width > 1, height > 1, width <= 12_000, height <= 12_000 else { return nil }
        return Canvas(width: width, height: height, maps: maps)
    }

    private static func paint(_ placed: [Placed], canvas: Canvas) -> Painted? {
        let count = canvas.width * canvas.height
        guard count > 0, canvas.maps.count == placed.count else { return nil }
        var sumRed = [Float](repeating: 0, count: count)
        var sumGreen = [Float](repeating: 0, count: count)
        var sumBlue = [Float](repeating: 0, count: count)
        var sumWeight = [Float](repeating: 0, count: count)
        for (index, item) in placed.enumerated() {
            guard let inverse = canvas.maps[index].inverted(),
                  let field = rgba(at: item.plane.url, width: item.plane.fullWidth, height: item.plane.fullHeight) else {
                return nil
            }
            let sourceWidth = item.plane.fullWidth
            let sourceHeight = item.plane.fullHeight
            for y in 0..<canvas.height {
                let row = y * canvas.width
                for x in 0..<canvas.width {
                    guard let source = inverse.point(x: Float(x), y: Float(y)) else { continue }
                    let sx = source.0
                    let sy = source.1
                    guard sx >= 0, sy >= 0, sx <= Float(sourceWidth - 1), sy <= Float(sourceHeight - 1) else { continue }
                    let edgeX = min(sx + 1, Float(sourceWidth) - sx)
                    let edgeY = min(sy + 1, Float(sourceHeight) - sy)
                    let weight = min(edgeX, edgeY)
                    guard weight > 0 else { continue }
                    guard let sample = sampleRGB(field, sourceWidth, sourceHeight, sx, sy) else { continue }
                    let gain = item.gain
                    let pixel = row + x
                    let share = gain * weight
                    sumRed[pixel] += HDRMerge.linear(fromEncoded: sample.0) * share
                    sumGreen[pixel] += HDRMerge.linear(fromEncoded: sample.1) * share
                    sumBlue[pixel] += HDRMerge.linear(fromEncoded: sample.2) * share
                    sumWeight[pixel] += weight
                }
            }
        }
        var minX = canvas.width
        var minY = canvas.height
        var maxX = -1
        var maxY = -1
        for y in 0..<canvas.height {
            for x in 0..<canvas.width where sumWeight[y * canvas.width + x] > 0 {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let cropped = insetSparse(
            minX: minX,
            minY: minY,
            maxX: maxX,
            maxY: maxY,
            canvasWidth: canvas.width,
            weight: sumWeight
        )
        minX = cropped.0
        minY = cropped.1
        maxX = cropped.2
        maxY = cropped.3
        let width = maxX - minX + 1
        let height = maxY - minY + 1
        var red = [Float](repeating: 0, count: width * height)
        var green = [Float](repeating: 0, count: width * height)
        var blue = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let source = (y + minY) * canvas.width + (x + minX)
                let dest = y * width + x
                let weight = sumWeight[source]
                guard weight > 0 else { continue }
                red[dest] = HDRMerge.encoded(fromLinear: sumRed[source] / weight)
                green[dest] = HDRMerge.encoded(fromLinear: sumGreen[source] / weight)
                blue[dest] = HDRMerge.encoded(fromLinear: sumBlue[source] / weight)
            }
        }
        return Painted(red: red, green: green, blue: blue, width: width, height: height)
    }

    private static func pairGain(
        reference: [Float],
        referenceWidth: Int,
        referenceHeight: Int,
        moving: [Float],
        movingWidth: Int,
        movingHeight: Int,
        map: Map
    ) -> Float {
        var ratios: [Float] = []
        let stepX = max(1, movingWidth / 24)
        let stepY = max(1, movingHeight / 24)
        var y = 0
        while y < movingHeight {
            var x = 0
            while x < movingWidth {
                let sample = HDRMerge.linear(fromEncoded: moving[y * movingWidth + x])
                if sample > 0.02, let point = map.point(x: Float(x), y: Float(y)),
                   let otherEncoded = sampleGray(reference, referenceWidth, referenceHeight, point.0, point.1) {
                    let other = HDRMerge.linear(fromEncoded: otherEncoded)
                    if other > 0.02 {
                        ratios.append(min(max(other / sample, 0.5), 2))
                    }
                }
                x += stepX
            }
            y += stepY
        }
        guard ratios.count >= 12 else { return 1 }
        ratios.sort()
        return ratios[ratios.count / 2]
    }

    private static func overlaps(
        _ map: Map,
        movingWidth: Int,
        movingHeight: Int,
        referenceWidth: Int,
        referenceHeight: Int
    ) -> Bool {
        let width = Float(movingWidth - 1)
        let height = Float(movingHeight - 1)
        let corners = [(Float(0), Float(0)), (width, Float(0)), (Float(0), height), (width, height)]
        var minX = Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        for corner in corners {
            guard let point = map.point(x: corner.0, y: corner.1) else { return false }
            minX = min(minX, point.0)
            minY = min(minY, point.1)
            maxX = max(maxX, point.0)
            maxY = max(maxY, point.1)
        }
        let left = max(minX, 0)
        let top = max(minY, 0)
        let right = min(maxX, Float(referenceWidth - 1))
        let bottom = min(maxY, Float(referenceHeight - 1))
        let area = max(0, right - left) * max(0, bottom - top)
        let limit = 0.08 * Float(min(movingWidth * movingHeight, referenceWidth * referenceHeight))
        return area > limit
    }

    private static func correspondences(
        reference: [Float],
        referenceWidth: Int,
        referenceHeight: Int,
        moving: [Float],
        movingWidth: Int,
        movingHeight: Int
    ) -> [Correspondence] {
        let left = features(gray: moving, width: movingWidth, height: movingHeight)
        let right = features(gray: reference, width: referenceWidth, height: referenceHeight)
        guard left.count >= 6, right.count >= 6 else { return [] }
        let strict = paired(left, right, maxDistance: 0.45, ratio: 0.82)
        if strict.count >= 6 { return strict }
        return paired(left, right, maxDistance: 0.75, ratio: 0.94)
    }

    private static func paired(
        _ moving: [Feature],
        _ reference: [Feature],
        maxDistance: Float,
        ratio: Float
    ) -> [Correspondence] {
        var forward: [(Int, Int)] = []
        for (index, feature) in moving.enumerated() {
            guard let hit = nearest(feature, in: reference, maxDistance: maxDistance, ratio: ratio) else { continue }
            forward.append((index, hit))
        }
        var pairs: [Correspondence] = []
        for item in forward {
            let feature = reference[item.1]
            guard let back = nearest(feature, in: moving, maxDistance: maxDistance, ratio: ratio), back == item.0 else { continue }
            pairs.append(Correspondence(
                mx: moving[item.0].x,
                my: moving[item.0].y,
                rx: reference[item.1].x,
                ry: reference[item.1].y
            ))
        }
        return pairs
    }

    private static func nearest(_ feature: Feature, in pool: [Feature], maxDistance: Float, ratio: Float) -> Int? {
        var best = Float.greatestFiniteMagnitude
        var second = Float.greatestFiniteMagnitude
        var index = -1
        for (offset, other) in pool.enumerated() {
            let distance = patchDistance(feature.values, other.values)
            if distance < best {
                second = best
                best = distance
                index = offset
            } else if distance < second {
                second = distance
            }
        }
        guard index >= 0, best < maxDistance else { return nil }
        // A repeated corner can sit equally close to two patches. Keep that nearest
        // match and let the later vote drop any that do not agree on one placement.
        if best < 0.16 { return index }
        guard best < second * ratio else { return nil }
        return index
    }

    private static func patchDistance(_ left: [Float], _ right: [Float]) -> Float {
        guard left.count == right.count, !left.isEmpty else { return 4 }
        var sum: Float = 0
        for index in left.indices {
            let delta = left[index] - right[index]
            sum += delta * delta
        }
        return sum
    }

    private static func features(gray: [Float], width: Int, height: Int) -> [Feature] {
        let found = corners(gray: gray, width: width, height: height)
        var out: [Feature] = []
        out.reserveCapacity(found.count)
        for corner in found {
            guard let values = patch(gray, width: width, height: height, x: corner.x, y: corner.y) else { continue }
            out.append(Feature(x: Float(corner.x), y: Float(corner.y), values: values))
        }
        return out
    }

    private struct Corner {
        var x: Int
        var y: Int
        var score: Float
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
        let margin = max(6, min(12, min(width, height) / 8))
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
        let floor = peak * 0.06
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
            if picked.count == 72 { break }
        }
        return picked
    }

    private static func isLocalMax(_ response: [Float], width: Int, x: Int, y: Int) -> Bool {
        let score = response[y * width + x]
        for oy in -2...2 where y + oy >= 0 && y + oy < response.count / width {
            for ox in -2...2 {
                let nx = x + ox
                if nx < 0 || nx >= width { continue }
                if response[(y + oy) * width + nx] > score { return false }
            }
        }
        return true
    }

    private static func patch(_ gray: [Float], width: Int, height: Int, x: Int, y: Int) -> [Float]? {
        let radius = 4
        guard x >= radius, y >= radius, x < width - radius, y < height - radius else { return nil }
        var values: [Float] = []
        values.reserveCapacity(81)
        var mean: Float = 0
        for oy in -radius...radius {
            for ox in -radius...radius {
                let sample = gray[(y + oy) * width + (x + ox)]
                values.append(sample)
                mean += sample
            }
        }
        mean /= Float(values.count)
        var energy: Float = 0
        for index in values.indices {
            values[index] -= mean
            energy += values[index] * values[index]
        }
        let norm = sqrt(energy)
        if norm < 1e-4 { return nil }
        for index in values.indices { values[index] /= norm }
        return values
    }

    /// One scale, one turn, and a shift. Scale stays near 1 and the turn stays small.
    private static func similarity(from pairs: [Correspondence]) -> Map? {
        guard pairs.count >= 2 else { return nil }
        var mx = 0.0
        var my = 0.0
        var rx = 0.0
        var ry = 0.0
        for pair in pairs {
            mx += Double(pair.mx)
            my += Double(pair.my)
            rx += Double(pair.rx)
            ry += Double(pair.ry)
        }
        let count = Double(pairs.count)
        mx /= count
        my /= count
        rx /= count
        ry /= count
        var dot = 0.0
        var cross = 0.0
        var energy = 0.0
        for pair in pairs {
            let dmx = Double(pair.mx) - mx
            let dmy = Double(pair.my) - my
            let drx = Double(pair.rx) - rx
            let dry = Double(pair.ry) - ry
            dot += dmx * drx + dmy * dry
            cross += dmx * dry - dmy * drx
            energy += dmx * dmx + dmy * dmy
        }
        if energy < 36 { return nil }
        let scale = hypot(dot, cross) / energy
        if scale < 0.88 || scale > 1.15 { return nil }
        let angle = atan2(cross, dot)
        if abs(angle) > 0.22 { return nil }
        let cosine = cos(angle) * scale
        let sine = sin(angle) * scale
        let tx = rx - (cosine * mx - sine * my)
        let ty = ry - (sine * mx + cosine * my)
        return Map(m: [
            Float(cosine), Float(-sine), Float(tx),
            Float(sine), Float(cosine), Float(ty),
            0, 0, 1,
        ])
    }

    private static func accepted(_ indexes: [Int], among pairs: [Correspondence]) -> Bool {
        guard indexes.count >= 6, indexes.count * 2 >= pairs.count else { return false }
        return spreadFar(pairsAt(pairs, indexes))
    }

    private static func spreadFar(_ pairs: [Correspondence]) -> Bool {
        guard let first = pairs.first else { return false }
        var minX = first.mx
        var minY = first.my
        var maxX = first.mx
        var maxY = first.my
        for pair in pairs {
            minX = min(minX, pair.mx)
            minY = min(minY, pair.my)
            maxX = max(maxX, pair.mx)
            maxY = max(maxY, pair.my)
        }
        return max(maxX - minX, maxY - minY) >= 30
    }

    /// The moving center has to step along the sweep, with only a modest sideways drift.
    private static func sweeps(
        _ map: Map,
        movingWidth: Int,
        movingHeight: Int,
        referenceWidth: Int,
        referenceHeight: Int
    ) -> Bool {
        guard let point = map.point(
            x: Float(movingWidth - 1) * 0.5,
            y: Float(movingHeight - 1) * 0.5
        ) else { return false }
        let dx = point.0 - Float(referenceWidth - 1) * 0.5
        let dy = point.1 - Float(referenceHeight - 1) * 0.5
        if abs(dx) >= abs(dy) {
            let step = abs(dx)
            let along = Float(referenceWidth)
            if step < along * 0.08 || step > along * 0.82 { return false }
            return abs(dy) < step * 0.55 + Float(referenceHeight) * 0.05
        }
        let step = abs(dy)
        let along = Float(referenceHeight)
        if step < along * 0.08 || step > along * 0.82 { return false }
        return abs(dx) < step * 0.55 + Float(referenceWidth) * 0.05
    }

    /// Turns the whole sweep so the first and last centers share one axis.
    /// A right-to-left or bottom-to-top sweep keeps its direction.
    private static func straighten(_ placed: [Placed]) -> [Placed] {
        guard placed.count >= 2,
              let first = center(of: placed[0]),
              let last = center(of: placed[placed.count - 1]) else {
            return placed
        }
        let dx = last.0 - first.0
        let dy = last.1 - first.1
        if hypot(dx, dy) < 8 { return placed }
        let phi: Float
        if abs(dx) >= abs(dy) {
            let tilt = atan2(dy, abs(dx))
            let direction: Float = dx >= 0 ? 1 : -1
            phi = -direction * tilt
        } else {
            let tilt = atan2(dx, abs(dy))
            let direction: Float = dy >= 0 ? 1 : -1
            phi = direction * tilt
        }
        let turn = abs(phi)
        if turn < 0.0175 || turn > 0.524 { return placed }
        let ax = first.0
        let ay = first.1
        let cosine = cos(phi)
        let sine = sin(phi)
        let rotation = Map(m: [
            cosine, -sine, ax - cosine * ax + sine * ay,
            sine, cosine, ay - sine * ax - cosine * ay,
            0, 0, 1,
        ])
        return placed.map { item in
            var copy = item
            if let turned = rotation.composed(after: item.toAnchor) {
                copy.toAnchor = turned
            }
            return copy
        }
    }

    private static func center(of item: Placed) -> (Float, Float)? {
        item.toAnchor.point(
            x: Float(item.plane.fullWidth - 1) * 0.5,
            y: Float(item.plane.fullHeight - 1) * 0.5
        )
    }

    /// Drops an edge while less than 70% of it is covered. At most 40% of a side pair is removed.
    private static func insetSparse(
        minX: Int,
        minY: Int,
        maxX: Int,
        maxY: Int,
        canvasWidth: Int,
        weight: [Float]
    ) -> (Int, Int, Int, Int) {
        var minX = minX
        var minY = minY
        var maxX = maxX
        var maxY = maxY
        let capX = Int(Float(maxX - minX + 1) * 0.4)
        let capY = Int(Float(maxY - minY + 1) * 0.4)
        var cutTop = 0
        var cutBottom = 0
        var cutLeft = 0
        var cutRight = 0
        func rowFill(_ y: Int) -> Float {
            let span = maxX - minX + 1
            guard span > 0 else { return 0 }
            var filled = 0
            let row = y * canvasWidth
            for x in minX...maxX where weight[row + x] > 0 { filled += 1 }
            return Float(filled) / Float(span)
        }
        func columnFill(_ x: Int) -> Float {
            let span = maxY - minY + 1
            guard span > 0 else { return 0 }
            var filled = 0
            for y in minY...maxY where weight[y * canvasWidth + x] > 0 { filled += 1 }
            return Float(filled) / Float(span)
        }
        while minY < maxY, cutTop + cutBottom < capY, rowFill(minY) < 0.70 {
            minY += 1
            cutTop += 1
        }
        while maxY > minY, cutTop + cutBottom < capY, rowFill(maxY) < 0.70 {
            maxY -= 1
            cutBottom += 1
        }
        while minX < maxX, cutLeft + cutRight < capX, columnFill(minX) < 0.70 {
            minX += 1
            cutLeft += 1
        }
        while maxX > minX, cutLeft + cutRight < capX, columnFill(maxX) < 0.70 {
            maxX -= 1
            cutRight += 1
        }
        return (minX, minY, maxX, maxY)
    }

    private static func inlierIndexes(_ pairs: [Correspondence], map: Map) -> [Int] {
        var indexes: [Int] = []
        for (index, pair) in pairs.enumerated() {
            guard let point = map.point(x: pair.mx, y: pair.my) else { continue }
            if hypot(point.0 - pair.rx, point.1 - pair.ry) <= 3 {
                indexes.append(index)
            }
        }
        return indexes
    }

    private static func pairsAt(_ pairs: [Correspondence], _ indexes: [Int]) -> [Correspondence] {
        indexes.map { pairs[$0] }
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
                dest[y * toWidth + x] = sampleGray(source, width, height, srcX, srcY) ?? 0
            }
        }
        return dest
    }

    private static func sampleGray(_ plane: [Float], _ width: Int, _ height: Int, _ x: Float, _ y: Float) -> Float? {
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

    private static func grayPlane(_ image: CGImage, width: Int, height: Int) -> [Float]? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var gray = [Float](repeating: 0, count: width * height)
        for index in gray.indices {
            let offset = index * 4
            let red = Float(bytes[offset]) / 255
            let green = Float(bytes[offset + 1]) / 255
            let blue = Float(bytes[offset + 2]) / 255
            gray[index] = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        }
        return gray
    }

    private static func rgba(at url: URL, width: Int, height: Int) -> [UInt8]? {
        guard let image = PhotoMerge.loadImage(at: url), image.width == width, image.height == height else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    private static func sampleRGB(_ field: [UInt8], _ width: Int, _ height: Int, _ x: Float, _ y: Float) -> (Float, Float, Float)? {
        if x < 0 || y < 0 || x > Float(width - 1) || y > Float(height - 1) { return nil }
        let x0 = Int(x)
        let y0 = Int(y)
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        let fx = x - Float(x0)
        let fy = y - Float(y0)
        func channel(_ index: Int, _ px: Int, _ py: Int) -> Float {
            Float(field[(py * width + px) * 4 + index]) / 255
        }
        func mix(_ index: Int) -> Float {
            let top = channel(index, x0, y0) + (channel(index, x1, y0) - channel(index, x0, y0)) * fx
            let bottom = channel(index, x0, y1) + (channel(index, x1, y1) - channel(index, x0, y1)) * fx
            return top + (bottom - top) * fy
        }
        return (mix(0), mix(1), mix(2))
    }

    private static func image8(red: [Float], green: [Float], blue: [Float], width: Int, height: Int) -> CGImage? {
        let count = width * height
        guard width > 0, height > 0, red.count == count, green.count == count, blue.count == count else { return nil }
        var bytes = [UInt8](repeating: 255, count: count * 4)
        for index in 0..<count {
            let offset = index * 4
            bytes[offset] = byte(red[index])
            bytes[offset + 1] = byte(green[index])
            bytes[offset + 2] = byte(blue[index])
        }
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private static func byte(_ value: Float) -> UInt8 {
        UInt8((min(max(value, 0), 1) * 255).rounded())
    }
}

nonisolated enum PanoramaMergeFailure: Error, Equatable, Sendable {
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
            return PanoramaMerge.leftOut(names)
        }
    }
}
