import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ZImager

final class HDRMergeTests: XCTestCase {
    func testRefusalNamesTheCountsThatAreNotABracket() {
        XCTAssertNil(HDRMerge.refusal(count: 2))
        XCTAssertNil(HDRMerge.refusal(count: 3))
        XCTAssertNil(HDRMerge.refusal(count: 5))
        XCTAssertNil(HDRMerge.refusal(count: 7))
        XCTAssertEqual(HDRMerge.refusal(count: 0), "Select 2, 3, 5, or 7 photos.")
        XCTAssertEqual(HDRMerge.refusal(count: 1), "Select 2, 3, 5, or 7 photos. 1 photo is selected.")
        XCTAssertEqual(HDRMerge.refusal(count: 4), "Select 2, 3, 5, or 7 photos. 4 photos are selected.")
        XCTAssertEqual(HDRMerge.refusal(count: 6), "Select 2, 3, 5, or 7 photos. 6 photos are selected.")
        let urls = (0..<4).map { URL(fileURLWithPath: "/tmp/hdr-\($0).jpg") }
        let refused = HDRMerge.perform(files: urls, directory: URL(fileURLWithPath: "/tmp"), deghost: false)
        guard case .failure(.wrongCount(4, _)) = refused else {
            return XCTFail("4 photos should be refused, got \(refused)")
        }
    }

    func testExposureTimeThenISOOrdersDarkToBright() {
        let frames = [
            HDRMerge.FrameFacts(name: "slow.jpg", exposureTime: 1.0 / 50, iso: 100, median: 0.1),
            HDRMerge.FrameFacts(name: "fast-high.jpg", exposureTime: 1.0 / 200, iso: 800, median: 0.9),
            HDRMerge.FrameFacts(name: "fast-low.jpg", exposureTime: 1.0 / 200, iso: 100, median: 0.2),
        ]
        let names = HDRMerge.sorted(frames).map(\.name)
        XCTAssertEqual(names, ["fast-low.jpg", "fast-high.jpg", "slow.jpg"])
        XCTAssertEqual(
            HDRMerge.describe(HDRMerge.sorted(frames)),
            "Dark to bright: fast-low.jpg (1/200 s, ISO 100), fast-high.jpg (1/200 s, ISO 800), slow.jpg (1/50 s, ISO 100). Middle: fast-high.jpg."
        )
    }

    func testAFrameWithoutExposureUsesMedianBrightness() {
        let frames = [
            HDRMerge.FrameFacts(name: "metered.jpg", exposureTime: 0.01, iso: 200, median: 0.2),
            HDRMerge.FrameFacts(name: "bright.jpg", exposureTime: nil, iso: nil, median: 0.8),
            HDRMerge.FrameFacts(name: "dark.jpg", exposureTime: nil, iso: nil, median: 0.05),
        ]
        XCTAssertEqual(HDRMerge.sorted(frames).map(\.name), ["dark.jpg", "metered.jpg", "bright.jpg"])
    }

    func testFileHeaderExposureBeatsPixelBrightness() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fast = dir.appendingPathComponent("fast.jpg")
        let slow = dir.appendingPathComponent("slow.jpg")
        try writeJPEG(white(width: 8, height: 6), to: fast, exposure: 1.0 / 800, iso: 100)
        try writeJPEG(black(width: 8, height: 6), to: slow, exposure: 1.0 / 40, iso: 100)
        let line = HDRMerge.orderLine(urls: [slow, fast])
        XCTAssertTrue(line.hasPrefix("Dark to bright: fast.jpg (1/800 s, ISO 100), slow.jpg (1/40 s, ISO 100)."))
        XCTAssertTrue(line.contains("Middle: slow.jpg."))
    }

    func testAlignmentFindsShiftAndRotation() throws {
        let width = 96
        let height = 84
        let reference = scene(width: width, height: height)
        let radians: Float = 2.5 * .pi / 180
        let moving = transformed(reference, width: width, height: height, tx: 4, ty: -2, radians: radians)
        let found = try XCTUnwrap(HDRMerge.fit(reference: reference, moving: moving, width: width, height: height))
        XCTAssertEqual(found.tx, 4, accuracy: 1.2)
        XCTAssertEqual(found.ty, -2, accuracy: 1.2)
        XCTAssertEqual(found.radians * 180 / .pi, 2.5, accuracy: 0.8)
    }

    func testWarpPlacesThePixelAtTheShiftedPoint() {
        let width = 24
        let height = 20
        var source = [Float](repeating: 0, count: width * height)
        source[12 * width + 10] = 1
        let moved = HDRMerge.warp(
            source,
            width: width,
            height: height,
            fit: HDRMerge.Fit(tx: 4, ty: -2, radians: 0),
            intoWidth: width,
            intoHeight: height,
            movingScaleX: 1,
            movingScaleY: 1,
            referenceScaleX: 1,
            referenceScaleY: 1
        )
        XCTAssertEqual(moved[10 * width + 14], 1, accuracy: 0.001)
        XCTAssertEqual(moved[0], -1, accuracy: 0.001)
    }

    func testUndoJPEGKeepsHighlightsFromTheDarkFrame() {
        let darkShadow = HDRMerge.encoded(fromLinear: 0.02)
        let brightShadow = HDRMerge.encoded(fromLinear: 0.125)
        let darkHighlight = HDRMerge.encoded(fromLinear: 0.32)
        let brightHighlight: Float = 1
        let frames = [
            [darkShadow, darkHighlight],
            [brightShadow, brightHighlight],
        ]
        let linear = HDRMerge.fuseGray(
            frames: frames,
            width: 2,
            height: 1,
            referenceIndex: 1,
            deghost: false,
            undoEncoding: true
        )
        let treated = HDRMerge.fuseGray(
            frames: frames,
            width: 2,
            height: 1,
            referenceIndex: 1,
            deghost: false,
            undoEncoding: false
        )
        XCTAssertGreaterThan(linear[0], 0.06)
        XCTAssertLessThan(linear[0], 0.12)
        XCTAssertGreaterThan(linear[1], 0.28)
        XCTAssertLessThan(linear[1], 0.40)
        XCTAssertGreaterThan(treated[0], 0.18)
        XCTAssertGreaterThan(treated[1], 0.50)
        XCTAssertGreaterThan(abs(treated[1] - linear[1]), 0.15)
    }

    func testDeghostKeepsTheMiddleExposureWhereASubjectMoved() {
        let width = 8
        let height = 8
        var reference = [Float](repeating: 0.18, count: width * height)
        var moving = reference
        reference[2 * width + 2] = 0.45
        moving[5 * width + 5] = 0.45
        let kept = HDRMerge.fuseGray(
            frames: [reference, moving],
            width: width,
            height: height,
            referenceIndex: 0,
            deghost: true,
            undoEncoding: false
        )
        let blended = HDRMerge.fuseGray(
            frames: [reference, moving],
            width: width,
            height: height,
            referenceIndex: 0,
            deghost: false,
            undoEncoding: false
        )
        XCTAssertEqual(kept[2 * width + 2], 0.45, accuracy: 0.02)
        XCTAssertEqual(kept[5 * width + 5], 0.18, accuracy: 0.02)
        XCTAssertGreaterThan(blended[5 * width + 5], kept[5 * width + 5] + 0.04)
    }

    func testPerformWritesASixteenBitTiffAndSkipsAFrameThatDoesNotLineUp() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dark = dir.appendingPathComponent("Dark.png")
        let bright = dir.appendingPathComponent("Bright.png")
        let flat = dir.appendingPathComponent("Flat.png")
        try writePNG(pattern(width: 128, height: 96, scale: 0.45), to: dark)
        try writePNG(pattern(width: 128, height: 96, scale: 0.9), to: bright)
        try writePNG(white(width: 128, height: 96), to: flat)
        let same = HDRMerge.perform(files: [dark, dark], directory: dir, deghost: false)
        guard case .failure(.samePhoto) = same else {
            return XCTFail("the same file twice should be refused, got \(same)")
        }
        let elsewhere = HDRMerge.perform(
            files: [dark, bright],
            directory: dir.deletingLastPathComponent(),
            deghost: false
        )
        guard case .failure(.differentFolders) = elsewhere else {
            return XCTFail("photos from another folder should be refused, got \(elsewhere)")
        }
        let written = HDRMerge.perform(files: [flat, dark, bright], directory: dir, deghost: false)
        guard case .success(let report) = written else {
            return XCTFail("expected a TIFF, got \(written)")
        }
        XCTAssertEqual(report.fileName, "HDR-Bright.tiff")
        XCTAssertEqual(report.omitted, ["Flat.png"])
        XCTAssertTrue(report.note.contains("Left out Flat.png."))
        let url = dir.appendingPathComponent(report.fileName)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 128)
        XCTAssertEqual(image.height, 96)
        XCTAssertEqual(image.bitsPerComponent, 16)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let depth = (properties?[kCGImagePropertyDepth] as? NSNumber)?.intValue
        XCTAssertEqual(depth, 16)
        let taken = HDRMerge.fileName(reference: "Bright.png") { $0 == "HDR-Bright.tiff" }
        XCTAssertEqual(taken, "HDR-Bright-2.tiff")
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-hdr-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func scene(width: Int, height: Int) -> [Float] {
        var samples = [Float](repeating: 0.12, count: width * height)
        let marks: [(Int, Int, Int, Float)] = [
            (22, 18, 0, 0.95), (44, 18, 1, 0.40), (66, 18, 2, 0.82),
            (22, 36, 3, 0.58), (46, 36, 4, 0.90), (68, 36, 5, 0.36),
            (22, 54, 6, 0.74), (46, 54, 7, 0.63), (68, 54, 0, 0.88),
            (34, 26, 4, 0.50),
        ]
        for mark in marks {
            stamp(mark.0, mark.1, mark.2, mark.3) { x, y, value in
                guard x >= 0, y >= 0, x < width, y < height else { return }
                samples[y * width + x] = value
            }
        }
        return samples
    }

    private func transformed(
        _ reference: [Float],
        width: Int,
        height: Int,
        tx: Float,
        ty: Float,
        radians: Float
    ) -> [Float] {
        var moving = [Float](repeating: 0, count: width * height)
        let cosine = cos(radians)
        let sine = sin(radians)
        for y in 0..<height {
            for x in 0..<width {
                let sampleX = cosine * Float(x) - sine * Float(y) + tx
                let sampleY = sine * Float(x) + cosine * Float(y) + ty
                moving[y * width + x] = bilinear(reference, width: width, height: height, x: sampleX, y: sampleY)
            }
        }
        return moving
    }

    private func bilinear(_ plane: [Float], width: Int, height: Int, x: Float, y: Float) -> Float {
        if x < 0 || y < 0 || x > Float(width - 1) || y > Float(height - 1) { return 0 }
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

    private func pattern(width: Int, height: Int, scale: Float) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let background = UInt8((min(max(0.2 * scale, 0), 1) * 255).rounded())
        for pixel in 0..<(width * height) {
            let index = pixel * 4
            bytes[index] = background
            bytes[index + 1] = background
            bytes[index + 2] = background
            bytes[index + 3] = 255
        }
        let marks: [(Int, Int, Int, Float)] = [
            (24, 20, 0, 0.95), (48, 20, 1, 0.45), (72, 20, 2, 0.80), (96, 20, 3, 0.55),
            (24, 44, 4, 0.90), (52, 44, 5, 0.38), (78, 44, 6, 0.72), (104, 44, 7, 0.62),
            (24, 68, 2, 0.84), (52, 68, 0, 0.48), (80, 68, 1, 0.70), (104, 68, 4, 0.58),
        ]
        for mark in marks {
            let byte = UInt8((min(max(mark.3 * scale, 0), 1) * 255).rounded())
            stamp(mark.0, mark.1, mark.2, mark.3) { x, y, _ in
                guard x >= 0, y >= 0, x < width, y < height else { return }
                let index = (y * width + x) * 4
                bytes[index] = byte
                bytes[index + 1] = byte
                bytes[index + 2] = byte
            }
        }
        return image(width: width, height: height, bytes: bytes)
    }

    /// Eight different small shapes. Round blobs do not make Harris corners.
    private func stamp(_ x0: Int, _ y0: Int, _ kind: Int, _ value: Float, _ plot: (Int, Int, Float) -> Void) {
        func dot(_ x: Int, _ y: Int) { plot(x0 + x, y0 + y, value) }
        switch kind {
        case 0:
            for y in 0..<3 { for x in 0..<11 { dot(x, y) } }
        case 1:
            for y in 0..<11 { for x in 0..<3 { dot(x, y) } }
        case 2:
            for y in 0..<9 { dot(0, y); dot(1, y) }
            for x in 0..<8 { dot(x, 7); dot(x, 8) }
        case 3:
            for i in 0..<9 { dot(4, i); dot(i, 4) }
        case 4:
            for y in 0..<6 { for x in 0..<6 { dot(x, y) } }
        case 5:
            for i in 0..<6 { for x in 0...i { dot(x, i) } }
        case 6:
            for y in 0..<3 { for x in 0..<8 { dot(x, y) } }
        default:
            for y in 0..<8 { for x in 0..<3 { dot(x, y) } }
        }
    }

    private func white(width: Int, height: Int) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for pixel in 0..<(width * height) {
            bytes[pixel * 4 + 3] = 255
        }
        return image(width: width, height: height, bytes: bytes)
    }

    private func black(width: Int, height: Int) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for pixel in 0..<(width * height) {
            bytes[pixel * 4 + 3] = 255
        }
        return image(width: width, height: height, bytes: bytes)
    }

    private func image(width: Int, height: Int, bytes: [UInt8]) -> CGImage {
        let data = Data(bytes)
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func writeJPEG(_ image: CGImage, to url: URL, exposure: Double, iso: Double) throws {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifExposureTime: exposure,
                kCGImagePropertyExifISOSpeedRatings: [Int(iso.rounded())],
            ],
        ]
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
