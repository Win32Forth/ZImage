import AppKit
import SwiftUI

/// Chooses the photos and whether they land in the open folder or in each photo's date folder.
struct ImportPanel: View {
    var destinationTitle: String
    var canUseSelectedFolder: Bool
    var offersDateFolders: Bool
    var cancel: () -> Void
    var start: (_ urls: [URL], _ useSelectedFolder: Bool) -> Void

    @State private var urls: [URL] = []
    @State private var useSelectedFolder = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Import")
                .font(.title2)
                .accessibilityIdentifier("Import")
            Text(offersDateFolders
                ? "The original photos stay where they are. The catalog records the copies after they are in place."
                : "The original photos stay where they are.")
                .font(.system(size: 13))
                .foregroundStyle(ChromePalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if offersDateFolders {
                Picker("Destination", selection: $useSelectedFolder) {
                    Text("Selected folder").tag(true)
                    Text("Each photo's date").tag(false)
                }
                .pickerStyle(.radioGroup)
                .accessibilityIdentifier("Import destination")
                Text(useSelectedFolder ? destinationTitle : "Each photo goes to Photos/YYYY/YYYY-MM-DD for its date. A photo with no date goes to Photos/_Review.")
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(destinationTitle)
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.ink)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            HStack {
                Button("Choose Images…") { urls = Self.chooseImages() }
                    .accessibilityIdentifier("Choose images")
                Text(urls.isEmpty ? "No images chosen." : "\(urls.count) images chosen.")
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.ink)
                    .accessibilityIdentifier("Import count")
            }
            HStack {
                Spacer()
                Button("Cancel") { cancel() }
                Button("Import") { start(urls, useSelectedFolder) }
                    .disabled(urls.isEmpty || (useSelectedFolder && !canUseSelectedFolder))
                    .accessibilityIdentifier("Start import")
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            useSelectedFolder = canUseSelectedFolder
        }
    }

    /// Photos, camera raw files, and PDFs. Other files are counted and left in place.
    static func chooseImages() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowsOtherFileTypes = true
        panel.prompt = "Choose"
        panel.message = "Choose the photos to import. The original files stay in place."
        guard panel.runModal() == .OK else { return [] }
        return panel.urls
    }
}

/// Copy progress. Clicks pass through it, so the rest of the window stays usable.
struct ImportProgressCard: View {
    var meter: TouchupMeter

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Import")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ChromePalette.ink)
            Text(meter.title)
                .font(.system(size: 13))
                .foregroundStyle(ChromePalette.ink)
                .lineLimit(2)
            if let fraction = meter.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView()
            }
            if meter.total > 0 {
                Text("\(meter.done) of \(meter.total)")
                    .font(.system(size: 13))
                    .foregroundStyle(ChromePalette.muted)
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .background(ChromePalette.panel)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(ChromePalette.toolActive, lineWidth: 2)
        )
        .allowsHitTesting(false)
        .accessibilityIdentifier("Import progress")
    }
}
