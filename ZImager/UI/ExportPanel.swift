import SwiftUI

/// Export choices. WebP, JPEG XL, and linear DNG are in this list.
struct ExportPanel: View {
    @Bindable var model: EditorModel
    @State private var container: ExportContainer = .jpeg
    @State private var quality: Double = ExportContainer.jpeg.defaultQuality
    @State private var bitDepth: Int = ExportContainer.jpeg.defaultBitDepth
    @State private var tiffCompression: TIFFCompression = .lzw
    @State private var tiffExtension = "tiff"
    @State private var lossless = false
    @State private var sizeChoice: ExportSizeChoice = .full
    @State private var customPixels = 2048

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export")
                .font(.system(size: 15, weight: .semibold))
                .accessibilityIdentifier("Export")
            Picker("Format", selection: $container) {
                ForEach(ExportContainer.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.menu)
            .accessibilityLabel("Format")
            .onChange(of: container) { _, newValue in
                quality = newValue.defaultQuality
                bitDepth = newValue.defaultBitDepth
                tiffCompression = .lzw
                tiffExtension = newValue.defaultExtension
                lossless = false
            }
            Picker("Size", selection: $sizeChoice) {
                Text("Full").tag(ExportSizeChoice.full)
                ForEach(ExportSizeChoice.presets, id: \.self) { pixels in
                    Text("\(pixels)").tag(ExportSizeChoice.pixels(pixels))
                }
                Text("Custom").tag(ExportSizeChoice.custom)
            }
            .pickerStyle(.menu)
            .accessibilityLabel("Size")
            .accessibilityIdentifier("Export size")
            if sizeChoice == .custom {
                TextField("Maximum pixels", value: $customPixels, format: IntegerFormatStyle<Int>.number.grouping(.never))
                    .accessibilityLabel("Maximum pixels")
                    .onChange(of: customPixels) { _, newValue in
                        let clamped = min(ExportSizeChoice.customCeiling, max(1, newValue))
                        if clamped != newValue { customPixels = clamped }
                    }
            }
            Text(sizeCopy)
                .font(.callout)
                .foregroundStyle(ChromePalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if container.offersLosslessToggle {
                Toggle("Lossless", isOn: $lossless)
                    .accessibilityLabel("Lossless")
            }
            if container.usesQualitySlider && !(container == .webp && lossless) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(qualityLabel)
                        .foregroundStyle(ChromePalette.muted)
                    Slider(value: $quality, in: container.qualityRange)
                        .accessibilityLabel("Quality")
                }
            }
            if container.allowsBitDepthChoice {
                Picker("Bit depth", selection: $bitDepth) {
                    Text("8-bit").tag(8)
                    Text("16-bit").tag(16)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Bit depth")
            }
            if container == .tiff {
                Picker("Compression", selection: $tiffCompression) {
                    ForEach(TIFFCompression.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Compression")
                Picker("Extension", selection: $tiffExtension) {
                    Text(".tiff").tag("tiff")
                    Text(".tif").tag("tif")
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Extension")
            }
            Text(currentRequest.panelCopy)
                .font(.callout)
                .foregroundStyle(ChromePalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { model.showsExportPanel = false }
                Button("Export") { model.exportStill(currentRequest) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(ChromePalette.panel)
        .foregroundStyle(ChromePalette.ink)
    }

    private var currentRequest: ExportRequest {
        var request = ExportRequest.standard(container)
        request.quality = quality
        request.bitDepth = bitDepth
        request.tiffCompression = tiffCompression
        request.fileExtension = container == .tiff ? tiffExtension : container.defaultExtension
        request.lossless = container.offersLosslessToggle && lossless
        request.maxLongEdge = sizeChoice.maxLongEdge(custom: customPixels)
        return request
    }

    private var sizeCopy: String {
        guard let edge = sizeChoice.maxLongEdge(custom: customPixels) else {
            return "Full size."
        }
        return "The longer side, width or height, is at most \(edge) pixels."
    }

    private var qualityLabel: String {
        if container == .webp {
            return "Quality \(Int(quality.rounded()))"
        }
        return "Quality \(String(format: "%.2f", quality))"
    }
}

/// Full keeps every pixel. A number is the maximum of the longer side.
nonisolated enum ExportSizeChoice: Hashable {
    case full
    case pixels(Int)
    case custom

    static let presets = [8192, 4096, 2560, 2048, 1920, 1280, 1024]
    static let customCeiling = 100_000

    func maxLongEdge(custom: Int) -> Int? {
        switch self {
        case .full:
            return nil
        case .pixels(let edge):
            return edge
        case .custom:
            return min(Self.customCeiling, max(1, custom))
        }
    }
}
