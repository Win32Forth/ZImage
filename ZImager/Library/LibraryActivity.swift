import Foundation

/// Catalog updates that still have to be written.
/// A library rescan keeps running. A move or a rename does not wait for it.
/// The list is the file `.zimage/mac-activities.json` under the library root, so it is still there after ZImager quits.
nonisolated enum LibraryActivity {
    struct Page: Codable, Equatable, Sendable {
        var prefix: String
        var paths: [String]
    }

    private struct Document: Codable {
        var pages: [Page]
    }

    /// The helper examines at most this many paths in one page.
    static let pageLimit = 2000
    private static let fileName = ".zimage/mac-activities.json"
    private static let fileLock = NSLock()
    /// A queue this long is rewritten in batches. Each page used to rewrite the whole file.
    private static let coalesceAfter = 50
    private static var cachedRoot: String?
    private static var cachedPages: [Page]?
    private static var unflushed = false

    static func hasWork(root: URL) -> Bool {
        let key = root.path
        fileLock.lock()
        if cachedRoot == key, let cachedPages {
            let work = !cachedPages.isEmpty
            fileLock.unlock()
            return work
        }
        fileLock.unlock()
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(fileName).path)
    }

    /// Pages already in memory for this library. Nil until a load has read the file.
    /// A click uses this and does not open the file.
    static func cached(root: URL) -> [Page]? {
        let key = root.path
        fileLock.lock()
        defer { fileLock.unlock() }
        guard cachedRoot == key else { return nil }
        return cachedPages
    }

    static func pageCount(root: URL) -> Int {
        let key = root.path
        fileLock.lock()
        if cachedRoot == key, let cachedPages {
            let count = cachedPages.count
            fileLock.unlock()
            return count
        }
        fileLock.unlock()
        return load(root: root).count
    }

    static func firstPage(root: URL) -> Page? {
        let key = root.path
        fileLock.lock()
        if cachedRoot == key, let cachedPages {
            let page = cachedPages.first
            fileLock.unlock()
            return page
        }
        fileLock.unlock()
        return load(root: root).first
    }

    /// One page per folder. Paths past the page limit spill into another page. A path outside Photos is left out.
    static func pages(paths: [String]) -> [Page] {
        var folders: [String] = []
        var grouped: [String: [String]] = [:]
        for raw in paths {
            guard let target = LibraryFlattenAdmit.target(relativePath: raw) else { continue }
            if grouped[target.folder] == nil {
                folders.append(target.folder)
                grouped[target.folder] = []
            }
            if grouped[target.folder]?.contains(target.relativePath) == false {
                grouped[target.folder]?.append(target.relativePath)
            }
        }
        var pages: [Page] = []
        for folder in folders {
            let listed = grouped[folder] ?? []
            var index = 0
            while index < listed.count {
                let end = min(index + pageLimit, listed.count)
                pages.append(Page(prefix: folder, paths: Array(listed[index..<end])))
                index = end
            }
        }
        return pages
    }

    static func load(root: URL) -> [Page] {
        let key = root.path
        fileLock.lock()
        if cachedRoot == key, let cachedPages {
            fileLock.unlock()
            return cachedPages
        }
        fileLock.unlock()
        let url = root.appendingPathComponent(fileName)
        let pages = read(url)
        fileLock.lock()
        if cachedRoot != key || cachedPages == nil {
            cachedRoot = key
            cachedPages = pages
            unflushed = false
        }
        let stored = cachedPages ?? pages
        fileLock.unlock()
        return stored
    }

    /// Adds these files to the list and writes it. Paths already listed stay once.
    static func enqueue(paths: [String], root: URL) {
        let url = root.appendingPathComponent(fileName)
        let key = root.path
        fileLock.lock()
        let prior: [Page]
        if cachedRoot == key, let cachedPages {
            prior = cachedPages
            fileLock.unlock()
        } else {
            fileLock.unlock()
            prior = read(url)
        }
        let merged = pages(paths: prior.flatMap(\.paths) + paths)
        store(merged, root: root, url: url)
    }

    /// Drops paths the catalog has recorded.
    static func remove(paths: [String], root: URL) {
        let url = root.appendingPathComponent(fileName)
        let key = root.path
        let drop = Set(paths)
        fileLock.lock()
        let prior: [Page]
        if cachedRoot == key, let cachedPages {
            prior = cachedPages
            fileLock.unlock()
        } else {
            fileLock.unlock()
            prior = read(url)
        }
        let kept: [Page]
        if let first = prior.first, Set(first.paths) == drop {
            kept = Array(prior.dropFirst())
        } else {
            kept = pages(paths: prior.flatMap(\.paths).filter { !drop.contains($0) })
        }
        store(kept, root: root, url: url)
    }

    /// Writes a large queue that has been changing in memory.
    static func flush(root: URL) {
        let url = root.appendingPathComponent(fileName)
        let key = root.path
        while true {
            fileLock.lock()
            guard cachedRoot == key, unflushed, let pages = cachedPages else {
                fileLock.unlock()
                return
            }
            unflushed = false
            fileLock.unlock()
            write(pages, url: url)
        }
    }

    private static func store(_ pages: [Page], root: URL, url: URL) {
        fileLock.lock()
        cachedRoot = root.path
        cachedPages = pages
        let hold = pages.count >= coalesceAfter
        if hold { unflushed = true }
        fileLock.unlock()
        if hold { return }
        write(pages, url: url)
        fileLock.lock()
        if cachedRoot == root.path, cachedPages == pages {
            unflushed = false
        }
        fileLock.unlock()
    }

    private static func read(_ url: URL) -> [Page] {
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(Document.self, from: data) else { return [] }
        return document.pages
    }

    private static func write(_ pages: [Page], url: URL) {
        if pages.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(Document(pages: pages)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// A move the catalog has not recorded yet. The key is the old path. The value is where the file is now.
nonisolated enum LibraryRelocation {
    private struct Document: Codable {
        var moved: [String: String]
    }

    private static let fileName = ".zimage/mac-relocations.json"
    private static let fileLock = NSLock()
    private static var cachedRoot: String?
    private static var cachedMoved: [String: String]?

    /// Reads the map once. A later lookup uses that copy and does not open the file.
    static func prepare(root: URL) {
        let key = root.path
        fileLock.lock()
        if cachedRoot == key, cachedMoved != nil {
            fileLock.unlock()
            return
        }
        fileLock.unlock()
        let moved = read(root.appendingPathComponent(fileName))
        fileLock.lock()
        if cachedRoot != key || cachedMoved == nil {
            cachedRoot = key
            cachedMoved = moved
        }
        fileLock.unlock()
    }

    static func remember(from sources: [String], to destinations: [String], root: URL) {
        guard !sources.isEmpty, sources.count == destinations.count else { return }
        var additions: [(String, String)] = []
        for index in sources.indices {
            let source = sources[index]
            let destination = destinations[index]
            guard source != destination else { continue }
            guard FolderLocate.regularFile(root: root, relative: destination) else { continue }
            additions.append((source, destination))
        }
        guard !additions.isEmpty else { return }
        prepare(root: root)
        let url = root.appendingPathComponent(fileName)
        fileLock.lock()
        var moved = cachedMoved ?? [:]
        for (source, destination) in additions {
            moved[source] = destination
        }
        cachedRoot = root.path
        cachedMoved = moved
        fileLock.unlock()
        write(moved, url: url)
    }

    static func lookup(_ stored: String, root: URL) -> String? {
        let key = root.path
        fileLock.lock()
        defer { fileLock.unlock() }
        guard cachedRoot == key else { return nil }
        return cachedMoved?[stored]
    }

    static func forget(_ stored: String, root: URL) {
        let key = root.path
        fileLock.lock()
        guard cachedRoot == key, var moved = cachedMoved, moved.removeValue(forKey: stored) != nil else {
            fileLock.unlock()
            return
        }
        cachedMoved = moved
        fileLock.unlock()
        write(moved, url: root.appendingPathComponent(fileName))
    }

    private static func read(_ url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(Document.self, from: data) else { return [:] }
        return document.moved
    }

    private static func write(_ moved: [String: String], url: URL) {
        if moved.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(Document(moved: moved)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// The file double-click opens. The catalog path is used when that file is still there.
/// A move into a subfolder is used when the catalog still names the old folder.
nonisolated enum FolderLocate {
    static func resolve(stored: String, root: URL) -> String {
        if regularFile(root: root, relative: stored) {
            LibraryRelocation.forget(stored, root: root)
            return stored
        }
        let renamed = FolderOrganize.readableRelative(stored) { candidate in
            regularFile(root: root, relative: candidate)
        }
        if renamed != stored, regularFile(root: root, relative: renamed) {
            return renamed
        }
        if let mapped = LibraryRelocation.lookup(stored, root: root) {
            if regularFile(root: root, relative: mapped) { return mapped }
            LibraryRelocation.forget(stored, root: root)
        }
        if let pending = pendingMatch(stored: stored, root: root) {
            LibraryRelocation.remember(from: [stored], to: [pending], root: root)
            return pending
        }
        if let nested = nestedMatch(stored: stored, root: root) {
            LibraryRelocation.remember(from: [stored], to: [nested], root: root)
            return nested
        }
        return stored
    }

    static func regularFile(root: URL, relative: String) -> Bool {
        guard let url = fileURL(root: root, relative: relative) else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func pendingMatch(stored: String, root: URL) -> String? {
        guard let pages = LibraryActivity.cached(root: root), pages.count <= 32 else { return nil }
        let name = (stored as NSString).lastPathComponent
        var found: String?
        for page in pages {
            for path in page.paths {
                guard path != stored, sameFileName(path, name), regularFile(root: root, relative: path) else { continue }
                if found != nil { return nil }
                found = path
            }
        }
        return found
    }

    /// One level under the catalog folder, then one level under its parent.
    /// Two copies of the same name stay unresolved.
    private static func nestedMatch(stored: String, root: URL) -> String? {
        let name = (stored as NSString).lastPathComponent
        let parent = (stored as NSString).deletingLastPathComponent
        switch uniqueChildFile(root: root, folder: parent, name: name) {
        case .found(let path):
            return path
        case .ambiguous:
            return nil
        case .none:
            break
        }
        let grandparent = (parent as NSString).deletingLastPathComponent
        guard grandparent != parent, grandparent != "Photos", !grandparent.isEmpty else { return nil }
        if case .found(let path) = uniqueChildFile(root: root, folder: grandparent, name: name) {
            return path
        }
        return nil
    }

    private enum ChildFind {
        case none
        case ambiguous
        case found(String)
    }

    private static func uniqueChildFile(root: URL, folder: String, name: String) -> ChildFind {
        guard let directory = fileURL(root: root, relative: folder) else { return .none }
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return .none }
        var found: String?
        for url in urls {
            let child = url.lastPathComponent
            if child.hasPrefix(".") || child == "_Removed" || child == "_Duplicates" || child == "_Review" { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
            let candidate = folder + "/" + child + "/" + name
            guard regularFile(root: root, relative: candidate) else { continue }
            if found != nil { return .ambiguous }
            found = candidate
        }
        if let found { return .found(found) }
        return .none
    }

    private static func sameFileName(_ path: String, _ name: String) -> Bool {
        (path as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame
    }

    private static func fileURL(root: URL, relative: String) -> URL? {
        guard relative.hasPrefix("Photos/"), !relative.contains(".."), !relative.contains("\\") else { return nil }
        let parts = relative.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.isEmpty }) else { return nil }
        return root.appending(path: relative)
    }
}

import Foundation

/// Where a task is allowed to run. Window work is one at a time on the main thread.
/// Catalog work is one page at a time, because the helper writes one page and then answers.
/// File work runs a few at a time. Those tasks read and write files off the main thread.
enum WorkLane: String, Sendable, Equatable {
    case window
    case catalog
    case file

    var label: String {
        switch self {
        case .window: "Window"
        case .catalog: "Catalog"
        case .file: "Files"
        }
    }

    var limit: Int { self == .file ? 3 : 1 }
}

/// A click outranks a catalog page. A running task is left alone until it awaits.
enum WorkPriority: Int, Sendable, Comparable, Equatable {
    case background = 0
    case user = 1

    static func < (lhs: WorkPriority, rhs: WorkPriority) -> Bool { lhs.rawValue < rhs.rawValue }

    var label: String { self == .user ? "Now" : "Background" }
}

enum WorkState: String, Sendable, Equatable {
    case queued
    case running

    var label: String { self == .queued ? "Queued" : "Running" }
}

/// One row in the task list.
struct WorkItem: Identifiable, Equatable, Sendable {
    var id: UUID
    var title: String
    var detail: String
    var done: Int
    var total: Int
    var fraction: Double?
    var state: WorkState
    var lane: WorkLane
    var priority: WorkPriority
    var key: String?
    var sequence: Int

    var line: String { detail.isEmpty ? title : detail }
}

/// One finished or failed task. The newest result is first.
struct WorkResult: Identifiable, Equatable, Sendable {
    var id: UUID
    var title: String
    var message: String
    var failed: Bool
    var finished: Date
}

/// The task list for the Status panel. The window submits work here.
/// A lane runs only as many tasks as it has slots. The same `key` never runs twice at once.
/// A task the caller already started uses `begin`. A task that should wait uses `submit`.
@MainActor
@Observable
final class WorkEngine {
    static let shared = WorkEngine()
    static let resultLimit = 200

    private(set) var active: [WorkItem] = []
    private(set) var results: [WorkResult] = []

    private var items: [UUID: WorkItem] = [:]
    private var operations: [UUID: @MainActor (UUID) async -> Void] = [:]
    private var order: [UUID] = []
    private var laneCount: [WorkLane: Int] = [:]
    private var heldKeys: Set<String> = []
    private var nextSequence = 0

    func task(_ id: UUID) -> WorkItem? { items[id] }

    /// Shows work that is already running. The lane slot is taken immediately.
    @discardableResult
    func begin(
        title: String,
        detail: String = "",
        lane: WorkLane,
        priority: WorkPriority,
        key: String? = nil,
        done: Int = 0,
        total: Int = 0,
        fraction: Double? = nil
    ) -> UUID {
        let id = add(
            title: title,
            detail: detail,
            lane: lane,
            priority: priority,
            key: key,
            state: .running,
            done: done,
            total: total,
            fraction: fraction
        )
        occupy(items[id])
        publish()
        return id
    }

    /// Queues work. It starts when the lane has a free slot and `key` is free.
    /// User priority starts before background work that is still queued.
    @discardableResult
    func submit(
        title: String,
        lane: WorkLane,
        priority: WorkPriority = .background,
        key: String? = nil,
        operation: @escaping @MainActor (UUID) async -> Void
    ) -> UUID {
        let id = add(title: title, detail: title, lane: lane, priority: priority, key: key, state: .queued, done: 0, total: 0, fraction: nil)
        operations[id] = operation
        pump()
        return id
    }

    /// Waits until `operation` has finished, including any time it spent queued.
    func run(
        title: String,
        lane: WorkLane,
        priority: WorkPriority = .background,
        key: String? = nil,
        operation: @escaping @MainActor (UUID) async -> Void
    ) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            _ = submit(title: title, lane: lane, priority: priority, key: key) { id in
                await operation(id)
                cont.resume()
            }
        }
    }

    func update(_ id: UUID, title: String, detail: String, done: Int, total: Int, fraction: Double?) {
        guard var item = items[id] else { return }
        item.title = title
        item.detail = detail
        item.done = done
        item.total = total
        item.fraction = fraction
        items[id] = item
        publish()
    }

    func finish(_ id: UUID, message: String) {
        close(id, message: message, failed: false, keep: true)
    }

    func fail(_ id: UUID, message: String) {
        close(id, message: message, failed: true, keep: true)
    }

    /// Removes a task that stopped without a sentence worth keeping.
    func drop(_ id: UUID) {
        close(id, message: "", failed: false, keep: false)
    }

    func record(title: String, message: String, failed: Bool) {
        guard !message.isEmpty else { return }
        push(title: title, message: message, failed: failed)
    }

    /// Keeps one task matched to a progress bar. A nil bar removes it.
    /// `keepResult` writes the last sentence when the bar had started counting.
    func reflect(existing: UUID?, meter: TouchupMeter?, lane: WorkLane, priority: WorkPriority, keepResult: Bool = false) -> UUID? {
        guard let meter else {
            guard let existing else { return nil }
            if keepResult, let item = items[existing], item.done > 0 || item.total > 0 {
                finish(existing, message: item.line)
            } else {
                drop(existing)
            }
            return nil
        }
        let recording = meter.title.hasPrefix("Recording the move")
        let useLane: WorkLane = recording ? .catalog : lane
        let usePriority: WorkPriority = recording ? .background : priority
        let detail = recording
            ? "Recording the move in the catalog, \(DuplicateCopy.count(meter.done)) of \(DuplicateCopy.count(meter.total))"
            : rescanProgressCaption(meter)
        if let existing, items[existing]?.lane == useLane {
            update(existing, title: meter.title, detail: detail, done: meter.done, total: meter.total, fraction: meter.fraction)
            return existing
        }
        if let existing { drop(existing) }
        return begin(
            title: meter.title,
            detail: detail,
            lane: useLane,
            priority: usePriority,
            done: meter.done,
            total: meter.total,
            fraction: meter.fraction
        )
    }

    /// A sentence with no bar. Empty text removes the task.
    func reflectText(existing: UUID?, title: String?, lane: WorkLane, priority: WorkPriority) -> UUID? {
        guard let title, !title.isEmpty else {
            if let existing { drop(existing) }
            return nil
        }
        if let existing {
            update(existing, title: title, detail: title, done: 0, total: 0, fraction: nil)
            return existing
        }
        return begin(title: title, detail: title, lane: lane, priority: priority)
    }

    /// Build previews and the same kind of note. While `active` is set, the note stays in the task list.
    /// The note that remains when the work stops is a result. "Reading this folder." is not, on its own.
    func syncNote(
        existing: UUID?,
        title: String,
        note: String?,
        active: Bool,
        lane: WorkLane,
        priority: WorkPriority
    ) -> UUID? {
        if active {
            let line = (note?.isEmpty == false) ? note! : title
            if let existing {
                update(existing, title: title, detail: line, done: 0, total: 0, fraction: nil)
                return existing
            }
            return begin(title: title, detail: line, lane: lane, priority: priority)
        }
        if let existing {
            if let note, !note.isEmpty {
                let failed = note == FolderPreviewBuild.filterNote || note == "No preview could be read."
                if failed {
                    fail(existing, message: note)
                } else {
                    finish(existing, message: note)
                }
            } else {
                drop(existing)
            }
            return nil
        }
        guard let note, !note.isEmpty, note != FolderPreviewBuild.reading, !note.hasPrefix("Building previews.") else {
            return nil
        }
        let failed = note == FolderPreviewBuild.filterNote || note == "No preview could be read."
        record(title: title, message: note, failed: failed)
        return nil
    }

    func reset() {
        items.removeAll()
        operations.removeAll()
        order.removeAll()
        results.removeAll()
        laneCount.removeAll()
        heldKeys.removeAll()
        active = []
    }

    private func add(
        title: String,
        detail: String,
        lane: WorkLane,
        priority: WorkPriority,
        key: String?,
        state: WorkState,
        done: Int,
        total: Int,
        fraction: Double?
    ) -> UUID {
        let id = UUID()
        let item = WorkItem(
            id: id,
            title: title,
            detail: detail.isEmpty ? title : detail,
            done: done,
            total: total,
            fraction: fraction,
            state: state,
            lane: lane,
            priority: priority,
            key: key,
            sequence: nextSequence
        )
        nextSequence += 1
        items[id] = item
        order.append(id)
        return id
    }

    private func canStart(_ item: WorkItem) -> Bool {
        if laneCount[item.lane, default: 0] >= item.lane.limit { return false }
        if let key = item.key, heldKeys.contains(key) { return false }
        return true
    }

    private func occupy(_ item: WorkItem?) {
        guard let item else { return }
        laneCount[item.lane, default: 0] += 1
        if let key = item.key { heldKeys.insert(key) }
    }

    private func release(_ item: WorkItem) {
        guard item.state == .running else { return }
        laneCount[item.lane] = max(0, laneCount[item.lane, default: 0] - 1)
        if let key = item.key { heldKeys.remove(key) }
    }

    private func pump() {
        let pending = order.filter { items[$0]?.state == .queued }
        let ranked = pending.sorted { lhs, rhs in
            guard let a = items[lhs], let b = items[rhs] else { return false }
            if a.priority != b.priority { return a.priority > b.priority }
            return a.sequence < b.sequence
        }
        for id in ranked {
            guard let item = items[id], item.state == .queued, canStart(item) else { continue }
            guard var started = items[id] else { continue }
            started.state = .running
            items[id] = started
            occupy(started)
            let operation = operations.removeValue(forKey: id)
            Task { @MainActor in
                if let operation {
                    await operation(id)
                }
                if self.items[id]?.state == .running {
                    self.finish(id, message: "Finished.")
                }
            }
        }
        publish()
    }

    private func close(_ id: UUID, message: String, failed: Bool, keep: Bool) {
        guard let item = items[id] else { return }
        release(item)
        items[id] = nil
        operations[id] = nil
        order.removeAll { $0 == id }
        if keep, !message.isEmpty {
            push(title: item.title, message: message, failed: failed)
        }
        publish()
        pump()
    }

    private func push(title: String, message: String, failed: Bool) {
        results.insert(
            WorkResult(id: UUID(), title: title, message: message, failed: failed, finished: Date()),
            at: 0
        )
        if results.count > Self.resultLimit {
            results.removeLast(results.count - Self.resultLimit)
        }
    }

    private func publish() {
        active = order.compactMap { items[$0] }.sorted { lhs, rhs in
            if lhs.state != rhs.state { return lhs.state == .running }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.sequence < rhs.sequence
        }
    }
}
