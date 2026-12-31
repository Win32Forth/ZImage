import AppKit
import ImageIO
import SwiftUI

/// A side panel. A typed date is confidence 1.0. It does not open a modal.
struct DateInspector: View {
    @Bindable var browser: LibraryBrowser
    var allowsDateEdits = true
    @State private var captureText = ""
    @State private var header = ReviewHeaderFacts(opened: false, lines: [])
    @State private var fileDateLine = ""
    @State private var fileSizeLine = ""
    /// The file double-click opens, captured when this photo's location is about to be shown.
    @State private var locatedPath: String?
    @State private var confirmsOrganize = false
    @State private var organizeFolder = ""
    @State private var confirmsEmptyClean = false
    @State private var cleanFolder = ""
    @AppStorage(FolderPanelStore.preview) private var previewCollapsed = false
    @AppStorage(FolderPanelStore.date) private var dateCollapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                InspectorPanelHeader(title: "Preview", collapsed: previewCollapsed) { previewCollapsed.toggle() }
                if !previewCollapsed {
                    preview
                }
            }
            .padding(16)
            Rectangle()
                .fill(ChromePalette.hairline)
                .frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                InspectorPanelHeader(title: "Date", collapsed: dateCollapsed) { dateCollapsed.toggle() }
                if !dateCollapsed {
                    dateFacts
                }
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(ChromePalette.panel)
        .accessibilityIdentifier("Date inspector")
        .alert(
            "Organize \(organizeFolder)?",
            isPresented: $confirmsOrganize
        ) {
            Button("Continue") {
                Task { await browser.organizeDisplayFolder(repeating: true) }
            }
            Button("Yes") {
                Task { await browser.organizeDisplayFolder(repeating: false) }
            }
            .keyboardShortcut(.defaultAction)
            Button("No", role: .cancel) {}
        } message: {
            Text("This reads the first page of photos in this folder. A photo with a capture date goes to Photos/YYYY/YYYY-MM-DD. A photo with no capture date uses its file date for that folder, including photos already in Photos/_Review. A photo with neither date goes to Photos/_Review. A photo already in that year and day folder stays there. When DateTimeOriginal, DateTimeDigitized, or DateTime matches that folder and catalog confidence is 0.00, confidence becomes 1.00. A photo that moves and matches another file of the same size leaves a preview in Photos/_Duplicates. Yes does this page. When this folder has no photos of its own, Yes reads the first 200 photos in the folders inside it. Continue reads every page here and in the folders inside those folders. Photos/_Duplicates and Photos/_Removed are left alone. A dated event folder moves into Photos/YYYY as one folder. Its name becomes YYYY-MM-DD and the event name. A single-digit month or day becomes two digits. An underscore after the date becomes a space. A camera card token such as 100_PANA, 100SIGMA, 100_FUJI, 100_SONY, 100MSDCF, 101OLYMP, 100NCD60, or IMAGES is removed, including another three-digit number in front of the same kind of token. Files and folders inside that event folder stay as they are. When that name is already in the year folder, the two folders become one. A file name that is already there gains -2. A large folder can take a long time. No leaves every file where it is.")
        }
        .alert(
            "Clean empty folders in \(cleanFolder)?",
            isPresented: $confirmsEmptyClean
        ) {
            Button("Yes", role: .destructive) {
                let folder = cleanFolder
                Task { await browser.cleanEmptyDisplayFolder(folder) }
            }
            Button("No", role: .cancel) {}
        } message: {
            Text("This deletes Thumbs.db, desktop.ini, .DS_Store, and AppleDouble files in that folder and its subfolders. It also deletes a file with no extension when that file is not a photo or a video. It then deletes a folder that has nothing else in it. A photo or a video keeps its folder. No photo is deleted. Photos itself stays.")
        }
        .task(id: browser.selectedUID) {
            await showSelection()
        }
    }

    /// The slot stays one size so a new photo cannot change the scroll view's content size.
    /// That change was leaving the vertical bars half outside their clip.
    @ViewBuilder
    private var preview: some View {
        if browser.selectedUID != nil {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 180)
                .overlay {
                    if let uid = browser.selectedUID, let data = browser.displayImageData(uid: uid) {
                        JPEGImage(data: data)
                            .equatable()
                    } else {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(ChromePalette.hairline)
                            .overlay {
                                Text(previewCaption)
                                    .font(.system(size: 12))
                                    .foregroundStyle(ChromePalette.ink)
                                    .multilineTextAlignment(.center)
                                    .padding(8)
                            }
                    }
                }
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture {
                    guard let asset = selectedAsset else { return }
                    browser.showContainingFolder(of: asset)
                }
                .accessibilityIdentifier("Review preview")
                .help("Shows this photo's folder and selects the photo.")
        }
    }

    @ViewBuilder
    private var dateFacts: some View {
        if let asset = selectedAsset {
            let facts = ReviewCatalogFacts.lines(for: asset)
            let stored = asset.relPath
            if let stored, facts.first == stored {
                if let locatedPath {
                    pathLink(locatedPath, asset: asset)
                } else {
                    inspectorLine(stored)
                }
                ForEach(Array(facts.dropFirst()), id: \.self) { line in
                    inspectorLine(line)
                }
            } else {
                ForEach(facts, id: \.self) { line in
                    inspectorLine(line)
                }
            }
            ForEach(PathCapture.lines(for: locatedPath ?? stored), id: \.self) { line in
                inspectorLine(line)
            }
            ForEach(header.lines, id: \.self) { line in
                inspectorLine(line)
            }
            if !fileDateLine.isEmpty {
                inspectorLine(fileDateLine)
            }
            if !fileSizeLine.isEmpty {
                inspectorLine(fileSizeLine)
            }
            if header.opened && !header.hasDate && !selectedIsVideo {
                inspectorLine("No DateTimeOriginal, DateTimeDigitized, or DateTime tag was in the file header.")
            }
        } else {
            Text("Select a file to see its preview and the date stored for it.")
                .font(.system(size: 13))
                .foregroundStyle(ChromePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        if allowsDateEdits {
        TextField("YYYY-MM-DD or year", text: $captureText)
            .textFieldStyle(.roundedBorder)
        Button("Set date") {
            let typed = captureText
            Task { await browser.setCaptureDate(typed) }
        }
        .disabled(browser.dateTargets().isEmpty || browser.dateBusy || browser.organizeBusy || browser.removalBusy || browser.cleanBusy || browser.moveBusy || browser.mergeBusy)
        if browser.librarySection == "Photos" {
            HStack(spacing: 8) {
                Button("Organize") {
                    organizeFolder = browser.displayFolder
                    if !browser.nameFilter.isEmpty {
                        browser.notice = "Clear the name filter before Organize."
                    } else {
                        confirmsOrganize = true
                    }
                }
                .disabled(!browser.canOrganizeFirstPage() || browser.organizeBusy || browser.dateBusy || browser.removalBusy || browser.cleanBusy || browser.moveBusy || browser.mergeBusy)
                .accessibilityIdentifier("Organize")
                .help("Asks before it reads this folder. A photo with a capture date goes to Photos/YYYY/YYYY-MM-DD. A photo with no capture date uses its file date, including when this folder is Photos/_Review. A photo with neither date goes to Photos/_Review. A dated video goes to Photos/YYYY/YYYY-MM-DD Video. A video with no date stays. A file already in its chosen folder stays. A matching DateTimeOriginal, DateTimeDigitized, or DateTime can raise catalog confidence from 0.00 to 1.00. Yes does this page. When this folder has no photos of its own, Yes reads the first 200 photos in the folders inside it. Continue also reads the folders inside this folder. Photos/_Duplicates and Photos/_Removed are left alone. A dated event folder moves into Photos/YYYY as one folder. Its name becomes YYYY-MM-DD and the event name. A single-digit month or day becomes two digits. An underscore after the date becomes a space. A camera card token such as 100_PANA, 100SIGMA, 100_FUJI, 100_SONY, 100MSDCF, 101OLYMP, 100NCD60, or IMAGES is removed, including another three-digit number in front of the same kind of token. Files and folders inside that event folder stay as they are. When that name is already in the year folder, the two folders become one. A file name that is already there gains -2. No leaves every file where it is. A folder rescan does not turn this off.")
                Button("Stop") {
                    browser.stopOrganize()
                }
                .disabled(!browser.organizeBusy)
                .accessibilityIdentifier("Stop organize")
                .help("Stops after the photo now being read or moved. Photos already moved stay where they were put. The rest stay in this folder.")
            }
            Button("Clean") {
                cleanFolder = browser.displayFolder
                confirmsEmptyClean = true
            }
            .disabled(browser.organizeBusy || browser.dateBusy || browser.removalBusy || browser.cleanBusy || browser.rescanBusy || browser.moveBusy || browser.mergeBusy)
            .accessibilityIdentifier("Clean")
            .help("Deletes Thumbs.db, desktop.ini, .DS_Store, and AppleDouble files, and a file with no extension when it is not a photo or a video. Then deletes this folder and its subfolders when nothing else remains. A photo or a video keeps its folder.")
        }
        if showsUserConfidence {
            Text("Confidence 1.0")
                .font(.system(size: 13))
                .foregroundStyle(ChromePalette.ink)
        }
        }
    }

    private var previewCaption: String {
        guard let uid = browser.selectedUID, let cell = browser.cells[uid] else {
            return "Loading preview"
        }
        if cell.badge == "No preview" || cell.placeholder {
            return "No preview is stored for this file."
        }
        return "Loading preview"
    }

    private func pathLink(_ path: String, asset: LibraryAsset) -> some View {
        Button {
            browser.showContainingFolder(of: asset)
        } label: {
            Text(path)
                .font(.system(size: 12))
                .underline()
                .foregroundStyle(ChromePalette.toolActive)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("Photo path")
        .help("Shows this photo's folder and selects the photo.")
    }

    private func showSelection() async {
        header = ReviewHeaderFacts(opened: false, lines: [])
        fileDateLine = ""
        fileSizeLine = ""
        locatedPath = nil
        let uid = browser.selectedUID
        captureText = ReviewCatalogFacts.editableDate(selectedAsset?.captureTime)
        await browser.ensurePreview(for: uid)
        guard let uid, browser.selectedUID == uid, let asset = selectedAsset else { return }
        let stored = asset.relPath
        let root = browser.libraryRoot
        let video = selectedIsVideo
        let facts = await Task.detached(priority: .userInitiated) {
            let resolved: String? = {
                guard let stored else { return nil }
                let chosen = FolderLocate.resolve(stored: stored, root: root)
                guard FolderLocate.regularFile(root: root, relative: chosen) else { return nil }
                return chosen
            }()
            guard let resolved else {
                return (
                    ReviewHeaderFacts(opened: false, lines: []),
                    "",
                    "No file size is stored.",
                    Optional<String>.none
                )
            }
            let url = root.appending(path: resolved)
            let header = video ? MovieHeaderFacts.read(url) : ReviewHeaderFacts.read(url)
            return (header, FileDateFacts.line(for: url), FileSizeFacts.line(for: url), Optional(resolved))
        }.value
        if browser.selectedUID == uid {
            locatedPath = facts.3
            header = facts.0
            fileDateLine = facts.1
            fileSizeLine = facts.2
        }
    }

    private func inspectorLine(_ line: String) -> some View {
        Text(line)
            .font(.system(size: 12))
            .foregroundStyle(ChromePalette.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var selectedAsset: LibraryAsset? {
        guard let uid = browser.selectedUID else { return nil }
        if let asset = browser.reviewRows.first(where: { $0.uid == uid }) { return asset }
        if let asset = browser.contentHits?.first(where: { $0.uid == uid }) { return asset }
        if let asset = browser.rows.first(where: { $0.uid == uid }) { return asset }
        for group in browser.duplicateGroups {
            if let asset = group.members.first(where: { $0.uid == uid }) {
                return asset
            }
        }
        return nil
    }

    private var showsUserConfidence: Bool {
        if browser.notice == "Confidence 1.0" { return true }
        return selectedAsset?.captureSource == "user" || selectedAsset?.captureConfidence == 1
    }

    private var selectedIsVideo: Bool {
        guard let asset = selectedAsset else { return false }
        if asset.mediaClass == "video" { return true }
        let ext = (asset.ext ?? "").lowercased()
        return LibraryItemMenu.videoExtensions.contains(ext)
    }
}

/// Names a folder and moves the selected files there. It sits under Date in Folder view.
struct MoveFolderPanel: View {
    @Bindable var browser: LibraryBrowser
    @AppStorage(FolderPanelStore.move) private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorPanelHeader(
                title: "Move selected files to specified Folder",
                collapsed: collapsed,
                wrapsTitle: true
            ) { collapsed.toggle() }
            if !collapsed {
                TextField("Folder", text: $browser.moveFolderText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("Move folder name")
                    .help("A folder under Photos, or a path such as 2010/2010-05-31.")
                    .onSubmit { move() }
                Toggle("Sub-folder of this folder", isOn: $browser.moveSubfolder)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .disabled(browser.moveOpenFolder)
                    .accessibilityIdentifier("Sub-folder of this folder")
                Toggle("All Photos from folder", isOn: $browser.moveAllFromFolder)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("All Photos from folder")
                    .help("Moves every photo and video in this folder into the folder you type. Later pages are included. Subfolders stay. This folder stays. A matching file name gets -2.")
                HStack(spacing: 12) {
                    Toggle("Move current folder", isOn: $browser.moveOpenFolder)
                        .accessibilityIdentifier("Move current folder")
                        .help("Moves the open folder into the folder you type. The folder keeps its name. That folder has to be in the library already.")
                    Toggle("merge", isOn: $browser.mergeOpenFolder)
                        .disabled(!browser.moveOpenFolder)
                        .accessibilityIdentifier("Merge folders")
                        .help("When that folder already contains one with this name, moves the photos into it. A matching file name gets -2. This folder is left empty.")
                }
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
                .foregroundStyle(ChromePalette.ink)
                .onChange(of: browser.moveOpenFolder) { _, on in
                    if on {
                        browser.moveSubfolder = false
                        browser.moveAllFromFolder = false
                    }
                    if !on { browser.mergeOpenFolder = false }
                }
                .onChange(of: browser.moveAllFromFolder) { _, on in
                    if on {
                        browser.moveOpenFolder = false
                        browser.mergeOpenFolder = false
                    }
                }
                Button("Move to Folder") {
                    move()
                }
                .disabled(browser.moveFolderText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || (!browser.moveOpenFolder && !browser.moveAllFromFolder && browser.moveTargets().isEmpty)
                    || browser.moveBusy
                    || browser.dateBusy
                    || browser.organizeBusy
                    || browser.removalBusy
                    || browser.cleanBusy
                    || browser.mergeBusy)
                .accessibilityIdentifier("Move to Folder")
                Button("Remove selected") {
                    Task { await browser.moveSelected(to: "_Removed") }
                }
                .disabled(browser.moveTargets().isEmpty
                    || browser.moveBusy
                    || browser.dateBusy
                    || browser.organizeBusy
                    || browser.removalBusy
                    || browser.cleanBusy
                    || browser.mergeBusy)
                .accessibilityIdentifier("Remove selected")
                .help("Moves the selected files into Photos/_Removed. This is the same move as Move to Folder.")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(ChromePalette.panel)
        .accessibilityIdentifier("Move folder panel")
    }

    private func move() {
        let typed = browser.moveFolderText
        if browser.moveOpenFolder {
            let merging = browser.mergeOpenFolder
            Task { await browser.moveCurrentFolder(into: typed, merge: merging) }
            return
        }
        let nested = browser.moveSubfolder
        if browser.moveAllFromFolder {
            Task { await browser.moveAllPhotos(to: typed, subfolder: nested) }
            return
        }
        Task { await browser.moveSelected(to: typed, subfolder: nested) }
    }
}

/// The Disk folder column's move panel. Same controls as the server panel.
struct DiskMoveFolderPanel: View {
    @Bindable var model: EditorModel
    @State private var folderText = ""
    @State private var subfolder = false
    @State private var allPhotos = false
    @AppStorage(FolderPanelStore.move) private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorPanelHeader(
                title: "Move selected files to specified Folder",
                collapsed: collapsed,
                wrapsTitle: true
            ) { collapsed.toggle() }
            if !collapsed {
                TextField("Folder", text: $folderText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("Move folder name")
                    .help("A folder under the opened root, or a path such as 2010/2010-05-31.")
                    .onSubmit { move() }
                Toggle("Sub-folder of this folder", isOn: $subfolder)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("Sub-folder of this folder")
                Toggle("All Photos from folder", isOn: $allPhotos)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("All Photos from folder")
                    .help("Moves every photo and video in this folder into the folder you type. Subfolders stay. This folder stays. A matching file name gets -2.")
                Button("Move to Folder") {
                    move()
                }
                .disabled(folderText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || (!allPhotos && model.diskMoveTargets().isEmpty)
                    || model.folderRotateBusy
                    || model.exportBusy
                    || model.mergePreviewBusy
                    || model.showsDiskMergePreview)
                .accessibilityIdentifier("Move to Folder")
                Button("Remove selected") {
                    model.moveSelectedFolderFiles(to: "_Removed", subfolder: false)
                }
                .disabled(model.diskMoveTargets().isEmpty
                    || model.folderRotateBusy
                    || model.exportBusy
                    || model.mergePreviewBusy
                    || model.showsDiskMergePreview)
                .accessibilityIdentifier("Remove selected")
                .help("Moves the selected files into _Removed under the folder you opened. This is the same move as Move to Folder.")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(ChromePalette.panel)
        .accessibilityIdentifier("Move folder panel")
    }

    private func move() {
        if allPhotos {
            model.moveAllFolderFiles(to: folderText, subfolder: subfolder)
            return
        }
        model.moveSelectedFolderFiles(to: folderText, subfolder: subfolder)
    }
}

/// Creation time, duration, picture size, and codec from the movie header.
/// The first 1 MB and the last 1 MB are read. Frames are not decoded.
enum MovieHeaderFacts {
    private nonisolated static let window = 1 << 20
    private nonisolated static let quickTimeEpoch = Date(timeIntervalSince1970: -2_082_844_800)

    nonisolated static func read(_ url: URL) -> ReviewHeaderFacts {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ReviewHeaderFacts(opened: false, lines: ["The file could not be read from the library folder."])
        }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else {
            return ReviewHeaderFacts(opened: false, lines: ["The file could not be read from the library folder."])
        }
        let head = readRange(handle, offset: 0, count: min(size, UInt64(window)))
        var parsed = parse(head)
        if size > UInt64(window) {
            let tail = readRange(handle, offset: size - UInt64(window), count: UInt64(window))
            parsed.merge(parse(tail))
        }
        return ReviewHeaderFacts(opened: true, lines: parsed.lines())
    }

    private nonisolated static func readRange(_ handle: FileHandle, offset: UInt64, count: UInt64) -> [UInt8] {
        guard count > 0, (try? handle.seek(toOffset: offset)) != nil else { return [] }
        return [UInt8]((try? handle.read(upToCount: Int(count))) ?? Data())
    }

    private nonisolated struct Parsed: Sendable {
        var created: Date?
        var duration: Double?
        var width: Int?
        var height: Int?
        var videoCodec: String?
        var audioCodec: String?

        nonisolated mutating func merge(_ other: Parsed) {
            if created == nil { created = other.created }
            if duration == nil { duration = other.duration }
            if width == nil { width = other.width }
            if height == nil { height = other.height }
            if videoCodec == nil { videoCodec = other.videoCodec }
            if audioCodec == nil { audioCodec = other.audioCodec }
        }

        nonisolated func lines() -> [String] {
            var lines: [String] = []
            if let created {
                lines.append("Container created \(Self.stamp(created))")
            }
            if let duration, duration > 0 {
                lines.append(Self.durationLine(duration))
            }
            if let width, let height, width > 0, height > 0 {
                lines.append("\(width) × \(height)")
            }
            if let videoCodec { lines.append("Video codec \(videoCodec)") }
            if let audioCodec { lines.append("Audio codec \(audioCodec)") }
            if lines.isEmpty {
                lines.append("No duration, picture size, or creation time was in the movie header.")
            }
            return lines
        }

        private nonisolated static func stamp(_ date: Date) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            return String(
                format: "%04d-%02d-%02d %02d:%02d:%02d UTC",
                parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0
            )
        }

        private nonisolated static func durationLine(_ seconds: Double) -> String {
            if seconds < 60 {
                return String(format: "Duration %.1f s", seconds)
            }
            let total = Int(seconds.rounded())
            let hours = total / 3600
            let minutes = (total % 3600) / 60
            let secs = total % 60
            if hours > 0 {
                return String(format: "Duration %d:%02d:%02d", hours, minutes, secs)
            }
            return String(format: "Duration %d:%02d", minutes, secs)
        }
    }

    private nonisolated static func parse(_ buf: [UInt8]) -> Parsed {
        if let moov = moovPayload(buf) {
            return walk(moov, handler: nil)
        }
        return scan(buf)
    }

    private nonisolated static func moovPayload(_ buf: [UInt8]) -> [UInt8]? {
        let needle: [UInt8] = [0x6D, 0x6F, 0x6F, 0x76]
        var index = 0
        while index + 4 <= buf.count {
            guard let found = indexOf(needle, in: buf, from: index) else { return nil }
            if found >= 4 {
                let size32 = u32(buf, found - 4)
                if size32 == 1, found + 12 <= buf.count {
                    let large = u64(buf, found + 4)
                    if large >= 16 && large < 32 << 20 {
                        let start = found + 12
                        let end = min(buf.count, (found - 4) + Int(min(large, UInt64(buf.count))))
                        if start < end { return Array(buf[start..<end]) }
                    }
                } else if size32 >= 8 && size32 < 32 << 20 {
                    let start = found + 4
                    let end = min(buf.count, (found - 4) + Int(size32))
                    if start < end { return Array(buf[start..<end]) }
                }
            }
            index = found + 4
        }
        return nil
    }

    private nonisolated static func walk(_ buf: [UInt8], handler: String?) -> Parsed {
        var parsed = Parsed()
        var current = handler
        var offset = 0
        while offset + 8 <= buf.count {
            var size = Int(u32(buf, offset))
            let kind = ascii(buf, offset + 4, 4)
            var header = 8
            if size == 1, offset + 16 <= buf.count {
                let large = u64(buf, offset + 8)
                if large > UInt64(Int.max) { break }
                size = Int(large)
                header = 16
            }
            if size < header { break }
            let end = offset + size
            let payloadEnd = min(end, buf.count)
            guard offset + header <= payloadEnd else { break }
            let payload = Array(buf[(offset + header)..<payloadEnd])
            switch kind {
            case "mvhd":
                if let movie = mvhd(payload) {
                    parsed.created = movie.created
                    parsed.duration = movie.duration
                }
            case "tkhd":
                if let size = tkhd(payload), size.width > 0, size.height > 0 {
                    parsed.width = size.width
                    parsed.height = size.height
                }
            case "hdlr":
                if payload.count >= 12 { current = ascii(payload, 8, 4) }
            case "stsd":
                if let codec = stsd(payload) {
                    if current == "vide", parsed.videoCodec == nil { parsed.videoCodec = codec }
                    if current == "soun", parsed.audioCodec == nil { parsed.audioCodec = codec }
                }
            case "moov", "trak", "mdia", "minf", "stbl":
                parsed.merge(walk(payload, handler: current))
            default:
                break
            }
            if end > buf.count { break }
            offset = end
        }
        return parsed
    }

    private nonisolated static func scan(_ buf: [UInt8]) -> Parsed {
        var parsed = Parsed()
        var index = 0
        while index + 8 <= buf.count {
            let kind = ascii(buf, index, 4)
            if kind == "mvhd", let movie = mvhd(Array(buf[(index + 4)...])) {
                if parsed.created == nil { parsed.created = movie.created }
                if parsed.duration == nil { parsed.duration = movie.duration }
            } else if kind == "tkhd", let size = tkhd(Array(buf[(index + 4)...])), size.width > 0, size.height > 0 {
                if parsed.width == nil {
                    parsed.width = size.width
                    parsed.height = size.height
                }
            }
            index += 1
        }
        return parsed
    }

    private nonisolated static func mvhd(_ payload: [UInt8]) -> (created: Date, duration: Double)? {
        guard let version = payload.first else { return nil }
        let seconds: UInt64
        let scale: UInt32
        let duration: UInt64
        if version == 0 {
            guard payload.count >= 20 else { return nil }
            seconds = UInt64(u32(payload, 4))
            scale = u32(payload, 12)
            duration = UInt64(u32(payload, 16))
        } else if version == 1 {
            guard payload.count >= 32 else { return nil }
            seconds = u64(payload, 4)
            scale = u32(payload, 20)
            duration = u64(payload, 24)
        } else {
            return nil
        }
        if seconds == 0 || seconds > 200 * 365 * 24 * 3600 || scale == 0 { return nil }
        let created = quickTimeEpoch.addingTimeInterval(TimeInterval(seconds))
        return (created, Double(duration) / Double(scale))
    }

    private nonisolated static func tkhd(_ payload: [UInt8]) -> (width: Int, height: Int)? {
        guard let version = payload.first else { return nil }
        let start = version == 0 ? 76 : (version == 1 ? 88 : -1)
        guard start >= 0, payload.count >= start + 8 else { return nil }
        let width = Int((Double(u32(payload, start)) / 65536).rounded())
        let height = Int((Double(u32(payload, start + 4)) / 65536).rounded())
        return (width, height)
    }

    private nonisolated static func stsd(_ payload: [UInt8]) -> String? {
        guard payload.count >= 16, u32(payload, 4) >= 1 else { return nil }
        let codec = ascii(payload, 12, 4)
        return codec.isEmpty ? nil : codec
    }

    private nonisolated static func indexOf(_ needle: [UInt8], in buf: [UInt8], from start: Int) -> Int? {
        guard needle.count == 4, start >= 0 else { return nil }
        var index = start
        while index + 4 <= buf.count {
            if buf[index] == needle[0], buf[index + 1] == needle[1], buf[index + 2] == needle[2], buf[index + 3] == needle[3] {
                return index
            }
            index += 1
        }
        return nil
    }

    private nonisolated static func u32(_ buf: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 4 <= buf.count else { return 0 }
        return (UInt32(buf[offset]) << 24) | (UInt32(buf[offset + 1]) << 16) | (UInt32(buf[offset + 2]) << 8) | UInt32(buf[offset + 3])
    }

    private nonisolated static func u64(_ buf: [UInt8], _ offset: Int) -> UInt64 {
        guard offset + 8 <= buf.count else { return 0 }
        var value: UInt64 = 0
        for byte in buf[offset..<(offset + 8)] {
            value = (value << 8) | UInt64(byte)
        }
        return value
    }

    private nonisolated static func ascii(_ buf: [UInt8], _ offset: Int, _ count: Int) -> String {
        guard offset >= 0, offset + count <= buf.count else { return "" }
        return String(bytes: buf[offset..<(offset + count)], encoding: .ascii) ?? ""
    }
}

enum ReviewCatalogFacts {
    static func lines(for asset: LibraryAsset) -> [String] {
        var lines = [asset.relPath ?? asset.uid]
        if let time = asset.captureTime, !time.isEmpty {
            lines.append("Catalog date \(time)")
        } else {
            lines.append("No date is stored in the catalog.")
        }
        if let source = asset.captureSource, !source.isEmpty {
            lines.append("Catalog source \(source)")
        } else {
            lines.append("No capture source is stored.")
        }
        if let confidence = asset.captureConfidence {
            lines.append(String(format: "Catalog confidence %.2f", confidence))
        } else {
            lines.append("Catalog confidence is not stored.")
        }
        let kind = [asset.mediaClass, asset.ext].compactMap { $0 }.filter { !$0.isEmpty }
        if !kind.isEmpty {
            lines.append(kind.joined(separator: " "))
        }
        if let phase = asset.phase, !phase.isEmpty {
            lines.append("Phase \(phase)")
        }
        return lines
    }

    /// A stored year or calendar day, ready for the date field. An empty catalog date stays blank.
    static func editableDate(_ captureTime: String?) -> String {
        guard let captureTime, !captureTime.isEmpty else { return "" }
        if captureTime.count == 4, captureTime.allSatisfy(\.isNumber) {
            return captureTime
        }
        if captureTime.count >= 10 {
            let day = String(captureTime.prefix(10))
            if day.count == 10, day[day.index(day.startIndex, offsetBy: 4)] == "-", day[day.index(day.startIndex, offsetBy: 7)] == "-" {
                return day
            }
        }
        return captureTime
    }
}

enum FileDateFacts {
    /// The modification date, shown as a local date and time. Creation date is used when modification is missing.
    static func line(for url: URL) -> String {
        guard let date = FolderOrganize.fileDate(of: url) else {
            return "No file date is stored."
        }
        let stamp = FolderOrganize.fileStamp(date)
        guard !stamp.isEmpty else { return "No file date is stored." }
        return "File date \(stamp)"
    }
}

enum FileSizeFacts {
    /// Decimal megabytes, the same unit as the folder menu. A photo and a video use this line.
    static func line(for url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        guard let bytes, bytes >= 0 else { return "No file size is stored." }
        return "File size \(LibraryItemMenu.sizeLabel(bytes: bytes))"
    }
}

struct ReviewHeaderFacts: Equatable, Sendable {
    var opened: Bool
    var lines: [String]

    var hasDate: Bool {
        lines.contains { $0.hasPrefix("DateTime") }
    }

    nonisolated static func read(_ url: URL) -> ReviewHeaderFacts {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return ReviewHeaderFacts(opened: false, lines: ["The file could not be read from the library folder."])
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return ReviewHeaderFacts(opened: true, lines: [])
        }
        var lines: [String] = []
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String, !date.isEmpty {
                lines.append("DateTimeOriginal \(date)")
            }
            if let date = exif[kCGImagePropertyExifDateTimeDigitized] as? String, !date.isEmpty {
                lines.append("DateTimeDigitized \(date)")
            }
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let date = tiff[kCGImagePropertyTIFFDateTime] as? String, !date.isEmpty {
            lines.append("DateTime \(date)")
        }
        if let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 {
            lines.append("\(width) × \(height)")
        }
        return ReviewHeaderFacts(opened: true, lines: lines)
    }
}
