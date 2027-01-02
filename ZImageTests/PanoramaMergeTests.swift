import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ZImager

final class PanoramaMergeTests: XCTestCase {
    func testRefusalAndTheOrderLine() {
        XCTAssertNil(PanoramaMerge.refusal(count: 2))
        XCTAssertNil(PanoramaMerge.refusal(count: 12))
        XCTAssertEqual(PanoramaMerge.refusal(count: 0), "Select 2 to 12 photos.")
        XCTAssertEqual(PanoramaMerge.refusal(count: 1), "Select 2 to 12 photos. 1 photo is selected.")
        XCTAssertEqual(PanoramaMerge.refusal(count: 13), "Select 2 to 12 photos. 13 photos are selected.")
        XCTAssertEqual(
            PanoramaMerge.status(names: ["A.jpg", "B.jpg"]),
            "Start: A.jpg. Then B.jpg."
        )
        XCTAssertEqual(
            PanoramaMerge.status(names: ["A.jpg", "B.jpg", "C.jpg"]),
            "Start: A.jpg. 3 photos in the order selected."
        )
        XCTAssertEqual(
            PanoramaMerge.finishedNote(fileName: "Pano-A.tiff", placed: 3, omitted: []),
            "Merged 3 photos into Pano-A.tiff."
        )
        XCTAssertEqual(
            PanoramaMerge.finishedNote(fileName: "Pano-A.tiff", placed: 2, omitted: ["Flat.png"]),
            "Merged 2 photos into Pano-A.tiff. Left out Flat.png. It did not line up."
        )
        let open = PanoramaMerge.fileName(reference: "Left.jpg") { _ in false }
        XCTAssertEqual(open, "Pano-Left.tiff")
        let taken = PanoramaMerge.fileName(reference: "Left.jpg") { $0 == "Pano-Left.tiff" }
        XCTAssertEqual(taken, "Pano-Left-2.tiff")
    }

    func testPointPairsRecoverAShift() throws {
        let pairs = rectangle(shiftX: 18, shiftY: -6, scale: 1)
        let map = try XCTUnwrap(PanoramaMerge.map(matching: pairs))
        let origin = try XCTUnwrap(map.point(x: 20, y: 30))
        XCTAssertEqual(origin.0, 38, accuracy: 0.4)
        XCTAssertEqual(origin.1, 24, accuracy: 0.4)
        let far = try XCTUnwrap(map.point(x: 80, y: 50))
        XCTAssertEqual(far.0, 98, accuracy: 0.4)
        XCTAssertEqual(far.1, 44, accuracy: 0.4)
    }

    func testPointPairsRecoverAUniformScale() throws {
        let pairs = rectangle(shiftX: 4, shiftY: 0, scale: 1.08)
        let map = try XCTUnwrap(PanoramaMerge.map(matching: pairs))
        let left = try XCTUnwrap(map.point(x: 20, y: 40))
        let right = try XCTUnwrap(map.point(x: 80, y: 40))
        XCTAssertEqual(left.0, 20 * 1.08 + 4, accuracy: 0.6)
        XCTAssertEqual(right.0, 80 * 1.08 + 4, accuracy: 0.6)
        XCTAssertEqual(left.1, 40 * 1.08, accuracy: 0.6)
        XCTAssertEqual(right.1, 40 * 1.08, accuracy: 0.6)
        XCTAssertEqual(right.0 - left.0, 60 * 1.08, accuracy: 1.2)
    }

    func testFullMapScalesAMatchSpaceShiftIntoPhotoPixels() throws {
        let match = PanoramaMerge.Map(m: [1, 0, 10, 0, 1, -4, 0, 0, 1])
        let full = try XCTUnwrap(PanoramaMerge.fullMap(
            match,
            movingFullWidth: 200,
            movingFullHeight: 100,
            movingMatchWidth: 100,
            movingMatchHeight: 50,
            referenceFullWidth: 200,
            referenceFullHeight: 100,
            referenceMatchWidth: 100,
            referenceMatchHeight: 50
        ))
        let point = try XCTUnwrap(full.point(x: 40, y: 20))
        XCTAssertEqual(point.0, 60, accuracy: 0.6)
        XCTAssertEqual(point.1, 12, accuracy: 0.6)
    }

    func testPerformWritesTheSweepAndSkipsAFrameThatDoesNotLineUp() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sceneWidth = 240
        let sceneHeight = 120
        let frameWidth = 160
        let bytes = scene(width: sceneWidth, height: sceneHeight)
        let leftImage = crop(bytes, width: sceneWidth, height: sceneHeight, x: 0, y: 0, cropWidth: frameWidth, cropHeight: sceneHeight, tint: (255, 40, 40), tintMaxX: 18)
        let rightImage = crop(bytes, width: sceneWidth, height: sceneHeight, x: 40, y: 0, cropWidth: frameWidth, cropHeight: sceneHeight, tint: (40, 80, 255), tintMinX: 142)
        let flatImage = flat(width: frameWidth, height: sceneHeight)
        let left = dir.appendingPathComponent("Left.png")
        let right = dir.appendingPathComponent("Right.png")
        let flat = dir.appendingPathComponent("Flat.png")
        try writePNG(leftImage, to: left)
        try writePNG(rightImage, to: right)
        try writePNG(flatImage, to: flat)
        let same = PanoramaMerge.perform(files: [left, left], directory: dir)
        guard case .failure(.samePhoto) = same else {
            return XCTFail("the same file twice should be refused, got \(same)")
        }
        let elsewhere = PanoramaMerge.perform(files: [left, right], directory: dir.deletingLastPathComponent())
        guard case .failure(.differentFolders) = elsewhere else {
            return XCTFail("photos from another folder should be refused, got \(elsewhere)")
        }
        let written = PanoramaMerge.perform(files: [left, flat, right], directory: dir)
        guard case .success(let report) = written else {
            return XCTFail("expected a TIFF, got \(written)")
        }
        XCTAssertEqual(report.fileName, "Pano-Left.tiff")
        XCTAssertEqual(report.omitted, ["Flat.png"])
        XCTAssertEqual(report.note, "Merged 2 photos into Pano-Left.tiff. Left out Flat.png. It did not line up.")
        let url = dir.appendingPathComponent(report.fileName)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertGreaterThan(image.width, 185)
        XCTAssertLessThan(image.width, 230)
        XCTAssertGreaterThan(image.height, sceneHeight - 8)
        XCTAssertLessThan(image.height, sceneHeight + 8)
        let pixels = try XCTUnwrap(pixels(image))
        let leftPixel = pixels[pixel(5, sceneHeight / 2, width: image.width)]
        let rightPixel = pixels[pixel(image.width - 6, image.height / 2, width: image.width)]
        XCTAssertGreaterThan(leftPixel.red, leftPixel.blue + 40)
        XCTAssertGreaterThan(rightPixel.blue, rightPixel.red + 40)
        let sky = pixels[pixel(40, 8, width: image.width)]
        XCTAssertGreaterThan(sky.red, 30)
        XCTAssertLessThan(sky.red, 80)
        let taken = PanoramaMerge.fileName(reference: "Left.png") { $0 == "Pano-Left.tiff" }
        XCTAssertEqual(taken, "Pano-Left-2.tiff")
    }

    private func rectangle(shiftX: Float, shiftY: Float, scale: Float) -> [PanoramaMerge.Correspondence] {
        let xs: [Float] = [16, 48, 80, 112]
        let ys: [Float] = [18, 46, 74]
        var pairs: [PanoramaMerge.Correspondence] = []
        for y in ys {
            for x in xs {
                pairs.append(PanoramaMerge.Correspondence(
                    mx: x,
                    my: y,
                    rx: x * scale + shiftX,
                    ry: y * scale + shiftY
                ))
            }
        }
        return pairs
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-pano-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func scene(width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for pixel in 0..<(width * height) {
            let index = pixel * 4
            bytes[index] = 48
            bytes[index + 1] = 52
            bytes[index + 2] = 46
            bytes[index + 3] = 255
        }
        var index = 0
        var y = 18
        while y < height - 28 {
            var x = 22
            while x < width - 28 {
                uniqueMark(x, y, index) { px, py in
                    guard px >= 0, py >= 0, px < width, py < height else { return }
                    let offset = (py * width + px) * 4
                    bytes[offset] = 220
                    bytes[offset + 1] = 210
                    bytes[offset + 2] = 200
                }
                index += 1
                x += 36
            }
            y += 36
        }
        return bytes
    }

    /// A rectangle plus a notch that no other mark repeats, so the overlap has distinct corners.
    private func uniqueMark(_ x0: Int, _ y0: Int, _ index: Int, _ plot: (Int, Int) -> Void) {
        let width = 8 + (index % 4)
        let height = 6 + ((index / 3) % 4)
        for y in 0..<height {
            for x in 0..<width {
                plot(x0 + x, y0 + y)
            }
        }
        plot(x0 + (index % width), y0 - 2)
        plot(x0 + width + 1, y0 + (index % height))
        plot(x0 - 2, y0 + height)
    }

    private func crop(
        _ bytes: [UInt8],
        width: Int,
        height: Int,
        x: Int,
        y: Int,
        cropWidth: Int,
        cropHeight: Int,
        tint: (UInt8, UInt8, UInt8),
        tintMinX: Int = -1,
        tintMaxX: Int = -1
    ) -> CGImage {
        var out = [UInt8](repeating: 255, count: cropWidth * cropHeight * 4)
        for row in 0..<cropHeight {
            for col in 0..<cropWidth {
                let source = ((y + row) * width + (x + col)) * 4
                let dest = (row * cropWidth + col) * 4
                out[dest] = bytes[source]
                out[dest + 1] = bytes[source + 1]
                out[dest + 2] = bytes[source + 2]
                out[dest + 3] = 255
                let tinted = (tintMaxX >= 0 && col < tintMaxX) || (tintMinX >= 0 && col >= tintMinX)
                if tinted {
                    out[dest] = tint.0
                    out[dest + 1] = tint.1
                    out[dest + 2] = tint.2
                }
            }
        }
        return image(width: cropWidth, height: cropHeight, bytes: out)
    }

    private func flat(width: Int, height: Int) -> CGImage {
        var bytes = [UInt8](repeating: 180, count: width * height * 4)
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

    private struct Pixel {
        var red: Int
        var blue: Int
    }

    private func pixels(_ image: CGImage) -> [Pixel]? {
        let width = image.width
        let height = image.height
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
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var out: [Pixel] = []
        out.reserveCapacity(width * height)
        for index in 0..<(width * height) {
            let offset = index * 4
            out.append(Pixel(red: Int(bytes[offset]), blue: Int(bytes[offset + 2])))
        }
        return out
    }

    private func pixel(_ x: Int, _ y: Int, width: Int) -> Int {
        y * width + x
    }
}
