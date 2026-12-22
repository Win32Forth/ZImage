import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ZImager

final class ZoomControllerTests: XCTestCase {
    func testClampHoldsTheSliderRange() {
        var zoom = ZoomController()
        zoom.magnification = 9
        zoom.clampToRange()
        XCTAssertEqual(zoom.magnification, ZoomController.maximumMagnification, accuracy: 1e-12)
        XCTAssertEqual(zoom.factorLabel, "4.00×")

        zoom.magnification = 0.01
        zoom.clampToRange()
        XCTAssertEqual(zoom.magnification, ZoomController.standardMinimum, accuracy: 1e-12)
        XCTAssertEqual(zoom.factorLabel, "0.10×")
    }

    func testViewingToolsPanAndOtherToolsKeepTheDrag() {
        XCTAssertTrue(CanvasTool.zoom.pansByDrag)
        XCTAssertTrue(CanvasTool.hand.pansByDrag)
        XCTAssertFalse(CanvasTool.select.pansByDrag)
        XCTAssertFalse(CanvasTool.dustSpot.pansByDrag)
        XCTAssertFalse(CanvasTool.scratchMark.pansByDrag)
        XCTAssertFalse(CanvasTool.eyedropper.pansByDrag)
        XCTAssertFalse(CanvasTool.horizon.pansByDrag)
        XCTAssertFalse(CanvasTool.redEye.pansByDrag)
        XCTAssertFalse(CanvasTool.removeObject.pansByDrag)
    }

    func testScrollUpZoomsInAboutThePointerAndScrollDownReturns() {
        var zoom = ZoomController()
        let view = CGSize(width: 800, height: 600)
        let anchor = CGPoint(x: 100, y: 80)
        let image = CGSize(width: 400, height: 300)
        let before = ImageViewMap(viewSize: view, imageSize: image, magnification: 1, offset: .zero)
            .imagePoint(from: anchor)
        zoom.multiply(by: ZoomController.scrollFactor(deltaY: 3, precise: false), anchor: anchor, viewSize: view)
        XCTAssertEqual(zoom.magnification, ZoomController.sqrtTwo, accuracy: 1e-12)
        let after = ImageViewMap(
            viewSize: view,
            imageSize: image,
            magnification: CGFloat(zoom.magnification),
            offset: zoom.offset
        ).imagePoint(from: anchor)
        XCTAssertEqual(after.x, before.x, accuracy: 1e-6)
        XCTAssertEqual(after.y, before.y, accuracy: 1e-6)
        zoom.multiply(by: ZoomController.scrollFactor(deltaY: -1, precise: false), anchor: anchor, viewSize: view)
        XCTAssertEqual(zoom.magnification, 1, accuracy: 1e-9)
    }

    func testPreciseScrollMatchesOneNotchAtSixtyPoints() {
        XCTAssertEqual(ZoomController.scrollFactor(deltaY: 60, precise: true), ZoomController.sqrtTwo, accuracy: 1e-9)
        XCTAssertEqual(
            ZoomController.scrollFactor(deltaY: -60, precise: true),
            1 / ZoomController.sqrtTwo,
            accuracy: 1e-9
        )
        XCTAssertEqual(ZoomController.scrollFactor(deltaY: 0, precise: true), 1, accuracy: 1e-12)
        XCTAssertEqual(ZoomController.scrollFactor(deltaY: 0, precise: false), 1, accuracy: 1e-12)
    }

    func testZoomInAndZoomOutStepBySquareRootOfTwo() {
        var zoom = ZoomController()
        let view = CGSize(width: 800, height: 600)
        let anchor = CGPoint(x: 100, y: 80)
        zoom.zoomIn(about: anchor, viewSize: view)
        XCTAssertEqual(zoom.magnification, ZoomController.sqrtTwo, accuracy: 1e-12)
        zoom.zoomOut(about: anchor, viewSize: view)
        XCTAssertEqual(zoom.magnification, 1, accuracy: 1e-9)
    }

    func testFitOfATwentyThousandPixelImageDropsToTheFloor() {
        var zoom = ZoomController()
        zoom.fit(imageSize: CGSize(width: 20_000, height: 20_000), viewSize: CGSize(width: 500, height: 500))
        XCTAssertEqual(zoom.sliderMinimum, 0.05, accuracy: 1e-12)
        XCTAssertEqual(zoom.magnification, 0.05, accuracy: 1e-12)
        XCTAssertEqual(zoom.offset, .zero)
    }

    func testFitInsideTheRangeRestoresTheStandardMinimum() {
        var zoom = ZoomController()
        zoom.fit(imageSize: CGSize(width: 20_000, height: 20_000), viewSize: CGSize(width: 500, height: 500))
        zoom.fit(imageSize: CGSize(width: 1000, height: 1000), viewSize: CGSize(width: 500, height: 500))
        XCTAssertEqual(zoom.sliderMinimum, 0.1, accuracy: 1e-12)
        XCTAssertEqual(zoom.magnification, 0.5, accuracy: 1e-12)
    }

    func testPortraitFitsTheViewHeightAndLandscapeFitsTheViewWidth() {
        var portrait = ZoomController()
        portrait.fit(imageSize: CGSize(width: 1000, height: 2000), viewSize: CGSize(width: 800, height: 600))
        XCTAssertEqual(portrait.magnification, 0.3, accuracy: 1e-12)
        XCTAssertLessThanOrEqual(1000 * portrait.magnification, 800)
        XCTAssertLessThanOrEqual(2000 * portrait.magnification, 600)

        var landscape = ZoomController()
        landscape.fit(imageSize: CGSize(width: 2000, height: 1000), viewSize: CGSize(width: 800, height: 600))
        XCTAssertEqual(landscape.magnification, 0.4, accuracy: 1e-12)
        XCTAssertLessThanOrEqual(2000 * landscape.magnification, 800)
        XCTAssertLessThanOrEqual(1000 * landscape.magnification, 600)
    }

    @MainActor
    func testTwentyZoomChangesLeaveTheProxyRenderCountUnchanged() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-zoom-\(UUID().uuidString).jpg")
        try writeJPEG(width: 64, height: 40, to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let model = EditorModel()
        model.openSecurityScopedFile(at: url)
        let deadline = Date().addingTimeInterval(5)
        while model.proxy == nil, model.canvasMessage == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(model.proxy)
        let renders = model.proxyRenderCount
        XCTAssertGreaterThan(renders, 0)
        let tone = model.draftTone
        for _ in 0..<20 {
            model.zoomIn(about: CGPoint(x: 40, y: 30), in: CGSize(width: 800, height: 600))
        }
        XCTAssertEqual(model.draftTone, tone)
        XCTAssertEqual(model.proxyRenderCount, renders)
        XCTAssertEqual(model.zoom.magnification, 4, accuracy: 1e-9)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(model.proxyRenderCount, renders)
        XCTAssertEqual(model.tileRequestCount, 1)
    }

    private func writeJPEG(width: Int, height: Int, to url: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = {
            context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.3, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage()
        }() else {
            XCTFail("Could not write a JPEG")
            return
        }
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            XCTFail("Could not write a JPEG")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        if !CGImageDestinationFinalize(destination) {
            XCTFail("Could not write a JPEG")
        }
    }
}
