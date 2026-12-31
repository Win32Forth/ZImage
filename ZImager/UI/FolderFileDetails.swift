import AppKit
import SwiftUI

/// The Disk folder column's image details. The same facts the library date panel reads from a file.
struct FolderFileDetails: View {
    @Bindable var model: EditorModel
    @State private var header = ReviewHeaderFacts(opened: false, lines: [])
    @State private var fileDateLine = ""
    @State private var fileSizeLine = ""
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
        .task(id: model.selectedFolderKey) {
            await showSelection()
        }
    }

    @ViewBuilder
    private var dateFacts: some View {
        if let entry {
            line(entry.name)
            if entry.isDirectory {
                line(entry.url.path)
            } else {
                pathLink(entry)
            }
            if entry.isDirectory {
                line(model.sizeLabel(for: entry))
            } else if !fileSizeLine.isEmpty {
                line(fileSizeLine)
            }
            if entry.isVideo {
                line("Video")
            }
            ForEach(header.lines, id: \.self) { item in
                line(item)
            }
            if !fileDateLine.isEmpty {
                line(fileDateLine)
            }
            if header.opened && !header.hasDate && !entry.isVideo {
                line("No DateTimeOriginal, DateTimeDigitized, or DateTime tag was in the file header.")
            }
        } else {
            Text("Select a file to see its preview and the dates in the file.")
                .font(.system(size: 13))
                .foregroundStyle(ChromePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pathLink(_ entry: FolderEntry) -> some View {
        Button {
            model.showContainingFolder(of: entry)
        } label: {
            Text(entry.url.path)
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

    @ViewBuilder
    private var preview: some View {
        if let entry, !entry.isDirectory {
            previewPicture
                .contentShape(Rectangle())
                .onTapGesture {
                    model.showContainingFolder(of: entry)
                }
                .help("Shows this photo's folder and selects the photo.")
        } else {
            previewPicture
        }
    }

    @ViewBuilder
    private var previewPicture: some View {
        if let entry, let data = model.editedPreviewData(for: entry), let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 180)
        } else if let entry, let jpeg = model.previewJPEG(for: entry), let image = NSImage(contentsOf: jpeg) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 180)
        } else if entry != nil {
            RoundedRectangle(cornerRadius: 4)
                .fill(ChromePalette.hairline)
                .frame(height: 120)
                .overlay {
                    Text("Loading preview")
                        .font(.system(size: 12))
                        .foregroundStyle(ChromePalette.ink)
                }
        }
    }

    private var entry: FolderEntry? {
        guard let key = model.selectedFolderKey else { return nil }
        return model.folderEntries.first { $0.id == key }
    }

    private func showSelection() async {
        header = ReviewHeaderFacts(opened: false, lines: [])
        fileDateLine = ""
        fileSizeLine = ""
        guard let entry else { return }
        let key = entry.id
        let url = entry.url
        let video = entry.isVideo
        let file = !entry.isDirectory
        let facts = await Task.detached(priority: .userInitiated) {
            let header = video ? MovieHeaderFacts.read(url) : ReviewHeaderFacts.read(url)
            let size = file ? FileSizeFacts.line(for: url) : ""
            return (header, FileDateFacts.line(for: url), size)
        }.value
        if model.selectedFolderKey == key {
            header = facts.0
            fileDateLine = facts.1
            fileSizeLine = facts.2
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(ChromePalette.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
