import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ZImager

final class EditInTests: XCTestCase {
    func testDiskSiblingKeepsOneNameAndLibraryUsesTheEditsFolder() {
        let source = URL(fileURLWithPath: "/tmp/Day.jpg")
        let folder = URL(fileURLWithPath: "/Volumes/lib/.zimage/edits", isDirectory: true)
        let disk = EditInPlace.make(source: source, editsFolder: nil, uid: nil)
        XCTAssertEqual(disk, .disk(sibling: URL(fileURLWithPath: "/tmp/Day edited.tiff")))
        XCTAssertEqual(EditInPlace.make(source: source, editsFolder: folder, uid: "  "), disk)

        let library = EditInPlace.make(source: source, editsFolder: folder, uid: "abc")
        XCTAssertEqual(
            library,
            .library(
                handoff: folder.appendingPathComponent("abc.zedit.tiff"),
                master: folder.appendingPathComponent("abc.zflat")
            )
        )
        XCTAssertNil(EditInPlace.make(source: source, editsFolder: folder, uid: "a/b"))
        XCTAssertNil(EditInPlace.make(source: source, editsFolder: nil, uid: "abc"))
        XCTAssertNil(EditInPlace.siblingName(for: "."))
        XCTAssertNil(EditInPlace.siblingName(for: ".."))
        XCTAssertNil(EditInPlace.siblingName(for: ""))
        let long = String(repeating: "a", count: 200) + ".jpg"
        let name = EditInPlace.siblingName(for: long)
        XCTAssertEqual(name?.count, 192)
        XCTAssertTrue(name?.hasSuffix(" edited.tiff") == true)
    }

    func testAStampChangesWhenTheSizeOrTheDateChanges() {
        let first = EditInStamp(bytes: 10, modified: 1)
        XCTAssertNotEqual(first, EditInStamp(bytes: 11, modified: 1))
        XCTAssertNotEqual(first, EditInStamp(bytes: 10, modified: 2))
        XCTAssertEqual(first, EditInStamp(bytes: 10, modified: 1))
        XCTAssertNil(EditInStamp.read(bytes: nil, modified: Date(timeIntervalSince1970: 1)))
        XCTAssertEqual(
            EditInStamp.read(bytes: 4, modified: Date(timeIntervalSince1970: 8)),
            EditInStamp(bytes: 4, modified: 8)
        )
    }

    func testASettledChangeWaitsForTheSecondReadToMatch() {
        let previous = EditInStamp(bytes: 10, modified: 1)
        let changed = EditInStamp(bytes: 12, modified: 2)
        let later = EditInStamp(bytes: 14, modified: 3)
        XCTAssertEqual(EditInWatch.settled(previous: previous, first: changed, second: changed), changed)
        XCTAssertNil(EditInWatch.settled(previous: previous, first: changed, second: later))
        XCTAssertNil(EditInWatch.settled(previous: previous, first: previous, second: previous))
        XCTAssertEqual(EditInWatch.pollNanoseconds, 1_000_000_000)
        XCTAssertEqual(EditInWatch.settleNanoseconds, 400_000_000)
    }

    func testInstalledEditorsStayInSeedOrderAndGIMPStaysEightBit() {
        let installed: Set<String> = [
            "com.gentlemencoders.RAWPower",
            "org.gimp.gimp-2.10",
            "com.canva.affinity",
        ]
        let seeded = EditInRoster.resolved(stored: nil, isInstalled: { installed.contains($0) })
        XCTAssertTrue(seeded.save)
        XCTAssertEqual(seeded.roster.map(\.name), ["Affinity", "GIMP", "RAW Power"])
        XCTAssertEqual(seeded.roster.map(\.bitDepth), [16, 8, 16])
        XCTAssertTrue(seeded.roster.allSatisfy(\.enabled))
        XCTAssertEqual(EditInApp.depth(for: "org.gimp.gimp-2.10"), 8)
        XCTAssertEqual(EditInApp.depth(for: "com.canva.affinity"), 16)
        XCTAssertEqual(EditInApp.depth(for: "com.example.Other", custom: 8), 8)
        XCTAssertEqual(EditInApp.depth(for: EditInReturn.zchatBundleID), 16)
        XCTAssertTrue(EditInApp.known.contains { $0.bundleID == EditInReturn.zchatBundleID })
    }

    func testZChatReturnMatchesOnlyTheHandedOffPhotograph() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-zchat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let handoff = folder.appendingPathComponent("Day edited.tiff")
        let saved = folder.appendingPathComponent("Day-2.jpg")
        let other = folder.appendingPathComponent("Other.jpg")
        try Data("tiff".utf8).write(to: handoff)
        try Data("jpeg".utf8).write(to: saved)
        try Data("other".utf8).write(to: other)

        XCTAssertEqual(
            EditInReturn.savedFile(
                userInfo: ["source": handoff.path, "saved": saved.path],
                handoff: handoff
            ),
            saved
        )
        XCTAssertNil(EditInReturn.savedFile(
            userInfo: ["source": other.path, "saved": saved.path],
            handoff: handoff
        ))
        XCTAssertNil(EditInReturn.savedFile(
            userInfo: ["source": handoff.path, "saved": handoff.path],
            handoff: handoff
        ))
        XCTAssertNil(EditInReturn.savedFile(userInfo: ["saved": saved.path], handoff: handoff))
    }

    func testZChatIsOfferedOnceAndARemovalStaysRemoved() {
        let suite = "com.Win32Forth.ZImage.zchatOffer.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Could not open \(suite)")
            return
        }
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let installed: Set<String> = ["com.canva.affinity", EditInReturn.zchatBundleID]
        let first = EditInRoster.load(defaults: defaults, isInstalled: { installed.contains($0) })
        XCTAssertEqual(first.map(\.bundleID), ["com.canva.affinity", EditInReturn.zchatBundleID])
        XCTAssertTrue(first.last?.enabled == true)

        let again = EditInRoster.load(defaults: defaults, isInstalled: { installed.contains($0) })
        XCTAssertEqual(again.map(\.bundleID), first.map(\.bundleID))

        EditInRoster.store(EditInRoster.removing(EditInReturn.zchatBundleID, from: again), defaults: defaults)
        let removed = EditInRoster.load(defaults: defaults, isInstalled: { _ in true })
        XCTAssertFalse(removed.contains { $0.bundleID == EditInReturn.zchatBundleID })
    }

    func testSetupKeepsARemovedApplicationRemoved() {
        let added = EditInRoster.adding(
            EditInApp(bundleID: "com.example.Paint", name: "Paint\tBox", bitDepth: 8),
            to: []
        )
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(added[0].name, "Paint Box")
        XCTAssertEqual(added[0].bitDepth, 8)
        XCTAssertTrue(added[0].enabled)
        XCTAssertEqual(EditInRoster.adding(added[0], to: added).count, 1)
        XCTAssertEqual(
            EditInRoster.adding(EditInApp(bundleID: "not an id", name: "Nope", bitDepth: 16), to: added).count,
            1
        )

        let installed: Set<String> = ["com.canva.affinity", "org.gimp.gimp-2.10"]
        let legacy = "org.gimp.gimp-2.10\tGNU\t16\ncom.example.Paint\tPaint Box\t8\nnot an id\tName\n"
        let merged = EditInRoster.resolved(stored: legacy, isInstalled: { installed.contains($0) })
        XCTAssertTrue(merged.save)
        XCTAssertEqual(merged.roster.map(\.name), ["Affinity", "GIMP", "Paint Box"])
        XCTAssertEqual(merged.roster.map(\.bitDepth), [16, 8, 8])

        let hidden = EditInRoster.toggling("com.canva.affinity", enabled: false, in: merged.roster)
        XCTAssertEqual(
            EditInRoster.menu(roster: hidden, isInstalled: { installed.contains($0) }).map(\.name),
            ["GIMP"]
        )
        XCTAssertTrue(hidden.contains { $0.bundleID == "com.canva.affinity" })

        let removed = EditInRoster.removing("org.gimp.gimp-2.10", from: hidden)
        let kept = EditInRoster.resolved(stored: EditInRoster.serialize(removed), isInstalled: { _ in true })
        XCTAssertFalse(kept.save)
        XCTAssertFalse(kept.roster.contains { $0.bundleID == "org.gimp.gimp-2.10" })
        XCTAssertEqual(kept.roster.first { $0.bundleID == "com.canva.affinity" }?.enabled, false)

        let empty = EditInRoster.resolved(stored: "#1\nnot an id\tName\n", isInstalled: { _ in true })
        XCTAssertFalse(empty.save)
        XCTAssertTrue(empty.roster.isEmpty)

        let back = EditInRoster.adding(
            EditInApp(bundleID: "org.gimp.gimp-2.10", name: "GNU", bitDepth: 16),
            to: removed
        )
        XCTAssertEqual(back.last?.bundleID, "org.gimp.gimp-2.10")
        XCTAssertEqual(back.last?.name, "GNU")
        XCTAssertEqual(back.last?.bitDepth, 8)
        XCTAssertTrue(back.last?.enabled == true)

        let eight = EditInRoster.toggling("com.example.Paint", enabled: false, in: added)
        let turnedOn = EditInRoster.adding(
            EditInApp(bundleID: "com.example.Paint", name: "Paint Box", bitDepth: 16),
            to: eight
        )
        XCTAssertEqual(turnedOn.count, 1)
        XCTAssertTrue(turnedOn[0].enabled)
        XCTAssertEqual(turnedOn[0].bitDepth, 8)

        let gimpLine = EditInRoster.resolved(
            stored: "#1\norg.gimp.gimp-2.10\tGIMP\t16\t1",
            isInstalled: { _ in false }
        )
        XCTAssertEqual(gimpLine.roster.first?.bitDepth, 8)
        XCTAssertTrue(EditInRoster.menu(roster: gimpLine.roster, isInstalled: { _ in false }).isEmpty)
    }

    func testRosterLoadWritesTheSeedOnce() {
        let suite = "com.Win32Forth.ZImage.editInTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Could not open \(suite)")
            return
        }
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let installed: Set<String> = ["com.canva.affinity"]
        let first = EditInRoster.load(defaults: defaults, isInstalled: { installed.contains($0) })
        XCTAssertEqual(first.map(\.bundleID), ["com.canva.affinity"])
        XCTAssertTrue(defaults.string(forKey: EditInRoster.defaultsKey)?.hasPrefix("#1") == true)
        EditInRoster.store(EditInRoster.removing("com.canva.affinity", from: first), defaults: defaults)
        let second = EditInRoster.load(defaults: defaults, isInstalled: { _ in true })
        XCTAssertFalse(second.contains { $0.bundleID == "com.canva.affinity" })
        XCTAssertEqual(second.map(\.bundleID), [EditInReturn.zchatBundleID])
    }

    func testATIFFIsCopiedAndAJPEGIsStoredAsTIFF() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-editin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tiff = folder.appendingPathComponent("one.tiff")
        let jpeg = folder.appendingPathComponent("one.jpg")
        try writeImage(to: tiff, type: .tiff)
        try writeImage(to: jpeg, type: .jpeg)
        XCTAssertTrue(EditInFile.isTIFF(tiff))
        XCTAssertFalse(EditInFile.isTIFF(jpeg))
        XCTAssertTrue(EditInFile.isImage(jpeg))

        let master = folder.appendingPathComponent("uid.zflat")
        let copied = try EditInFile.libraryMaster(handoff: tiff, master: master)
        XCTAssertEqual(try Data(contentsOf: tiff), try Data(contentsOf: master))
        XCTAssertFalse(copied.previewJPEG.isEmpty)
        XCTAssertFalse(copied.workingJPEG.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.appendingPathExtension("incoming.tiff").path))

        let sibling = folder.appendingPathComponent("Day edited.tiff")
        try EditInFile.storeDisk(imported: jpeg, sibling: sibling)
        XCTAssertTrue(EditInFile.isTIFF(sibling))
        XCTAssertNotEqual(try Data(contentsOf: jpeg), try Data(contentsOf: sibling))
        let before = try Data(contentsOf: master)
        let rewritten = try EditInFile.libraryMaster(handoff: jpeg, master: master)
        XCTAssertFalse(rewritten.workingJPEG.isEmpty)
        XCTAssertTrue(EditInFile.isTIFF(master))
        XCTAssertNotEqual(try Data(contentsOf: master), before)
    }

    private func writeImage(to url: URL, type: UTType) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = context.makeImage() else {
            XCTFail("Could not draw \(url.lastPathComponent)")
            return
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            XCTFail("Could not create \(url.lastPathComponent)")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
