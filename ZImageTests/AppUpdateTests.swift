import XCTest
@testable import ZImager

final class AppUpdateTests: XCTestCase {
    func testVersionsCompareByNumberAndTreatAMissingPartAsZero() {
        let older = AppVersion.parse("1.9.2")
        let mid = AppVersion.parse("1.9.10")
        let newer = AppVersion.parse("1.10.0")
        XCTAssertEqual(older, AppVersion.parse("v1.9.2"))
        XCTAssertEqual(older, AppVersion.parse("V1.9.2"))
        XCTAssertTrue(mid!.isNewer(than: older!))
        XCTAssertTrue(newer!.isNewer(than: mid!))
        XCTAssertFalse(older!.isNewer(than: older!))
        XCTAssertTrue(AppVersion.parse("1.9")!.sameRelease(as: AppVersion.parse("1.9.0")!))
        XCTAssertNil(AppVersion.parse("1.9.2a"))
        XCTAssertNil(AppVersion.parse(""))
        XCTAssertNil(AppVersion.parse("v"))
        XCTAssertNil(AppVersion.parse("1..2"))
    }

    func testTheDiskImageNameCarriesTheReleaseVersion() {
        XCTAssertEqual(AppUpdateFeed.version(inFileName: "ZImager-1.9.2-macOS.dmg"), AppVersion.parse("1.9.2"))
        XCTAssertNil(AppUpdateFeed.version(inFileName: "ZImager-1.9.2-macOS.zip"))
        XCTAssertNil(AppUpdateFeed.version(inFileName: "EditForth-2.8.4-macOS.dmg"))
    }

    func testTheCatalogKeepsTheOneMatchingDiskImage() throws {
        let digest = "sha256:def66e3074ce7df0b960cf8688f0ae9dfb83a8b873eafc2c8f78e565c675b203"
        let image = asset(
            name: "ZImager-1.9.2-macOS.dmg",
            url: "https://github.com/Win32Forth/ZImage/releases/download/v1.9.2/ZImager-1.9.2-macOS.dmg",
            size: 26_651_678,
            digest: digest
        )
        let zip = asset(
            name: "ZImage-1.9.2.zip",
            url: "https://github.com/Win32Forth/ZImage/archive/refs/tags/v1.9.2.zip",
            size: 100,
            digest: digest
        )
        let release = try AppUpdateFeed.release(from: catalog("\(zip),\(image)"))
        XCTAssertEqual(release.version, AppVersion.parse("1.9.2"))
        XCTAssertEqual(release.byteCount, 26_651_678)
        XCTAssertEqual(release.sha256, "def66e3074ce7df0b960cf8688f0ae9dfb83a8b873eafc2c8f78e565c675b203")
        XCTAssertEqual(
            release.downloadURL.absoluteString,
            "https://github.com/Win32Forth/ZImage/releases/download/v1.9.2/ZImager-1.9.2-macOS.dmg"
        )

        let upper = asset(
            name: "ZImager-1.9.2-macOS.dmg",
            url: "https://github.com/Win32Forth/ZImage/releases/download/v1.9.2/ZImager-1.9.2-macOS.dmg",
            size: 10,
            digest: "SHA256:DEF66E3074CE7DF0B960CF8688F0AE9DFB83A8B873EAFC2C8F78E565C675B203"
        )
        XCTAssertEqual(try AppUpdateFeed.release(from: catalog(upper)).sha256, release.sha256)
    }

    func testAReleaseWithoutOneTrustworthyImageIsRefused() {
        let digest = "sha256:" + String(repeating: "ab", count: 32)
        let good = asset(
            name: "ZImager-1.9.2-macOS.dmg",
            url: "https://github.com/Win32Forth/ZImage/releases/download/v1.9.2/ZImager-1.9.2-macOS.dmg",
            size: 10,
            digest: digest
        )
        let http = asset(
            name: "ZImager-1.9.2-macOS.dmg",
            url: "http://github.com/Win32Forth/ZImage/releases/download/v1.9.2/ZImager-1.9.2-macOS.dmg",
            size: 10,
            digest: digest
        )
        let other = asset(
            name: "ZImager-1.9.3-macOS.dmg",
            url: "https://github.com/Win32Forth/ZImage/releases/download/v1.9.3/ZImager-1.9.3-macOS.dmg",
            size: 10,
            digest: digest
        )
        let missingDigest = """
        {"name":"ZImager-1.9.2-macOS.dmg","browser_download_url":"https://github.com/Win32Forth/ZImage/releases/download/v1.9.2/ZImager-1.9.2-macOS.dmg","size":10}
        """
        assertNoRelease(catalog("\(good),\(good)"))
        assertNoRelease(catalog(http))
        assertNoRelease(catalog(other, tag: "v1.9.2"))
        assertNoRelease(catalog(missingDigest))
        assertNoRelease(catalog(good, draft: true))
        assertNoRelease(catalog(good, prerelease: true))
        assertNoRelease(catalog(""))
        assertNoRelease(catalog(asset(
            name: "ZImager-1.9.2-macOS.dmg",
            url: "https://github.com/Win32Forth/ZImage/releases/download/v1.9.2/ZImager-1.9.2-macOS.dmg",
            size: 500_000_000,
            digest: digest
        )))
        assertNoRelease(Data("{}".utf8))
    }

    func testDownloadHostsStayOnGitHub() {
        XCTAssertTrue(AppUpdateFeed.allows(URL(string: "https://api.github.com/repos/Win32Forth/ZImage/releases/latest")!))
        XCTAssertTrue(AppUpdateFeed.allows(URL(string: "https://github.com/Win32Forth/ZImage/releases/download/v1.9.2/ZImager-1.9.2-macOS.dmg")!))
        XCTAssertTrue(AppUpdateFeed.allows(URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/1")!))
        XCTAssertTrue(AppUpdateFeed.allows(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/1")!))
        XCTAssertFalse(AppUpdateFeed.allows(URL(string: "http://github.com/Win32Forth/ZImage/releases/download/v1.9.2/ZImager-1.9.2-macOS.dmg")!))
        XCTAssertFalse(AppUpdateFeed.allows(URL(string: "https://example.com/ZImager-1.9.2-macOS.dmg")!))
        XCTAssertFalse(AppUpdateFeed.allows(URL(string: "https://api.github.com/repos/Win32Forth/ZImage/releases/latest/extra")!))
        XCTAssertFalse(AppUpdateFeed.allows(URL(string: "https://github.com/Win32Forth/EditForth/releases/download/v2.8.4/EditForth-2.8.4-macOS.dmg")!))
        XCTAssertFalse(AppUpdateFeed.allows(URL(string: "https://evil.githubusercontent.com.example.com/a")!))
    }

    func testInstallReplacesADeveloperIDCopyAndLeavesAnXcodeCopy() {
        let applications = URL(fileURLWithPath: "/Applications/ZImager.app")
        let xcode = URL(fileURLWithPath: "/Users/me/Library/Developer/Xcode/DerivedData/ZImage/Build/Products/Debug/ZImager.app")
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/ZImager.app")
        XCTAssertTrue(AppUpdatePlace.isXcodeBuild(xcode))
        XCTAssertFalse(AppUpdatePlace.isXcodeBuild(applications))
        XCTAssertTrue(AppUpdatePlace.isTranslocated(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/ZImager.app")))
        XCTAssertFalse(AppUpdatePlace.isDiskImage(URL(fileURLWithPath: "/")))

        let replaced = AppUpdatePlace.destination(
            bundle: applications,
            onDiskImage: false,
            translocated: false,
            developerID: true,
            canInstall: { $0.path == applications.path }
        )
        XCTAssertEqual(replaced.path, applications.path)

        let fromXcode = AppUpdatePlace.destination(
            bundle: xcode,
            onDiskImage: false,
            translocated: false,
            developerID: true,
            canInstall: { _ in true }
        )
        XCTAssertEqual(fromXcode.path, applications.path)

        let fromDisk = AppUpdatePlace.destination(
            bundle: applications,
            onDiskImage: true,
            translocated: false,
            developerID: true,
            canInstall: { _ in true }
        )
        XCTAssertEqual(fromDisk.path, applications.path)

        let atHome = AppUpdatePlace.destination(
            bundle: applications,
            onDiskImage: false,
            translocated: false,
            developerID: true,
            canInstall: { _ in false }
        )
        XCTAssertEqual(atHome.path, home.path)

        XCTAssertEqual(
            AppUpdatePlace.note(bundle: applications, destination: applications),
            "Install replaces this copy, then reopens ZImager."
        )
        XCTAssertEqual(
            AppUpdatePlace.note(bundle: xcode, destination: applications),
            "Install puts the new ZImager in the Applications folder, then opens it. This copy stays where it is."
        )
        XCTAssertEqual(
            AppUpdatePlace.note(bundle: xcode, destination: home),
            "Install puts the new ZImager in Applications in your home folder, then opens it. This copy stays where it is."
        )
    }

    func testAWritableFolderCanReceiveTheApplication() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(AppUpdatePlace.canInstall(at: root.appendingPathComponent("ZImager.app")))
        let nested = root.appendingPathComponent("Applications", isDirectory: true).appendingPathComponent("ZImager.app")
        XCTAssertTrue(AppUpdatePlace.canInstall(at: nested))
    }

    func testSha256MatchesTheFileBytes() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zimage-update-\(UUID().uuidString).bin")
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(
            try AppUpdateFeed.sha256Hex(of: url),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    private func catalog(
        _ assets: String,
        tag: String = "v1.9.2",
        draft: Bool = false,
        prerelease: Bool = false
    ) -> Data {
        let json = """
        {"tag_name":"\(tag)","draft":\(draft),"prerelease":\(prerelease),"assets":[\(assets)]}
        """
        return Data(json.utf8)
    }

    private func asset(name: String, url: String, size: Int, digest: String) -> String {
        """
        {"name":"\(name)","browser_download_url":"\(url)","size":\(size),"digest":"\(digest)"}
        """
    }

    private func assertNoRelease(_ data: Data, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try AppUpdateFeed.release(from: data), file: file, line: line) { error in
            XCTAssertEqual(error as? AppUpdateError, .noRelease, file: file, line: line)
        }
    }
}
