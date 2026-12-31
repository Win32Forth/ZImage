import AppKit
import ImageIO
import SwiftUI

/// Which column sits beside the photograph. The choice lasts for this session.
enum ImageSide: Hashable {
    case adjustments
    case info
    case status
}

/// Date, general, Exif, and TIFF facts read from the photograph on screen.
struct ImageInfoReport: Equatable, Sendable {
    var date: [String]
    var general: [String]
    var exif: [String]
    var tiff: [String]

    static let empty = ImageInfoReport(date: [], general: [], exif: [], tiff: [])
}

nonisolated enum ImageInfoFacts {
    /// Reads the file off the main thread. `video` uses the movie header for the container date.
    nonisolated static func read(_ url: URL, video: Bool) -> ImageInfoReport {
        if video {
            return readVideo(url)
        }
        return readStill(url)
    }

    private nonisolated static func readStill(_ url: URL) -> ImageInfoReport {
        let header = ReviewHeaderFacts.read(url)
        var date = [url.lastPathComponent]
        if header.opened {
            let tags = header.lines.filter { $0.hasPrefix("DateTime") }
            date.append(contentsOf: tags)
            if tags.isEmpty {
                date.append("No DateTimeOriginal, DateTimeDigitized, or DateTime tag was in the file header.")
            }
        } else {
            date.append(contentsOf: header.lines)
        }
        date.append(fileDateLine(url))
        date.append(fileSizeLine(url))
        let props = properties(of: url)
        return ImageInfoReport(
            date: date,
            general: generalLines(props),
            exif: groupLines(props, kCGImagePropertyExifDictionary),
            tiff: groupLines(props, kCGImagePropertyTIFFDictionary)
        )
    }

    private nonisolated static func readVideo(_ url: URL) -> ImageInfoReport {
        let movie = MovieHeaderFacts.read(url)
        var date = [url.lastPathComponent]
        var movieGeneral: [String] = []
        for line in movie.lines {
            if line.hasPrefix("Container created") || line.hasPrefix("The file could not") {
                date.append(line)
            } else {
                movieGeneral.append(line)
            }
        }
        date.append(fileDateLine(url))
        date.append(fileSizeLine(url))
        let props = properties(of: url)
        return ImageInfoReport(
            date: date,
            general: movieGeneral + generalLines(props),
            exif: groupLines(props, kCGImagePropertyExifDictionary),
            tiff: groupLines(props, kCGImagePropertyTIFFDictionary)
        )
    }

    private nonisolated static func fileDateLine(_ url: URL) -> String {
        guard let date = FolderOrganize.fileDate(of: url) else {
            return "No file date is stored."
        }
        let stamp = FolderOrganize.fileStamp(date)
        guard !stamp.isEmpty else { return "No file date is stored." }
        return "File date \(stamp)"
    }

    /// Decimal megabytes, the same line the folder Date panel shows.
    private nonisolated static func fileSizeLine(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        guard let bytes, bytes >= 0 else { return "No file size is stored." }
        return "File size \(String(format: "%.1f MB", Double(bytes) / 1_000_000))"
    }

    private nonisolated static func properties(of url: URL) -> [String: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) else { return [:] }
        return dictionary(props) ?? [:]
    }

    private nonisolated static let generalOrder = [
        "PixelWidth", "PixelHeight", "Orientation", "Depth",
        "ColorModel", "ProfileName", "DPIWidth", "DPIHeight",
    ]

    private nonisolated static func generalLines(_ props: [String: Any]) -> [String] {
        var rows: [(String, String)] = []
        for key in props.keys.sorted() where !key.hasPrefix("{") {
            guard let value = props[key], dictionary(value) == nil, let text = text(for: value) else { continue }
            rows.append((key, text))
        }
        rows.sort { left, right in
            let leftRank = generalOrder.firstIndex(of: left.0) ?? generalOrder.count
            let rightRank = generalOrder.firstIndex(of: right.0) ?? generalOrder.count
            if leftRank != rightRank { return leftRank < rightRank }
            return left.0 < right.0
        }
        return rows.map { "\($0.0)  \($0.1)" }
    }

    private nonisolated static func groupLines(_ props: [String: Any], _ key: CFString) -> [String] {
        guard let value = props[key as String], let group = dictionary(value) else { return [] }
        return flattened(group)
    }

    private nonisolated static func flattened(_ group: [String: Any], prefix: String = "") -> [String] {
        var lines: [String] = []
        for key in group.keys.sorted() {
            let name = prefix.isEmpty ? key : "\(prefix) \(key)"
            let value = group[key] as Any
            if let nested = dictionary(value) {
                lines.append(contentsOf: flattened(nested, prefix: name))
            } else if let text = text(for: value) {
                lines.append("\(name)  \(text)")
            }
        }
        return lines
    }

    private nonisolated static func dictionary(_ value: Any) -> [String: Any]? {
        if let typed = value as? [String: Any] { return typed }
        guard let raw = value as? NSDictionary else { return nil }
        var typed: [String: Any] = [:]
        for (key, item) in raw {
            guard let name = key as? String else { continue }
            typed[name] = item
        }
        return typed
    }

    private nonisolated static func text(for value: Any) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if value is Data { return nil }
        if let items = value as? [Any] {
            let parts = items.compactMap { text(for: $0) }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "Yes" : "No"
        }
        let double = number.doubleValue
        if double.isFinite, double == double.rounded(), abs(double) < 1e12 {
            return String(Int(double))
        }
        return String(format: "%g", double)
    }
}

/// Info tab. Date, General, Exif, and TIFF for the photograph on screen.
struct ImageInfoPanel: View {
    var fileURL: URL?
    var video: Bool
    var catalogLines: [String]
    @State private var facts = ImageInfoReport.empty
    @State private var dateCollapsed = false
    @State private var generalCollapsed = false
    @State private var exifCollapsed = false
    @State private var tiffCollapsed = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                if fileURL == nil {
                    Text("Open a photograph to see its date, general, Exif, and TIFF data.")
                        .font(.system(size: 13))
                        .foregroundStyle(ChromePalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    section("Date", lines: dateLines, collapsed: $dateCollapsed, empty: "No date is stored.")
                    rule
                    section("General", lines: facts.general, collapsed: $generalCollapsed, empty: "No general properties are stored.")
                    rule
                    section("Exif", lines: facts.exif, collapsed: $exifCollapsed, empty: "No Exif data is stored.")
                    rule
                    section("TIFF", lines: facts.tiff, collapsed: $tiffCollapsed, empty: "No TIFF data is stored.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(ChromePalette.panel)
        .accessibilityIdentifier("Image info")
        .task(id: loadKey) {
            await load()
        }
    }

    private var loadKey: String {
        "\(fileURL?.path ?? "")|\(video)"
    }

    private var dateLines: [String] {
        guard fileURL != nil else { return [] }
        var lines = facts.date
        guard !catalogLines.isEmpty else { return lines }
        let index = min(1, lines.count)
        lines.insert(contentsOf: catalogLines, at: index)
        return lines
    }

    private func section(_ title: String, lines: [String], collapsed: Binding<Bool>, empty: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorPanelHeader(title: title, collapsed: collapsed.wrappedValue) {
                collapsed.wrappedValue.toggle()
            }
            if !collapsed.wrappedValue {
                if lines.isEmpty {
                    line(empty)
                } else {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, text in
                        line(text)
                    }
                }
            }
        }
        .padding(EdgeInsets(top: InspectorMetrics.panelTopPadding, leading: 16, bottom: InspectorMetrics.panelBottomPadding, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var rule: some View {
        Rectangle()
            .fill(ChromePalette.hairline)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(ChromePalette.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func load() async {
        guard let fileURL else {
            facts = .empty
            return
        }
        let video = video
        let report = await Task.detached(priority: .userInitiated) {
            ImageInfoFacts.read(fileURL, video: video)
        }.value
        if self.fileURL == fileURL, self.video == video {
            facts = report
        }
    }
}

import SwiftUI

/// Images keeps the folder column as it is. Status shows the same task list as Image view.
enum FolderSide: Hashable {
    case images
    case status
}

/// Tasks that are running or waiting, and the sentences they left behind.
/// The top list is the work. The bottom list is the newest result first.
struct WorkStatusPanel: View {
    @Bindable var engine: WorkEngine
    @AppStorage("ZImage.statusSplit") private var fraction = 0.42

    var body: some View {
        GeometryReader { geo in
            let total = geo.size.height
            let handle: CGFloat = 8
            let room = max(total - handle, 0)
            let lowerBound = min(72, room / 2)
            let upperBound = max(lowerBound, room - lowerBound)
            let top = min(max(CGFloat(fraction) * room, lowerBound), upperBound)
            VStack(spacing: 0) {
                taskList
                    .frame(height: top)
                StatusSplitDivider(fraction: $fraction, span: room)
                resultList
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ChromePalette.panel)
        .accessibilityIdentifier("Status panel")
    }

    private var taskList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Tasks")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ChromePalette.ink)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
            if engine.active.isEmpty {
                Text("No task is running.")
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.muted)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityIdentifier("Status tasks empty")
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(engine.active) { item in
                            taskRow(item)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("Status tasks")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func taskRow(_ item: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.line)
                .font(.system(size: 13))
                .foregroundStyle(ChromePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(item.state.label) · \(item.lane.label) · \(item.priority.label)")
                .font(.system(size: 11))
                .foregroundStyle(ChromePalette.muted)
            if item.state == .running {
                if let fraction = item.fraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(ChromePalette.toolActive)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(ChromePalette.toolActive)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("Status task")
    }

    private var resultList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Results")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ChromePalette.ink)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 6)
            if engine.results.isEmpty {
                Text("No finished task yet.")
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.muted)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityIdentifier("Status results empty")
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(engine.results) { result in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.message)
                                    .font(.system(size: 13))
                                    .foregroundStyle(ChromePalette.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(result.failed ? "Failed" : "Completed")
                                    .font(.system(size: 11))
                                    .foregroundStyle(ChromePalette.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier(result.failed ? "Status failure" : "Status result")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("Status results")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The line between Tasks and Results. Drag it to give one list more of the column.
struct StatusSplitDivider: View {
    @Binding var fraction: Double
    var span: CGFloat
    @State private var start: Double?

    var body: some View {
        Rectangle()
            .fill(ChromePalette.hairline)
            .frame(height: 1)
            .frame(height: 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if start == nil { start = fraction }
                        let room = max(span, 1)
                        let next = (start ?? fraction) + Double(value.translation.height / room)
                        fraction = min(0.8, max(0.2, next))
                    }
                    .onEnded { _ in start = nil }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    NSCursor.resizeUpDown.set()
                case .ended:
                    NSCursor.arrow.set()
                }
            }
            .accessibilityLabel("Status split")
            .accessibilityIdentifier("Status splitter")
    }
}
