import CoreGraphics
import ImageIO
import Security
import UniformTypeIdentifiers
import XCTest
@testable import ZImager

final class ProxyRendererTests: XCTestCase {
    func testJPEGFixtureUsesThumbnailAndStaysWithinLongEdge() throws {
        let url = try fixture("proxy-small", "jpg")
        let proxy = try ProxyRenderer.open(url: url)
        XCTAssertEqual(proxy.entryPoint, .imageIOThumbnail)
        XCTAssertNil(proxy.appliedScaleFactor)
        XCTAssertLessThanOrEqual(proxy.longEdge, ProxyRenderer.maxLongEdge)
        XCTAssertEqual(proxy.width, 64)
        XCTAssertEqual(proxy.height, 40)
    }

    func testLargeJPEGThumbnailIsCappedAt2560() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-wide-\(UUID().uuidString).jpg")
        try writeRaster(width: 4000, height: 1000, uti: .jpeg, to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let proxy = try ProxyRenderer.open(url: url)
        XCTAssertEqual(proxy.entryPoint, .imageIOThumbnail)
        XCTAssertNil(proxy.appliedScaleFactor)
        XCTAssertLessThanOrEqual(proxy.longEdge, 2560)
        XCTAssertGreaterThan(proxy.longEdge, 2000)
    }

    func testPNGAndTIFFUseThumbnailEntryPoint() throws {
        for type in [UTType.png, UTType.tiff] {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("zimage-\(UUID().uuidString).\(type.preferredFilenameExtension ?? "img")")
            try writeRaster(width: 80, height: 50, uti: type, to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let proxy = try ProxyRenderer.open(url: url)
            XCTAssertEqual(proxy.entryPoint, .imageIOThumbnail, type.identifier)
            XCTAssertNil(proxy.appliedScaleFactor)
            XCTAssertLessThanOrEqual(proxy.longEdge, 2560)
        }
    }

    func testDNGFixtureUsesScaleFactor() throws {
        let url = try fixture("proxy-raw", "dng")
        let proxy = try ProxyRenderer.open(url: url)
        XCTAssertEqual(proxy.entryPoint, .cirawScaleFactor)
        XCTAssertEqual(proxy.nativeLongEdge, 32)
        XCTAssertEqual(proxy.appliedScaleFactor ?? -1, 1, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(proxy.longEdge, 2560)
        XCTAssertEqual(proxy.longEdge, 32)
    }

    func testLargeDNGScaleFactorCapsLongEdge() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zimage-wide-\(UUID().uuidString).dng")
        try writeSyntheticDNG(width: 3000, height: 4, to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let proxy = try ProxyRenderer.open(url: url)
        XCTAssertEqual(proxy.entryPoint, .cirawScaleFactor)
        XCTAssertEqual(proxy.nativeLongEdge, 3000)
        XCTAssertEqual(Double(proxy.appliedScaleFactor ?? -1), 2560.0 / 3000.0, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(proxy.longEdge, 2560)
        XCTAssertGreaterThan(proxy.longEdge, 2000)
    }

    func testPSDUsesThumbnailEntryPoint() throws {
        let photoshop = try XCTUnwrap(
            UTType("com.adobe.photoshop-image") ?? UTType(filenameExtension: "psd")
        )
        XCTAssertTrue(ProxyRenderer.openableContentTypes.contains(photoshop))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-\(UUID().uuidString).psd")
        try writeRaster(width: 80, height: 50, uti: photoshop, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let proxy = try ProxyRenderer.open(url: url)
        XCTAssertEqual(proxy.entryPoint, .imageIOThumbnail)
        XCTAssertEqual(proxy.width, 80)
        XCTAssertEqual(proxy.height, 50)
    }

    func testOpenEXRUsesThumbnailEntryPoint() throws {
        let exr = try XCTUnwrap(UTType("com.ilm.openexr-image") ?? UTType(filenameExtension: "exr"))
        let radiance = try XCTUnwrap(UTType("public.radiance") ?? UTType(filenameExtension: "hdr"))
        XCTAssertTrue(ProxyRenderer.openableContentTypes.contains(exr))
        XCTAssertTrue(ProxyRenderer.openableContentTypes.contains(radiance))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-\(UUID().uuidString).exr")
        try writeRaster(width: 40, height: 24, uti: exr, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let proxy = try ProxyRenderer.open(url: url)
        XCTAssertEqual(proxy.entryPoint, .imageIOThumbnail)
        XCTAssertEqual(proxy.width, 40)
        XCTAssertEqual(proxy.height, 24)
    }

    func testDarkRadianceOpensAsAVisiblePicture() throws {
        let dark = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-\(UUID().uuidString).hdr")
        let middle = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-\(UUID().uuidString).hdr")
        try writeRadiance(width: 4, height: 4, red: 0.002, green: 0.0015, blue: 0.001, to: dark)
        try writeRadiance(width: 4, height: 4, red: 0.18, green: 0.18, blue: 0.18, to: middle)
        defer {
            try? FileManager.default.removeItem(at: dark)
            try? FileManager.default.removeItem(at: middle)
        }

        let lifted = try ProxyRenderer.open(url: dark)
        XCTAssertEqual(lifted.entryPoint, .imageIOThumbnail)
        XCTAssertEqual(lifted.width, 4)
        XCTAssertEqual(lifted.height, 4)
        XCTAssertEqual(lifted.image.bitsPerComponent, 8)
        XCTAssertFalse(lifted.image.bitmapInfo.contains(.floatComponents))
        let darkPixel = try centerPixel(lifted.image)
        XCTAssertGreaterThan(darkPixel[0], 40)
        XCTAssertGreaterThan(darkPixel[1], 40)
        XCTAssertLessThan(darkPixel[0], 230)

        let held = try ProxyRenderer.open(url: middle)
        let gray = try centerPixel(held.image)
        XCTAssertGreaterThan(gray[1], 70)
        XCTAssertLessThan(gray[1], 180)

        let jpeg = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-\(UUID().uuidString).jpg")
        try writeRaster(width: 8, height: 8, uti: .jpeg, to: jpeg)
        defer { try? FileManager.default.removeItem(at: jpeg) }
        let photo = try ProxyRenderer.open(url: jpeg)
        XCTAssertEqual(photo.image.bitsPerComponent, 8)
        let blue = try centerPixel(photo.image)
        XCTAssertGreaterThan(blue[0], 40)
        XCTAssertLessThan(blue[0], 70)
        XCTAssertGreaterThan(blue[1], 100)
        XCTAssertLessThan(blue[1], 140)
        XCTAssertGreaterThan(blue[2], 160)
        XCTAssertLessThan(blue[2], 200)
    }

    func testADarkRadianceFolderPreviewStaysVisible() throws {
        let dark = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-\(UUID().uuidString).hdr")
        try writeRadiance(width: 4, height: 4, red: 0.002, green: 0.0015, blue: 0.001, to: dark)
        defer {
            try? FileManager.default.removeItem(at: dark)
            FolderPreviewCache.forgetJPEG(for: dark)
        }
        let facts = try MacCheckpoint.payloads(for: dark).facts
        struct Body: Decodable { var thumbnail: String? }
        let body = try JSONDecoder().decode(Body.self, from: facts)
        let encoded = try XCTUnwrap(body.thumbnail)
        let jpeg = try XCTUnwrap(Data(base64Encoded: encoded))
        let stored = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(stored, 0, nil))
        let pixel = try centerPixel(image)
        XCTAssertGreaterThan(pixel[1], 40)

        let folderJPEG = try FolderPreviewCache.ensureJPEG(for: dark)
        let cached = try Data(contentsOf: folderJPEG)
        let cacheSource = try XCTUnwrap(CGImageSourceCreateWithData(cached as CFData, nil))
        let cachedImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(cacheSource, 0, nil))
        let cachedPixel = try centerPixel(cachedImage)
        XCTAssertGreaterThan(cachedPixel[1], 40)
    }

    func testX3FAndPDFAreRejectedWithoutAProxy() throws {
        let x3f = FileManager.default.temporaryDirectory.appendingPathComponent("sample.x3f")
        try Data([0x46, 0x4F, 0x56, 0x62]).write(to: x3f)
        defer { try? FileManager.default.removeItem(at: x3f) }
        XCTAssertThrowsError(try ProxyRenderer.open(url: x3f)) { error in
            XCTAssertEqual(
                error as? ProxyOpenError,
                .unsupported(fileName: "sample.x3f", uti: "unknown")
            )
        }

        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent("page.pdf")
        try Data("%PDF-1.1\n".utf8).write(to: pdf)
        defer { try? FileManager.default.removeItem(at: pdf) }
        XCTAssertThrowsError(try ProxyRenderer.open(url: pdf)) { error in
            guard case .unsupported(let name, _)? = error as? ProxyOpenError else {
                return XCTFail("Expected an unsupported error, got \(error)")
            }
            XCTAssertEqual(name, "page.pdf")
        }
    }

    func testBuiltAppIsNotSandboxed() throws {
        let bundle = Bundle(identifier: "com.Win32Forth.ZImager") ?? Bundle.main
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(bundle.bundleURL as CFURL, [], &code)
        XCTAssertEqual(created, errSecSuccess)
        let staticCode = try XCTUnwrap(code)
        var information: CFDictionary?
        let copied = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &information
        )
        XCTAssertEqual(copied, errSecSuccess)
        let info = try XCTUnwrap(information as? [String: Any])
        let entitlements = try XCTUnwrap(info[kSecCodeInfoEntitlementsDict as String] as? [String: Any])
        XCTAssertNotEqual(entitlements["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertNil(entitlements["com.apple.security.files.bookmarks.app-scope"])
        XCTAssertNil(entitlements["com.apple.security.files.user-selected.read-write"])
        XCTAssertNil(entitlements["com.apple.security.files.user-selected.read-only"])
        XCTAssertNil(entitlements["com.apple.security.network.client"])
        XCTAssertNil(entitlements["com.apple.security.network.server"])
        let groups = entitlements["keychain-access-groups"] as? [String]
        XCTAssertEqual(groups, ["X5YCJL3LJ8.com.Win32Forth.ZImage"])
    }

    private func fixture(_ name: String, _ ext: String) throws -> URL {
        let bundle = Bundle(for: ProxyRendererTests.self)
        if let url = bundle.url(forResource: name, withExtension: ext, subdirectory: "Fixtures") {
            return url
        }
        if let url = bundle.url(forResource: name, withExtension: ext) {
            return url
        }
        XCTFail("Missing test fixture \(name).\(ext)")
        throw ProxyOpenError.cannotRead("\(name).\(ext)")
    }

    /// Flat Radiance RGBE. Width stays under 8 so each scanline is uncompressed.
    private func writeRadiance(width: Int, height: Int, red: Float, green: Float, blue: Float, to url: URL) throws {
        var bytes = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(height) +X \(width)\n".utf8)
        let pixel = radianceSample(red: red, green: green, blue: blue)
        for _ in 0..<(width * height) {
            bytes.append(contentsOf: pixel)
        }
        try bytes.write(to: url)
    }

    private func radianceSample(red: Float, green: Float, blue: Float) -> [UInt8] {
        let peak = max(red, max(green, blue))
        guard peak >= 1e-32 else { return [0, 0, 0, 0] }
        let exponent = Int(floor(log2(Double(peak)))) + 1
        let mantissa = peak / Float(pow(2, Double(exponent)))
        let scale = mantissa * 256 / peak
        func channel(_ value: Float) -> UInt8 {
            UInt8(clamping: Int(value * scale))
        }
        return [channel(red), channel(green), channel(blue), UInt8(clamping: exponent + 128)]
    }

    private func centerPixel(_ image: CGImage) throws -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Could not read a pixel")
            return [0, 0, 0, 0]
        }
        let x = image.width / 2
        let y = image.height / 2
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        return pixel
    }

    private func writeRaster(width: Int, height: Int, uti: UTType, to url: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Could not allocate a raster")
            return
        }
        context.setFillColor(CGColor(red: 0.2, green: 0.45, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, uti.identifier as CFString, 1, nil)
        else {
            XCTFail("Could not create an image destination")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        if !CGImageDestinationFinalize(destination) {
            XCTFail("Could not write \(url.lastPathComponent)")
        }
    }

    /// An RGB DNG that `CIRAWFilter` accepts on this Mac and honors `scaleFactor` for.
    /// It is not a camera mosaic. The extension selects the RAW entry point.
    /// A 3000×4 frame scales. The same layout at a few hundred rows is rejected by the RAW reader.
    private func writeSyntheticDNG(width: Int, height: Int, to url: URL) throws {
        var rgb = Data()
        rgb.reserveCapacity(width * height * 3)
        let sample = Data([20, 80, 140])
        for _ in 0..<(width * height) {
            rgb.append(sample)
        }
        let bits = Data([8, 0, 8, 0, 8, 0])
        let model = Data("ZImage\0".utf8)
        let longType: UInt16 = 4
        let shortType: UInt16 = 3
        let byteType: UInt16 = 1
        let asciiType: UInt16 = 2

        struct Entry {
            var tag: UInt16
            var type: UInt16
            var count: UInt32
            var inline: Data?
            var extraIndex: Int?
        }

        var extras: [Data] = []
        func extra(_ data: Data) -> Int {
            extras.append(data)
            return extras.count - 1
        }
        func longValue(_ value: UInt32) -> Data {
            var little = value.littleEndian
            return Data(bytes: &little, count: 4)
        }
        func shortValue(_ value: UInt16) -> Data {
            var data = Data(count: 4)
            data[0] = UInt8(value & 0xff)
            data[1] = UInt8(value >> 8)
            return data
        }

        var entries = [
            Entry(tag: 254, type: longType, count: 1, inline: longValue(0), extraIndex: nil),
            Entry(tag: 256, type: longType, count: 1, inline: longValue(UInt32(width)), extraIndex: nil),
            Entry(tag: 257, type: longType, count: 1, inline: longValue(UInt32(height)), extraIndex: nil),
            Entry(tag: 258, type: shortType, count: 3, inline: nil, extraIndex: extra(bits)),
            Entry(tag: 259, type: shortType, count: 1, inline: shortValue(1), extraIndex: nil),
            Entry(tag: 262, type: shortType, count: 1, inline: shortValue(2), extraIndex: nil),
            Entry(tag: 274, type: shortType, count: 1, inline: shortValue(1), extraIndex: nil),
            Entry(tag: 277, type: shortType, count: 1, inline: shortValue(3), extraIndex: nil),
            Entry(tag: 278, type: longType, count: 1, inline: longValue(UInt32(height)), extraIndex: nil),
            Entry(tag: 279, type: longType, count: 1, inline: longValue(UInt32(rgb.count)), extraIndex: nil),
            Entry(tag: 284, type: shortType, count: 1, inline: shortValue(1), extraIndex: nil),
            Entry(tag: 50706, type: byteType, count: 4, inline: Data([1, 4, 0, 0]), extraIndex: nil),
            Entry(tag: 50707, type: byteType, count: 4, inline: Data([1, 1, 0, 0]), extraIndex: nil),
            Entry(tag: 50708, type: asciiType, count: UInt32(model.count), inline: nil, extraIndex: extra(model)),
            Entry(tag: 273, type: longType, count: 1, inline: nil, extraIndex: nil),
        ]
        entries.sort { $0.tag < $1.tag }

        let extraOffset = 8 + 2 + entries.count * 12 + 4
        var blob = Data()
        var extraOffsets: [Int] = []
        for data in extras {
            if blob.count % 2 == 1 {
                blob.append(0)
            }
            extraOffsets.append(blob.count)
            blob.append(data)
        }
        let pixelOffset = UInt32(extraOffset + blob.count)

        var out = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0])
        var count = UInt16(entries.count).littleEndian
        out.append(Data(bytes: &count, count: 2))
        for entry in entries {
            var tag = entry.tag.littleEndian
            var type = entry.type.littleEndian
            var count = entry.count.littleEndian
            out.append(Data(bytes: &tag, count: 2))
            out.append(Data(bytes: &type, count: 2))
            out.append(Data(bytes: &count, count: 4))
            if entry.tag == 273 {
                var offset = pixelOffset.littleEndian
                out.append(Data(bytes: &offset, count: 4))
            } else if let index = entry.extraIndex {
                var offset = UInt32(extraOffset + extraOffsets[index]).littleEndian
                out.append(Data(bytes: &offset, count: 4))
            } else {
                var inline = entry.inline ?? Data()
                if inline.count < 4 {
                    inline.append(Data(count: 4 - inline.count))
                }
                out.append(inline.prefix(4))
            }
        }
        out.append(Data([0, 0, 0, 0]))
        XCTAssertEqual(out.count, extraOffset)
        out.append(blob)
        out.append(rgb)
        try out.write(to: url)
    }
}
