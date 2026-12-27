import CoreGraphics
import CoreImage
import Foundation

// Value types for the edit log. Later PRs fill in behavior. They do not
// introduce these types again. Isolated from the main actor so the log can
// be replayed and tested without a window.

nonisolated struct LabColor: Codable, Equatable, Sendable {
    var L: Double
    var a: Double
    var b: Double
}

nonisolated struct SkinGrade: Codable, Equatable, Sendable {
    var presetID: String
    var sample: LabColor
    var target: LabColor
    var deltaA: Double
    var deltaB: Double
}

/// Slider positions. Zero is the identity photograph, except temperature,
/// whose identity is 6500 K, and the vignette midpoint and feather, whose
/// defaults are 0.5. Amount 0 leaves the vignette off. The curve starts linear.
/// `TonePipeline` maps these onto Core Image.
nonisolated struct ToneState: Codable, Equatable, Sendable {
    var exposureEV: Double = 0
    var brightness: Double = 0
    var contrast: Double = 0
    var highlights: Double = 0
    var shadows: Double = 0
    var whites: Double = 0
    var blacks: Double = 0
    var texture: Double = 0
    var clarity: Double = 0
    /// −1...1. A medium unsharp mask, between texture and clarity. Zero omits the filter.
    var details: Double = 0
    var dehaze: Double = 0
    var vibrance: Double = 0
    var saturation: Double = 0
    var temperature: Double = 6500
    var tint: Double = 0
    var skinGrade: SkinGrade? = nil
    /// Spectrum handles, in display tone from black to white. Identity is 0, 0.5, and 1.
    var spectrumLow: Double = 0
    var spectrumMid: Double = 0.5
    var spectrumHigh: Double = 1
    /// Per-channel Levels from Auto Color. Identity leaves the cast alone.
    var colorLevels: ColorLevels = .identity
    /// −1...1. Negative darkens the edges. Positive lightens them. Zero omits the vignette.
    var vignetteAmount: Double = 0
    /// 0...1. How far from the center the vignette starts. The default is the middle.
    var vignetteMidpoint: Double = 0.5
    /// −1...1. Zero is an ellipse on the frame. Negative follows the rectangle. Positive pulls toward a circle.
    var vignetteRoundness: Double = 0
    /// 0...1. The softness of the edge. The default is the middle.
    var vignetteFeather: Double = 0.5
    /// −1...1. Fraction of half the frame width. Positive moves the clear center right.
    var vignetteCenterX: Double = 0
    /// −1...1. Fraction of half the frame height. Positive moves the clear center up.
    var vignetteCenterY: Double = 0
    /// RGB, then red, green, and blue. The diagonal leaves the photograph alone.
    var curves: ToneCurves = .identity

    static let identity = ToneState()

    init(
        exposureEV: Double = 0,
        brightness: Double = 0,
        contrast: Double = 0,
        highlights: Double = 0,
        shadows: Double = 0,
        whites: Double = 0,
        blacks: Double = 0,
        texture: Double = 0,
        clarity: Double = 0,
        details: Double = 0,
        dehaze: Double = 0,
        vibrance: Double = 0,
        saturation: Double = 0,
        temperature: Double = 6500,
        tint: Double = 0,
        skinGrade: SkinGrade? = nil,
        spectrumLow: Double = 0,
        spectrumMid: Double = 0.5,
        spectrumHigh: Double = 1,
        colorLevels: ColorLevels = .identity,
        vignetteAmount: Double = 0,
        vignetteMidpoint: Double = 0.5,
        vignetteRoundness: Double = 0,
        vignetteFeather: Double = 0.5,
        vignetteCenterX: Double = 0,
        vignetteCenterY: Double = 0,
        curves: ToneCurves = .identity
    ) {
        self.exposureEV = exposureEV
        self.brightness = brightness
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.whites = whites
        self.blacks = blacks
        self.texture = texture
        self.clarity = clarity
        self.details = details
        self.dehaze = dehaze
        self.vibrance = vibrance
        self.saturation = saturation
        self.temperature = temperature
        self.tint = tint
        self.skinGrade = skinGrade
        self.spectrumLow = spectrumLow
        self.spectrumMid = spectrumMid
        self.spectrumHigh = spectrumHigh
        self.colorLevels = colorLevels
        self.vignetteAmount = vignetteAmount
        self.vignetteMidpoint = vignetteMidpoint
        self.vignetteRoundness = vignetteRoundness
        self.vignetteFeather = vignetteFeather
        self.vignetteCenterX = vignetteCenterX
        self.vignetteCenterY = vignetteCenterY
        self.curves = curves
    }

    private enum CodingKeys: String, CodingKey {
        case exposureEV
        case brightness
        case contrast
        case highlights
        case shadows
        case whites
        case blacks
        case texture
        case clarity
        case details
        case dehaze
        case vibrance
        case saturation
        case temperature
        case tint
        case skinGrade
        case spectrumLow
        case spectrumMid
        case spectrumHigh
        case colorLevels
        case vignetteAmount
        case vignetteMidpoint
        case vignetteRoundness
        case vignetteFeather
        case vignetteCenterX
        case vignetteCenterY
        case curves
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        exposureEV = try container.decode(Double.self, forKey: .exposureEV)
        brightness = try container.decode(Double.self, forKey: .brightness)
        contrast = try container.decode(Double.self, forKey: .contrast)
        highlights = try container.decode(Double.self, forKey: .highlights)
        shadows = try container.decode(Double.self, forKey: .shadows)
        whites = try container.decode(Double.self, forKey: .whites)
        blacks = try container.decode(Double.self, forKey: .blacks)
        texture = try container.decode(Double.self, forKey: .texture)
        clarity = try container.decode(Double.self, forKey: .clarity)
        details = try container.decodeIfPresent(Double.self, forKey: .details) ?? 0
        dehaze = try container.decode(Double.self, forKey: .dehaze)
        vibrance = try container.decode(Double.self, forKey: .vibrance)
        saturation = try container.decode(Double.self, forKey: .saturation)
        temperature = try container.decode(Double.self, forKey: .temperature)
        tint = try container.decode(Double.self, forKey: .tint)
        skinGrade = try container.decodeIfPresent(SkinGrade.self, forKey: .skinGrade)
        spectrumLow = try container.decodeIfPresent(Double.self, forKey: .spectrumLow) ?? 0
        spectrumMid = try container.decodeIfPresent(Double.self, forKey: .spectrumMid) ?? 0.5
        spectrumHigh = try container.decodeIfPresent(Double.self, forKey: .spectrumHigh) ?? 1
        colorLevels = try container.decodeIfPresent(ColorLevels.self, forKey: .colorLevels) ?? .identity
        vignetteAmount = try container.decodeIfPresent(Double.self, forKey: .vignetteAmount) ?? 0
        vignetteMidpoint = try container.decodeIfPresent(Double.self, forKey: .vignetteMidpoint) ?? 0.5
        vignetteRoundness = try container.decodeIfPresent(Double.self, forKey: .vignetteRoundness) ?? 0
        vignetteFeather = try container.decodeIfPresent(Double.self, forKey: .vignetteFeather) ?? 0.5
        vignetteCenterX = try container.decodeIfPresent(Double.self, forKey: .vignetteCenterX) ?? 0
        vignetteCenterY = try container.decodeIfPresent(Double.self, forKey: .vignetteCenterY) ?? 0
        curves = try container.decodeIfPresent(ToneCurves.self, forKey: .curves) ?? .identity
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(exposureEV, forKey: .exposureEV)
        try container.encode(brightness, forKey: .brightness)
        try container.encode(contrast, forKey: .contrast)
        try container.encode(highlights, forKey: .highlights)
        try container.encode(shadows, forKey: .shadows)
        try container.encode(whites, forKey: .whites)
        try container.encode(blacks, forKey: .blacks)
        try container.encode(texture, forKey: .texture)
        try container.encode(clarity, forKey: .clarity)
        try container.encode(details, forKey: .details)
        try container.encode(dehaze, forKey: .dehaze)
        try container.encode(vibrance, forKey: .vibrance)
        try container.encode(saturation, forKey: .saturation)
        try container.encode(temperature, forKey: .temperature)
        try container.encode(tint, forKey: .tint)
        try container.encodeIfPresent(skinGrade, forKey: .skinGrade)
        try container.encode(spectrumLow, forKey: .spectrumLow)
        try container.encode(spectrumMid, forKey: .spectrumMid)
        try container.encode(spectrumHigh, forKey: .spectrumHigh)
        try container.encode(colorLevels, forKey: .colorLevels)
        try container.encode(vignetteAmount, forKey: .vignetteAmount)
        try container.encode(vignetteMidpoint, forKey: .vignetteMidpoint)
        try container.encode(vignetteRoundness, forKey: .vignetteRoundness)
        try container.encode(vignetteFeather, forKey: .vignetteFeather)
        try container.encode(vignetteCenterX, forKey: .vignetteCenterX)
        try container.encode(vignetteCenterY, forKey: .vignetteCenterY)
        try container.encode(curves, forKey: .curves)
    }
}

nonisolated struct NormPoint: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
}

nonisolated struct CornerPin: Codable, Equatable, Sendable {
    var topLeft: NormPoint
    var topRight: NormPoint
    var bottomRight: NormPoint
    var bottomLeft: NormPoint
}

nonisolated struct LensSetting: Codable, Equatable, Sendable {
    var profileID: String
    var k1: Double
    var k2: Double
    var cylindricalFOV: Double?

    static let identity = LensSetting(profileID: "none", k1: 0, k2: 0, cylindricalFOV: nil)
}

nonisolated struct GeometryState: Codable, Equatable, Sendable {
    var quarterTurns: Int = 0
    /// Mirrors the left and right edges after the quarter-turns.
    var flipHorizontal: Bool = false
    /// Mirrors the top and bottom edges after the quarter-turns.
    var flipVertical: Bool = false
    var straightenDegrees: Double = 0
    var verticalKeystone: Double = 0
    var horizontalKeystone: Double = 0
    /// −1...1. Fraction of the frame width. Positive moves the photograph right.
    var offsetX: Double = 0
    /// −1...1. Fraction of the frame height. Positive moves the photograph up.
    var offsetY: Double = 0
    var corners: CornerPin? = nil
    var lens: LensSetting = .identity
    /// −1...1. Zero omits the filter. Positive is a fine unsharp mask.
    var sharpness: Double = 0

    static let identity = GeometryState()

    init(
        quarterTurns: Int = 0,
        straightenDegrees: Double = 0,
        verticalKeystone: Double = 0,
        horizontalKeystone: Double = 0,
        corners: CornerPin? = nil,
        lens: LensSetting = .identity,
        sharpness: Double = 0,
        offsetX: Double = 0,
        offsetY: Double = 0,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false
    ) {
        self.quarterTurns = quarterTurns
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.straightenDegrees = straightenDegrees
        self.verticalKeystone = verticalKeystone
        self.horizontalKeystone = horizontalKeystone
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.corners = corners
        self.lens = lens
        self.sharpness = sharpness
    }

    private enum CodingKeys: String, CodingKey {
        case quarterTurns
        case flipHorizontal
        case flipVertical
        case straightenDegrees
        case verticalKeystone
        case horizontalKeystone
        case offsetX
        case offsetY
        case corners
        case lens
        case sharpness
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        quarterTurns = try container.decode(Int.self, forKey: .quarterTurns)
        flipHorizontal = try container.decodeIfPresent(Bool.self, forKey: .flipHorizontal) ?? false
        flipVertical = try container.decodeIfPresent(Bool.self, forKey: .flipVertical) ?? false
        straightenDegrees = try container.decode(Double.self, forKey: .straightenDegrees)
        verticalKeystone = try container.decode(Double.self, forKey: .verticalKeystone)
        horizontalKeystone = try container.decode(Double.self, forKey: .horizontalKeystone)
        offsetX = try container.decodeIfPresent(Double.self, forKey: .offsetX) ?? 0
        offsetY = try container.decodeIfPresent(Double.self, forKey: .offsetY) ?? 0
        corners = try container.decodeIfPresent(CornerPin.self, forKey: .corners)
        lens = try container.decode(LensSetting.self, forKey: .lens)
        sharpness = try container.decodeIfPresent(Double.self, forKey: .sharpness) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(quarterTurns, forKey: .quarterTurns)
        try container.encode(flipHorizontal, forKey: .flipHorizontal)
        try container.encode(flipVertical, forKey: .flipVertical)
        try container.encode(straightenDegrees, forKey: .straightenDegrees)
        try container.encode(verticalKeystone, forKey: .verticalKeystone)
        try container.encode(horizontalKeystone, forKey: .horizontalKeystone)
        try container.encode(offsetX, forKey: .offsetX)
        try container.encode(offsetY, forKey: .offsetY)
        try container.encodeIfPresent(corners, forKey: .corners)
        try container.encode(lens, forKey: .lens)
        try container.encode(sharpness, forKey: .sharpness)
    }
}

/// One changed rectangle. `beforePNG` is the photograph under the repair. `afterPNG` is the repair.
/// Both are 16-bit device RGB, top row first, and cover only the pixels that changed.
nonisolated struct RepairTile: Codable, Equatable, Sendable {
    var beforePNG: Data
    var afterPNG: Data
    var minX: Int
    var minY: Int
    var width: Int
    var height: Int
}

/// The small pictures Undo and Redo paste. `frameToken` is the geometry and file they were taken from.
nonisolated struct RepairPatch: Codable, Equatable, Sendable {
    var tiles: [RepairTile]
    var rasterWidth: Int
    var rasterHeight: Int
    var frameToken: Int
    /// Strength the after picture was built at. A later Amount change does not match it.
    var strength: Double
}

nonisolated struct InpaintOp: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var maskPNG: Data
    var modelID: String
    var featherPx: Int
    /// 1 keeps the whole repair. 0 leaves the photo untouched. Older files omit this and mean 1.
    var strength: Double
    /// Present for repairs made after this picture was kept. Older repairs omit it and are filled again.
    var patch: RepairPatch?
    /// Quarter-turns of the picture this mask was drawn on.
    /// Nil means the mask already lines up with that picture. Older files omit it and mean the same.
    var maskQuarterTurns: Int?
    /// Left/right mirror of the picture this mask was drawn on. Nil means there was none.
    var maskFlipHorizontal: Bool?
    /// Top/bottom mirror of the picture this mask was drawn on. Nil means there was none.
    var maskFlipVertical: Bool?

    init(
        id: UUID,
        maskPNG: Data,
        modelID: String,
        featherPx: Int,
        strength: Double = 1,
        patch: RepairPatch? = nil,
        maskQuarterTurns: Int? = nil,
        maskFlipHorizontal: Bool? = nil,
        maskFlipVertical: Bool? = nil
    ) {
        self.id = id
        self.maskPNG = maskPNG
        self.modelID = modelID
        self.featherPx = featherPx
        self.strength = min(1, max(0, strength))
        self.patch = patch
        self.maskQuarterTurns = maskQuarterTurns
        self.maskFlipHorizontal = maskFlipHorizontal
        self.maskFlipVertical = maskFlipVertical
    }

    static func empty(id: UUID = UUID()) -> InpaintOp {
        InpaintOp(id: id, maskPNG: Data(), modelID: "lama-big-coreml-v1", featherPx: 8)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case maskPNG
        case modelID
        case featherPx
        case strength
        case patch
        case maskQuarterTurns
        case maskFlipHorizontal
        case maskFlipVertical
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedStrength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 1
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            maskPNG: try container.decode(Data.self, forKey: .maskPNG),
            modelID: try container.decode(String.self, forKey: .modelID),
            featherPx: try container.decode(Int.self, forKey: .featherPx),
            strength: decodedStrength,
            patch: try container.decodeIfPresent(RepairPatch.self, forKey: .patch),
            maskQuarterTurns: try container.decodeIfPresent(Int.self, forKey: .maskQuarterTurns),
            maskFlipHorizontal: try container.decodeIfPresent(Bool.self, forKey: .maskFlipHorizontal),
            maskFlipVertical: try container.decodeIfPresent(Bool.self, forKey: .maskFlipVertical)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(maskPNG, forKey: .maskPNG)
        try container.encode(modelID, forKey: .modelID)
        try container.encode(featherPx, forKey: .featherPx)
        try container.encode(strength, forKey: .strength)
        try container.encodeIfPresent(patch, forKey: .patch)
        try container.encodeIfPresent(maskQuarterTurns, forKey: .maskQuarterTurns)
        try container.encodeIfPresent(maskFlipHorizontal, forKey: .maskFlipHorizontal)
        try container.encodeIfPresent(maskFlipVertical, forKey: .maskFlipVertical)
    }
}

nonisolated struct EditState: Codable, Equatable, Sendable {
    var tone: ToneState = .identity
    var geometry: GeometryState = .identity
    var inpaints: [InpaintOp] = []
    /// Rectangle of the geometry output that remains. Nil leaves that output whole.
    var crop: NormRect? = nil

    static let identity = EditState()

    /// Keeps the crop and the repairs on the same part of the photograph when the picture turns or flips.
    /// The mask pixels stay as they were drawn. The first later turn or flip records the orientation they were drawn on.
    mutating func applyQuarterTurn(from previous: GeometryState, to geometry: GeometryState) {
        let delta = GeometryPipeline.wrap(geometry.quarterTurns - previous.quarterTurns)
        var carriedHorizontal = previous.flipHorizontal
        var carriedVertical = previous.flipVertical
        if delta % 2 == 1 {
            swap(&carriedHorizontal, &carriedVertical)
        }
        let extraHorizontal = geometry.flipHorizontal != carriedHorizontal
        let extraVertical = geometry.flipVertical != carriedVertical
        self.geometry = geometry
        guard delta != 0 || extraHorizontal || extraVertical else { return }
        if var crop {
            if delta != 0 {
                crop = CropRect.rotated(crop, quarterTurns: delta)
            }
            if extraHorizontal {
                crop = CropRect.mirroredHorizontally(crop)
            }
            if extraVertical {
                crop = CropRect.mirroredVertically(crop)
            }
            self.crop = crop
        }
        let captured = GeometryPipeline.wrap(previous.quarterTurns)
        for index in inpaints.indices {
            if inpaints[index].maskQuarterTurns == nil {
                inpaints[index].maskQuarterTurns = captured
            }
            if inpaints[index].maskFlipHorizontal == nil {
                inpaints[index].maskFlipHorizontal = previous.flipHorizontal
            }
            if inpaints[index].maskFlipVertical == nil {
                inpaints[index].maskFlipVertical = previous.flipVertical
            }
        }
    }

    static func replay(_ commands: [EditCommand]) -> EditState {
        var state = EditState.identity
        for command in commands {
            command.apply(to: &state)
        }
        return state
    }

    private enum CodingKeys: String, CodingKey {
        case tone
        case geometry
        case inpaints
        case crop
    }

    init(tone: ToneState = .identity, geometry: GeometryState = .identity, inpaints: [InpaintOp] = [], crop: NormRect? = nil) {
        self.tone = tone
        self.geometry = geometry
        self.inpaints = inpaints
        self.crop = crop
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tone = try container.decode(ToneState.self, forKey: .tone)
        geometry = try container.decode(GeometryState.self, forKey: .geometry)
        inpaints = try container.decode([InpaintOp].self, forKey: .inpaints)
        crop = try container.decodeIfPresent(NormRect.self, forKey: .crop)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tone, forKey: .tone)
        try container.encode(geometry, forKey: .geometry)
        try container.encode(inpaints, forKey: .inpaints)
        try container.encodeIfPresent(crop, forKey: .crop)
    }
}

nonisolated enum EditCommand: Codable, Equatable, Sendable {
    case keyframe(EditState)
    case setTone(ToneState, label: String)
    case setGeometry(GeometryState, label: String)
    case addInpaint(InpaintOp)
    case setInpaintStrength(id: UUID, strength: Double, label: String)
    case removeInpaint(UUID)
    case setCrop(NormRect)
    case pasteSettings(tone: ToneState, geometry: GeometryState)

    var historyTitle: String {
        switch self {
        case .keyframe:
            return "Earlier edits"
        case .setTone(_, let label):
            return label
        case .setGeometry(_, let label):
            return label
        case .addInpaint(let op):
            if op.modelID == InpaintModel.dust {
                return "Dust"
            }
            if op.modelID == InpaintModel.scratch {
                return "Scratches"
            }
            if op.modelID == InpaintModel.redEye {
                return "Red eye"
            }
            if op.modelID == InpaintModel.colorSelection {
                return "Remove object, color selection"
            }
            return "Remove object"
        case .setInpaintStrength(_, _, let label):
            return label
        case .removeInpaint:
            return "Restore object"
        case .setCrop:
            return "Crop"
        case .pasteSettings:
            return "Paste settings"
        }
    }

    var isKeyframe: Bool {
        if case .keyframe = self { return true }
        return false
    }

    func apply(to state: inout EditState) {
        switch self {
        case .keyframe(let snapshot):
            state = snapshot
        case .setTone(let tone, _):
            state.tone = tone
        case .setGeometry(let geometry, _):
            state.applyQuarterTurn(from: state.geometry, to: geometry)
        case .addInpaint(let op):
            state.inpaints.append(op)
        case .setInpaintStrength(let id, let strength, _):
            if let index = state.inpaints.firstIndex(where: { $0.id == id }) {
                state.inpaints[index].strength = min(1, max(0, strength))
            }
        case .removeInpaint(let id):
            state.inpaints.removeAll { $0.id == id }
        case .setCrop(let crop):
            state.crop = crop
        case .pasteSettings(let tone, let geometry):
            state.tone = tone
            state.geometry = geometry
        }
    }
}

nonisolated enum RenderPurpose: Equatable, Sendable {
    case proxy(longEdge: Int)
    case visibleTile(longEdge: Int)
    case exportTile(tile: CGRect)
}

nonisolated protocol EditRendering {
    func render(base: CIImage, state: EditState, purpose: RenderPurpose) throws -> CIImage
}
