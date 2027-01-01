import CoreGraphics
import XCTest
@testable import ZImager

final class ClippingWarningsTests: XCTestCase {
    func testPaintMarksAClippedHighlightRedAndABlockedShadowBlue() {
        var pixels: [UInt8] = [
            255, 255, 255, 255,
            254, 20, 20, 255,
            253, 253, 253, 255,
            0, 0, 0, 255,
            1, 0, 0, 255,
            2, 0, 0, 255,
            255, 0, 0, 255,
            40, 80, 120, 255,
            255, 255, 255, 0
        ]
        ClippingWarnings.paint(&pixels)
        XCTAssertEqual(Array(pixels[0..<4]), [255, 0, 0, 255])
        XCTAssertEqual(Array(pixels[4..<8]), [255, 0, 0, 255])
        XCTAssertEqual(Array(pixels[8..<12]), [253, 253, 253, 255])
        XCTAssertEqual(Array(pixels[12..<16]), [0, 0, 255, 255])
        XCTAssertEqual(Array(pixels[16..<20]), [0, 0, 255, 255])
        XCTAssertEqual(Array(pixels[20..<24]), [2, 0, 0, 255])
        XCTAssertEqual(Array(pixels[24..<28]), [255, 0, 0, 255])
        XCTAssertEqual(Array(pixels[28..<32]), [40, 80, 120, 255])
        XCTAssertEqual(Array(pixels[32..<36]), [255, 255, 255, 0])
    }

    func testMarkedImageKeepsAnOrdinaryPixelAndReplacesTheEnds() throws {
        let source = try XCTUnwrap(image(pixels: [
            255, 250, 250, 255,
            10, 20, 30, 255,
            0, 0, 1, 255
        ], width: 3, height: 1))
        let marked = try XCTUnwrap(ClippingWarnings.marked(source))
        let pixels = try XCTUnwrap(read(marked))
        XCTAssertEqual(Array(pixels[0..<4]), [255, 0, 0, 255])
        XCTAssertEqual(Array(pixels[4..<8]), [10, 20, 30, 255])
        XCTAssertEqual(Array(pixels[8..<12]), [0, 0, 255, 255])
    }

    private func image(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        var bytes = pixels
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        return context.makeImage()
    }

    private func read(_ image: CGImage) -> [UInt8]? {
        let row = image.width * 4
        var bytes = [UInt8](repeating: 0, count: row * image.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &bytes,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: row,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }
}
