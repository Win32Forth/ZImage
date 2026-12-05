import AppKit
import Darwin
import Foundation
import Security

/// Download, check, and stage one GitHub disk image. The running app quits only after the staged copy has been accepted.
nonisolated enum AppUpdateWork {
    static func fetchLatest() async throws -> AppUpdateRelease {
        var request = URLRequest(url: AppUpdateFeed.latestURL)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw AppUpdateError.unreachable
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count < 2_000_000 else {
            throw AppUpdateError.unreachable
        }
        return try AppUpdateFeed.release(from: data)
    }

    static func download(_ release: AppUpdateRelease, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard AppUpdateFeed.allows(release.downloadURL) else { throw AppUpdateError.untrusted }
        var request = URLRequest(url: release.downloadURL)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 60
        let transfer = AppUpdateTransfer(expectedBytes: release.byteCount, progress: progress)
        let file = try await transfer.download(request)
        do {
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size == release.byteCount else { throw AppUpdateError.mismatch }
            let digest = try AppUpdateFeed.sha256Hex(of: file)
            guard digest == release.sha256 else { throw AppUpdateError.mismatch }
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            if error is AppUpdateError { throw error }
            throw AppUpdateError.mismatch
        }
    }

    /// Mounts the image, requires one notarized ZImager, and copies that app out of the image.
    /// `destination` is where the relaunch script copies the app after this process has exited.
    static func stage(dmg: URL, release: AppUpdateRelease, scratch: URL, destination _: URL) async throws -> URL {
        defer { try? FileManager.default.removeItem(at: dmg) }
        let mount = scratch.appendingPathComponent("mount", isDirectory: true)
        try await attach(dmg, at: mount)
        defer { eject(mount) }
        let app = try application(on: mount)
        guard bundleID(of: app) == AppUpdateFeed.bundleID else { throw AppUpdateError.untrusted }
        guard let found = version(of: app), found.sameRelease(as: release.version) else { throw AppUpdateError.untrusted }
        guard let running = AppUpdateFeed.runningVersion(), found.isNewer(than: running) else {
            throw AppUpdateError.untrusted
        }
        guard signatureAccepted(app) else { throw AppUpdateError.untrusted }
        let staged = scratch.appendingPathComponent("ZImager.app")
        try await copy(app, to: staged)
        guard signatureAccepted(staged) else { throw AppUpdateError.untrusted }
        return staged
    }

    static func runningPlace() -> (bundle: URL, destination: URL, note: String) {
        let bundle = Bundle.main.bundleURL
        let destination = AppUpdatePlace.destination(
            bundle: bundle,
            onDiskImage: AppUpdatePlace.isDiskImage(bundle),
            translocated: AppUpdatePlace.isTranslocated(bundle),
            developerID: developerIDSigned(bundle),
            canInstall: AppUpdatePlace.canInstall(at:)
        )
        return (bundle, destination, AppUpdatePlace.note(bundle: bundle, destination: destination))
    }

    private static var userAgent: String {
        let version = AppUpdateFeed.runningVersion()?.display ?? "1"
        return "ZImager/\(version) (com.Win32Forth.ZImager)"
    }

    private static func application(on mount: URL) throws -> URL {
        let items = try FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
        let apps = items.filter { $0.pathExtension == "app" }
        guard apps.count == 1, apps[0].lastPathComponent == "ZImager.app" else { throw AppUpdateError.untrusted }
        return apps[0]
    }

    private static func bundleID(of app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let dictionary = NSDictionary(contentsOf: plist)
        return dictionary?["CFBundleIdentifier"] as? String
    }

    private static func version(of app: URL) -> AppVersion? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let dictionary = NSDictionary(contentsOf: plist)
        let value = dictionary?["CFBundleShortVersionString"] as? String
        return value.flatMap(AppVersion.parse)
    }

    private static func attach(_ dmg: URL, at mount: URL) async throws {
        let result = try await run(
            "/usr/sbin/diskutil",
            ["image", "attach", "--readOnly", "--nobrowse", "--mountPoint", mount.path, dmg.path]
        )
        guard result.status == 0 else { throw AppUpdateError.installFailed }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: mount.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw AppUpdateError.installFailed
        }
    }

    private static func eject(_ mount: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["eject", mount.path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
    }

    private static func copy(_ app: URL, to destination: URL) async throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        let result = try await run("/usr/bin/ditto", [app.path, destination.path])
        guard result.status == 0 else { throw AppUpdateError.installFailed }
    }

    private static func run(_ launch: String, _ arguments: [String]) async throws -> (status: Int32, output: Data) {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launch)
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            process.waitUntilExit()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            return (process.terminationStatus, data)
        }.value
    }
}

/// Apple's notarization check for the app inside the disk image.
nonisolated enum AppUpdateSignature {
    static let downloaded = """
    anchor apple generic and identifier "com.Win32Forth.ZImager" \
    and certificate leaf[subject.OU] = "X5YCJL3LJ8" and notarized
    """

    /// Developer ID, as opposed to the Apple Development signature Xcode uses for a local build.
    static let developerID = """
    anchor apple generic and certificate leaf[subject.OU] = "X5YCJL3LJ8" \
    and certificate 1[field.1.2.840.113635.100.6.2.6] exists
    """

    static func accepted(_ requirement: String, app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess, let parsed else {
            return false
        }
        return SecStaticCodeCheckValidity(code, [], parsed) == errSecSuccess
    }
}

private nonisolated func signatureAccepted(_ app: URL) -> Bool {
    AppUpdateSignature.accepted(AppUpdateSignature.downloaded, app: app)
}

private nonisolated func developerIDSigned(_ app: URL) -> Bool {
    AppUpdateSignature.accepted(AppUpdateSignature.developerID, app: app)
}

/// A download that refuses a redirect onto a host other than GitHub's.
nonisolated final class AppUpdateTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedBytes: Int
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var resumed = false
    private var rejected = false
    private var session: URLSession?
    private var task: URLSessionDownloadTask?

    init(expectedBytes: Int, progress: @escaping @Sendable (Double) -> Void) {
        self.expectedBytes = expectedBytes
        self.progress = progress
    }

    func download(_ request: URLRequest) async throws -> URL {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.lock.lock()
                self.continuation = continuation
                self.lock.unlock()
                let task = session.downloadTask(with: request)
                self.task = task
                task.resume()
            }
        } onCancel: {
            self.task?.cancel()
            self.session?.invalidateAndCancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, AppUpdateFeed.allows(url) else {
            completionHandler(nil)
            finish(.failure(AppUpdateError.untrusted))
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let cap = min(Int64(max(expectedBytes, 0)), 500_000_000)
        if cap > 0, totalBytesWritten > cap {
            rejected = true
            downloadTask.cancel()
            return
        }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : Int64(expectedBytes)
        guard total > 0 else { return }
        progress(min(1, Double(totalBytesWritten) / Double(total)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if rejected { return }
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(.failure(AppUpdateError.unreachable))
            return
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZImager-update-\(UUID().uuidString).dmg")
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(AppUpdateError.installFailed))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if rejected {
            finish(.failure(AppUpdateError.mismatch))
        } else if let error {
            finish(.failure(error))
        }
        session.finishTasksAndInvalidate()
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let continuation = self.continuation
        let already = resumed
        if !already {
            resumed = true
            self.continuation = nil
        }
        lock.unlock()
        guard !already else { return }
        continuation?.resume(with: result)
    }
}

/// Starts the swap after this process has exited, so the bundle can be replaced.
nonisolated enum AppUpdateRelaunch {
    static func spawn(staged: URL, destination: URL) throws {
        let scratch = staged.deletingLastPathComponent()
        let script = scratch.appendingPathComponent("install.sh")
        try scriptText.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try detach(["/bin/sh", script.path, String(ProcessInfo.processInfo.processIdentifier), staged.path, destination.path, scratch.path])
    }

    private static let scriptText = """
    #!/bin/sh
    set -eu
    cd /
    pid="$1"
    src="$2"
    dest="$3"
    scratch="$4"
    mkdir -p "$HOME/Library/Logs"
    exec >>"$HOME/Library/Logs/ZImager-update.log" 2>&1
    echo "install $(date)"
    name=$(basename "$dest")
    if [ "$name" != "ZImager.app" ]; then
      echo "refused $dest"
      exit 1
    fi
    i=0
    while kill -0 "$pid" 2>/dev/null; do
      i=$((i + 1))
      if [ "$i" -gt 200 ]; then
        echo "timed out waiting for $pid"
        exit 1
      fi
      sleep 0.2
    done
    sleep 0.4
    parent=$(dirname "$dest")
    mkdir -p "$parent"
    incoming="${dest}.incoming"
    rm -rf "$incoming"
    /usr/bin/ditto "$src" "$incoming"
    rm -rf "$dest"
    mv "$incoming" "$dest"
    /usr/bin/xattr -dr com.apple.quarantine "$dest" || true
    /usr/bin/open "$dest"
    rm -rf "$scratch"
    """

    private static func detach(_ arguments: [String]) throws {
        var child: pid_t = 0
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw AppUpdateError.installFailed }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID)) == 0 else {
            throw AppUpdateError.installFailed
        }
        let copies = arguments.map { strdup($0) }
        defer { for copy in copies { free(copy) } }
        var argv: [UnsafeMutablePointer<CChar>?] = copies
        argv.append(nil)
        guard let path = argv[0] else { throw AppUpdateError.installFailed }
        let code: Int32 = argv.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return -1 }
            return posix_spawn(&child, path, nil, &attributes, base, environ)
        }
        guard code == 0 else { throw AppUpdateError.installFailed }
    }
}

/// The ZImager menu check, and the quiet check when the app opens.
@MainActor
@Observable
final class AppUpdateController {
    var phase: Phase = .idle
    var showsPanel = false
    var placeNote = "Install downloads the disk image, checks Apple's signature, then quits and reopens ZImager."
    private var pending: AppUpdateRelease?
    private var work: Task<Void, Never>?
    private var didAutoCheck = false

    enum Phase: Equatable {
        case idle
        case checking
        case available(String)
        case downloading(Double)
        case verifying
        case restarting
        case upToDate(String)
        case failed(String)
    }

    var busy: Bool {
        switch phase {
        case .checking, .downloading, .verifying, .restarting:
            return true
        case .idle, .available, .upToDate, .failed:
            return false
        }
    }

    func checkOnLaunch() {
        guard !didAutoCheck, !Self.underTest else { return }
        didAutoCheck = true
        begin(manual: false)
    }

    func checkFromMenu() {
        guard !busy else { return }
        begin(manual: true)
    }

    func install() {
        guard case .available = phase, let pending else { return }
        phase = .downloading(0)
        work?.cancel()
        work = Task { await self.perform(pending) }
    }

    func dismiss() {
        work?.cancel()
        work = nil
        pending = nil
        showsPanel = false
        phase = .idle
    }

    private func begin(manual: Bool) {
        work?.cancel()
        phase = .checking
        if manual { showsPanel = true }
        work = Task { await self.look(manual: manual) }
    }

    private func look(manual: Bool) async {
        do {
            let release = try await AppUpdateWork.fetchLatest()
            guard !Task.isCancelled else { return }
            guard let running = AppUpdateFeed.runningVersion() else {
                if manual {
                    phase = .failed("ZImager could not read its own version.")
                    showsPanel = true
                }
                return
            }
            guard release.version.isNewer(than: running) else {
                if manual {
                    phase = .upToDate(running.display)
                    showsPanel = true
                }
                return
            }
            pending = release
            let note = await Task.detached { AppUpdateWork.runningPlace().note }.value
            guard !Task.isCancelled else { return }
            placeNote = note
            phase = .available(release.version.display)
            showsPanel = true
        } catch {
            guard manual, !Self.stopped(error) else { return }
            phase = .failed((error as? LocalizedError)?.errorDescription ?? AppUpdateError.unreachable.localizedDescription)
            showsPanel = true
        }
    }

    private func perform(_ release: AppUpdateRelease) async {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZImager-update-\(UUID().uuidString)", isDirectory: true)
        var downloaded: URL?
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let place = await Task.detached { AppUpdateWork.runningPlace() }.value
            guard !Task.isCancelled else { throw CancellationError() }
            guard AppUpdatePlace.canInstall(at: place.destination) else { throw AppUpdateError.noRoom }
            phase = .downloading(0)
            let dmg = try await AppUpdateWork.download(release) { fraction in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard case .downloading = self.phase else { return }
                        self.phase = .downloading(fraction)
                    }
                }
            }
            downloaded = dmg
            guard !Task.isCancelled else { throw CancellationError() }
            phase = .verifying
            let staged = try await AppUpdateWork.stage(
                dmg: dmg,
                release: release,
                scratch: scratch,
                destination: place.destination
            )
            guard !Task.isCancelled else { throw CancellationError() }
            try AppUpdateRelaunch.spawn(staged: staged, destination: place.destination)
            phase = .restarting
            // The sheet refuses a normal quit while it is up. Leave on the next turn,
            // and exit if that quit comes back, so the staged copy can replace this app.
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
                exit(0)
            }
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            if let downloaded {
                try? FileManager.default.removeItem(at: downloaded)
            }
            guard !Self.stopped(error) else { return }
            phase = .failed((error as? LocalizedError)?.errorDescription ?? AppUpdateError.installFailed.localizedDescription)
            showsPanel = true
        }
    }

    private static func stopped(_ error: Error) -> Bool {
        if error is CancellationError || Task.isCancelled { return true }
        return (error as? URLError)?.code == .cancelled
    }

    private static var underTest: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestSessionIdentifier"] != nil
    }
}
