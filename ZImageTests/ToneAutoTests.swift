import CoreGraphics
import CoreImage
import XCTest
@testable import ZImager

final class ToneAutoTests: XCTestCase {
    func testDarkFieldMovesTheMidtoneHalfwayAndClearsExposure() {
        var tone = ToneState.identity
        tone.exposureEV = 1.2
        tone.contrast = 0.3
        tone.highlights = -0.2
        let levels = ToneAuto.levels(rgba: flat(byte: 46))
        XCTAssertEqual(levels?.black ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(levels?.white ?? -1, 255, accuracy: 0.001)
        XCTAssertEqual(levels?.gamma ?? 0, 1.42, accuracy: 0.001)
        let next = ToneAuto.applying(levels!, to: tone)
        XCTAssertEqual(next.exposureEV, 0, accuracy: 0.0001)
        XCTAssertEqual(next.contrast, 0, accuracy: 0.0001)
        XCTAssertEqual(next.highlights, 0, accuracy: 0.0001)
        XCTAssertEqual(next.shadows, 0, accuracy: 0.0001)
        XCTAssertEqual(next.whites, 0, accuracy: 0.0001)
        XCTAssertEqual(next.blacks, 0, accuracy: 0.0001)
        XCTAssertEqual(next.spectrumLow, 0, accuracy: 0.0001)
        XCTAssertEqual(next.spectrumHigh, 1, accuracy: 0.0001)
        XCTAssertEqual(next.spectrumMid, pow(0.5, 1.42), accuracy: 0.0001)
        XCTAssertLessThan(next.spectrumMid, 0.5)
    }

    func testBrightFieldDarkensHalfwayWithoutExposure() {
        let levels = ToneAuto.levels(rgba: flat(byte: 210))
        XCTAssertEqual(levels?.gamma ?? 0, 0.44, accuracy: 0.001)
        let tone = ToneAuto.applying(levels!, to: .identity)
        XCTAssertEqual(tone.exposureEV, 0, accuracy: 0.0001)
        XCTAssertEqual(tone.spectrumMid, pow(0.5, 0.44), accuracy: 0.0001)
        XCTAssertGreaterThan(tone.spectrumMid, 0.5)
    }

    func testNarrowRangePullsBothEndsInByAtMostTwentyFiveLevels() {
        let levels = ToneAuto.levels(rgba: ramp(from: 40, to: 80))
        XCTAssertEqual(levels?.black ?? -1, 25, accuracy: 0.001)
        XCTAssertEqual(levels?.white ?? -1, 229, accuracy: 0.001)
    }

    func testAPictureThatAlreadyReachesBlackKeepsBothEnds() {
        let levels = ToneAuto.levels(rgba: ramp(from: 0, to: 80))
        XCTAssertEqual(levels?.black ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(levels?.white ?? -1, 255, accuracy: 0.001)
    }

    func testAutoLeavesDetailsTextureClarityColorAndTheCurve() {
        var tone = ToneState.identity
        tone.details = 0.4
        tone.texture = 0.2
        tone.clarity = -0.3
        tone.dehaze = 0.15
        tone.temperature = 5200
        tone.tint = 8
        tone.vibrance = 0.25
        tone.vignetteAmount = -0.4
        tone.curves.master = ToneCurve(points: [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.4, y: 0.5), CurvePoint(x: 1, y: 1)])
        let levels = ToneAuto.levels(rgba: flat(byte: 46))
        let next = ToneAuto.applying(levels!, to: tone)
        XCTAssertEqual(next.details, 0.4, accuracy: 1e-9)
        XCTAssertEqual(next.texture, 0.2, accuracy: 1e-9)
        XCTAssertEqual(next.clarity, -0.3, accuracy: 1e-9)
        XCTAssertEqual(next.dehaze, 0.15, accuracy: 1e-9)
        XCTAssertEqual(next.temperature, 5200, accuracy: 1e-9)
        XCTAssertEqual(next.tint, 8, accuracy: 1e-9)
        XCTAssertEqual(next.vibrance, 0.25, accuracy: 1e-9)
        XCTAssertEqual(next.vignetteAmount, -0.4, accuracy: 1e-9)
        XCTAssertEqual(next.curves, tone.curves)
    }

    func testARedCastStaysRedAfterTheTonePipeline() {
        let source = srgbPatch(red: 0.78, green: 0.22, blue: 0.18)
        let before = srgbBytes(source)
        let levels = ToneAuto.levels(rgba: field(red: before.0, green: before.1, blue: before.2))
        let tone = ToneAuto.applying(levels!, to: .identity)
        let graded = TonePipeline.apply(base: source, tone: tone, longEdge: 32)
        let after = srgbBytes(graded)
        XCTAssertGreaterThan(after.0, after.1 + 20)
        XCTAssertGreaterThan(after.0, after.2 + 20)
    }

    func testDarkGrayStaysLighterAfterTheTonePipeline() {
        let source = srgbPatch(0.18)
        let before = srgbByte(source)
        let levels = ToneAuto.levels(rgba: flat(byte: before))
        let tone = ToneAuto.applying(levels!, to: .identity)
        let graded = TonePipeline.apply(base: source, tone: tone, longEdge: 32)
        let after = srgbByte(graded)
        XCTAssertGreaterThan(after, before)
    }

    func testWarmFieldDarkensRedAndLightensBlue() {
        let levels = ToneAuto.colorLevels(rgba: field(red: 220, green: 80, blue: 40))
        let color = levels!
        XCTAssertLessThan(color.red.gamma, 1)
        XCTAssertGreaterThan(color.blue.gamma, 1)
        XCTAssertGreaterThan(color.green.gamma, 1)
        var tone = ToneState.identity
        tone.exposureEV = 0.4
        tone.spectrumMid = 0.42
        tone.temperature = 5200
        let next = ToneAuto.applyingColor(color, to: tone)
        XCTAssertEqual(next.exposureEV, 0.4, accuracy: 1e-9)
        XCTAssertEqual(next.spectrumMid, 0.42, accuracy: 1e-9)
        XCTAssertEqual(next.temperature, 5200, accuracy: 1e-9)
        XCTAssertEqual(next.colorLevels, color)
    }

    func testGrayFieldLeavesAutoColorAtIdentity() {
        let levels = ToneAuto.colorLevels(rgba: flat(byte: 140))
        XCTAssertTrue(levels?.isIdentity ?? false)
    }

    func testAutoLeavesAnExistingAutoColor() {
        var tone = ToneState.identity
        tone.colorLevels = ColorLevels(
            red: ChannelLevels(black: 0, gamma: 0.8, white: 1),
            green: .identity,
            blue: ChannelLevels(black: 0, gamma: 1.4, white: 1)
        )
        let levels = ToneAuto.levels(rgba: flat(byte: 46))
        let next = ToneAuto.applying(levels!, to: tone)
        XCTAssertEqual(next.colorLevels, tone.colorLevels)
        XCTAssertEqual(next.exposureEV, 0, accuracy: 1e-9)
    }

    func testWarmCastTightensAfterTheTonePipeline() {
        let source = srgbPatch(red: 220 / 255, green: 80 / 255, blue: 40 / 255)
        let before = srgbBytes(source)
        let levels = ToneAuto.colorLevels(rgba: field(red: before.0, green: before.1, blue: before.2))
        let tone = ToneAuto.applyingColor(levels!, to: .identity)
        let graded = TonePipeline.apply(base: source, tone: tone, longEdge: 32)
        let after = srgbBytes(graded)
        let beforeGap = Int(before.0) - Int(before.2)
        let afterGap = Int(after.0) - Int(after.2)
        XCTAssertLessThan(afterGap, beforeGap / 2)
    }

    func testOlderToneDecodesWithoutColorLevels() throws {
        let json = """
        {"exposureEV":0.2,"brightness":0,"contrast":0,"highlights":0,"shadows":0,"whites":0,"blacks":0,"texture":0,"clarity":0,"dehaze":0,"vibrance":0,"saturation":0,"temperature":6500,"tint":0}
        """.data(using: .utf8)!
        let tone = try JSONDecoder().decode(ToneState.self, from: json)
        XCTAssertTrue(tone.colorLevels.isIdentity)
        XCTAssertEqual(tone.exposureEV, 0.2, accuracy: 1e-9)
    }

    func testAcknowledgementsNamePhotoCraftAuto() throws {
        let plugIn = Bundle(for: ToneAutoTests.self).bundleURL
        let appURL = plugIn
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let app = try XCTUnwrap(Bundle(url: appURL))
        let url = try XCTUnwrap(app.url(forResource: "Acknowledgements", withExtension: "txt"))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("PhotoCraft"))
        XCTAssertTrue(text.contains("ArtCraft Team"))
        XCTAssertTrue(text.contains("MIT OR Apache-2.0"))
        XCTAssertTrue(text.contains("This product includes DNG technology under license by Adobe."))
    }

    private func flat(byte: UInt8) -> [UInt8] {
        field(red: byte, green: byte, blue: byte)
    }

    private func field(red: UInt8, green: UInt8, blue: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 64 * 4)
        for index in 0..<64 {
            bytes[index * 4] = red
            bytes[index * 4 + 1] = green
            bytes[index * 4 + 2] = blue
            bytes[index * 4 + 3] = 255
        }
        return bytes
    }

    /// 32 pixels at `from` and 32 at `to`, so the 0.1 percent clip still sees both ends.
    private func ramp(from: UInt8, to: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 64 * 4)
        for index in 0..<64 {
            let byte = index < 32 ? from : to
            bytes[index * 4] = byte
            bytes[index * 4 + 1] = byte
            bytes[index * 4 + 2] = byte
            bytes[index * 4 + 3] = 255
        }
        return bytes
    }

    private func srgbPatch(_ value: CGFloat) -> CIImage {
        srgbPatch(red: value, green: value, blue: value)
    }

    private func srgbPatch(red: CGFloat, green: CGFloat, blue: CGFloat) -> CIImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(colorSpace: space, components: [red, green, blue, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        return CIImage(cgImage: context.makeImage()!)
    }

    private func srgbByte(_ image: CIImage) -> UInt8 {
        srgbBytes(image).0
    }

    private func srgbBytes(_ image: CIImage) -> (UInt8, UInt8, UInt8) {
        let context = TonePipeline.makeContext()
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(
            image,
            toBitmap: &bytes,
            rowBytes: 4,
            bounds: CGRect(x: 16, y: 16, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )
        return (bytes[0], bytes[1], bytes[2])
    }
}
