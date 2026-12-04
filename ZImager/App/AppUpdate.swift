import CryptoKit
import Foundation

/// A marketing version such as 1.9.2. Missing trailing parts compare as zero, so 1.9 and 1.9.0 are the same release.
nonisolated struct AppVersion: Equatable, Sendable {
    var parts: [Int]

    var display: String {
        parts.map(String.init).joined(separator: ".")
    }

    /// `1.9.2` and `v1.9.2`. A part that is not a whole number is refused.
    static func parse(_ raw: String) -> AppVersion? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("v"), text.dropFirst().first?.isNumber == true {
            text.removeFirst()
        }
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.allSatisfy(\.isNumber), let value = Int(piece) else { return nil }
            parts.append(value)
        }
        return AppVersion(parts: parts)
    }

    func isNewer(than other: AppVersion) -> Bool {
        let count = max(parts.count, other.parts.count)
        for index in 0..<count {
            let left = index < parts.count ? parts[index] : 0
            let right = index < other.parts.count ? other.parts[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    func sameRelease(as other: AppVersion) -> Bool {
        !isNewer(than: other) && !other.isNewer(than: self)
    }
}

/// The disk image named on the latest GitHub release.
nonisolated struct AppUpdateRelease: Equatable, Sendable {
    var version: AppVersion
    var downloadURL: URL
    var byteCount: Int
    var sha256: String
}

nonisolated enum AppUpdateError: Error, LocalizedError, Equatable {
    case unreachable
    case noRelease
    case mismatch
    case untrusted
    case noRoom
    case installFailed

    var errorDescription: String? {
        switch self {
        case .unreachable:
            return "GitHub could not be reached."
        case .noRelease:
            return "GitHub has no ZImager update."
        case .mismatch:
            return "The download did not match the release on GitHub."
        case .untrusted:
            return "The update is not a notarized ZImager from Thomas Zimmer."
        case .noRoom:
            return "ZImager could not prepare a place for the new copy."
        case .installFailed:
            return "The update could not be installed."
        }
    }
}

/// GitHub release rules for ZImager. The download has to be the disk image named for that release.
nonisolated enum AppUpdateFeed {
    static let bundleID = "com.Win32Forth.ZImager"
    static let teamID = "X5YCJL3LJ8"
    static let productName = "ZImager"
    static let latestURL = URL(string: "https://api.github.com/repos/Win32Forth/ZImage/releases/latest")!

    static func version(inFileName name: String) -> AppVersion? {
        let prefix = "ZImager-"
        let suffix = "-macOS.dmg"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        return AppVersion.parse(String(name.dropFirst(prefix.count).dropLast(suffix.count)))
    }

    /// The API address, the release file on github.com, and GitHub's release-asset host.
    static func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        if host == "api.github.com" {
            return url.path == "/repos/Win32Forth/ZImage/releases/latest"
        }
        if host == "github.com" {
            return url.path.hasPrefix("/Win32Forth/ZImage/releases/download/")
        }
        return host == "githubusercontent.com" || host.hasSuffix(".githubusercontent.com")
    }

    static func release(from data: Data) throws -> AppUpdateRelease {
        let decoded: GitHubLatest
        do {
            decoded = try JSONDecoder().decode(GitHubLatest.self, from: data)
        } catch {
            throw AppUpdateError.noRelease
        }
        if decoded.draft || decoded.prerelease { throw AppUpdateError.noRelease }
        guard let tag = AppVersion.parse(decoded.tag_name) else { throw AppUpdateError.noRelease }
        let matches = decoded.assets.compactMap { asset -> AppUpdateRelease? in
            guard let version = version(inFileName: asset.name), version.sameRelease(as: tag) else { return nil }
            guard asset.size > 0, asset.size < 500_000_000 else { return nil }
            guard let digest = sha256(fromDigest: asset.digest) else { return nil }
            guard let url = URL(string: asset.browser_download_url), allows(url) else { return nil }
            return AppUpdateRelease(version: version, downloadURL: url, byteCount: asset.size, sha256: digest)
        }
        guard matches.count == 1, let release = matches.first else { throw AppUpdateError.noRelease }
        return release
    }

    static func sha256(fromDigest digest: String?) -> String? {
        guard let digest else { return nil }
        let prefix = "sha256:"
        guard digest.lowercased().hasPrefix(prefix) else { return nil }
        let hex = digest.dropFirst(prefix.count).lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        return String(hex)
    }

    static func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The version written into this running copy.
    static func runningVersion() -> AppVersion? {
        let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return value.flatMap(AppVersion.parse)
    }
}

/// Where the new app is copied. A disk image, an App Translocation path, and an Xcode build stay where they are.
nonisolated enum AppUpdatePlace {
    static func isTranslocated(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().path.contains("/AppTranslocation/")
    }

    /// This SDK's public URL keys omit the disk-image flag. The volume still answers this name.
    static func isDiskImage(_ url: URL) -> Bool {
        var value: AnyObject?
        let key = URLResourceKey(rawValue: "_NSURLVolumeIsDiskImageKey")
        do {
            try (url as NSURL).getResourceValue(&value, forKey: key)
        } catch {
            return false
        }
        if let flag = value as? Bool { return flag }
        return (value as? NSNumber)?.boolValue == true
    }

    static func isXcodeBuild(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().path.contains("/DerivedData/")
    }

    static func destination(
        bundle: URL,
        onDiskImage: Bool,
        translocated: Bool,
        developerID: Bool,
        canInstall: (URL) -> Bool
    ) -> URL {
        let bundle = bundle.resolvingSymlinksInPath()
        if developerID, !onDiskImage, !translocated, !isXcodeBuild(bundle), canInstall(bundle) {
            return bundle
        }
        let applications = URL(fileURLWithPath: "/Applications/ZImager.app")
        if canInstall(applications) { return applications }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/ZImager.app")
    }

    static func canInstall(at app: URL) -> Bool {
        let parent = app.deletingLastPathComponent()
        let files = FileManager.default
        if !files.fileExists(atPath: parent.path) {
            return files.isWritableFile(atPath: parent.deletingLastPathComponent().path)
        }
        if files.isWritableFile(atPath: parent.path) { return true }
        return files.fileExists(atPath: app.path) && files.isDeletableFile(atPath: app.path)
    }

    static func note(bundle: URL, destination: URL) -> String {
        let bundlePath = bundle.resolvingSymlinksInPath().path
        let destinationPath = destination.resolvingSymlinksInPath().path
        if bundlePath == destinationPath {
            return "Install replaces this copy, then reopens ZImager."
        }
        if destinationPath == "/Applications/ZImager.app" {
            return "Install puts the new ZImager in the Applications folder, then opens it. This copy stays where it is."
        }
        return "Install puts the new ZImager in Applications in your home folder, then opens it. This copy stays where it is."
    }
}

nonisolated struct GitHubLatest: Decodable, Sendable {
    var tag_name: String
    var draft: Bool
    var prerelease: Bool
    var assets: [GitHubAsset]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tag_name = try container.decode(String.self, forKey: .tag_name)
        draft = try container.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try container.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        assets = try container.decodeIfPresent([GitHubAsset].self, forKey: .assets) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case tag_name
        case draft
        case prerelease
        case assets
    }
}

nonisolated struct GitHubAsset: Decodable, Sendable {
    var name: String
    var browser_download_url: String
    var size: Int
    var digest: String?
}
