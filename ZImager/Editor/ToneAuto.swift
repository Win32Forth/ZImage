import Foundation

/// One channel of Auto Color. Black and white are display tone, 0...1.
/// Gamma is the Photoshop slider: a value above 1 lightens that channel.
nonisolated struct ChannelLevels: Codable, Equatable, Sendable {
    var black: Double = 0
    var gamma: Double = 1
    var white: Double = 1

    static let identity = ChannelLevels()

    var isIdentity: Bool {
        black <= 0.0005 && white >= 0.9995 && abs(gamma - 1) <= 0.01
    }

    /// Display-tone output for a display-tone input.
    func map(_ input: Double) -> Double {
        if input <= black { return 0 }
        if input >= white { return 1 }
        let span = max(white - black, 1e-6)
        let normalized = min(1, max(0, (input - black) / span))
        let power = 1 / min(9.99, max(0.1, gamma))
        return pow(normalized, power)
    }
}

/// Per-channel Levels row for Auto Color. Identity leaves the cast alone.
nonisolated struct ColorLevels: Codable, Equatable, Sendable {
    var red: ChannelLevels = .identity
    var green: ChannelLevels = .identity
    var blue: ChannelLevels = .identity

    static let identity = ColorLevels()

    var isIdentity: Bool {
        red.isIdentity && green.isIdentity && blue.isIdentity
    }
}

/// Levels Auto for the photograph before the current tone.
///
/// The numbers follow PhotoCraft's Levels default Auto (`brightness_contrast`)
/// and its Auto Color median gamma (`Kind::Color` in the same file).
/// Copyright (c) 2026 ArtCraft Team and the PhotoCraft contributors.
/// MIT OR Apache-2.0. https://github.com/storytold/photocraft
/// The notice is in Acknowledgements.txt. This file is a Swift rewrite, not their source.
nonisolated enum ToneAuto {
    /// Composite Levels row. Black and white are 8-bit input levels. Gamma is the
    /// Photoshop slider: a value above 1 lightens. The row is the same for red, green,
    /// and blue, so a color cast stays.
    struct Levels: Equatable, Sendable {
        var black: Double
        var gamma: Double
        var white: Double
    }

    /// The most either input may move in from the end. A contrast gain of about 1.25.
    private static let contrastMargin = 25.5
    private static let luma = [0.299, 0.587, 0.114]

    /// Three channel histograms of packed sRGB. Transparent pixels are skipped.
    /// Fewer than 32 opaque pixels returns nil, so Auto leaves the sliders alone.
    static func levels(rgba: [UInt8]) -> Levels? {
        guard let channels = histograms(rgba) else { return nil }
        return brightnessContrast(channels: channels)
    }

    /// Auto Color. Each channel's 0.1 percent ends, then a gamma that moves that
    /// channel's median toward the average of the three medians. The cast changes.
    static func colorLevels(rgba: [UInt8]) -> ColorLevels? {
        guard let channels = histograms(rgba) else { return nil }
        let medians = channels.map(median)
        let target = (medians[0] + medians[1] + medians[2]) / 3
        func row(_ histogram: [Int], median: Double) -> ChannelLevels {
            let ends = clipPoints(histogram)
            let span = max(ends.white - ends.black, 1e-3)
            let placed = min(0.98, max(0.02, (median - ends.black) / span))
            let want = min(0.98, max(0.02, (target - ends.black) / span))
            let gamma = min(9.99, max(0.1, log(placed) / log(want)))
            return ChannelLevels(black: ends.black, gamma: gamma, white: ends.white)
        }
        return ColorLevels(
            red: row(channels[0], median: medians[0]),
            green: row(channels[1], median: medians[1]),
            blue: row(channels[2], median: medians[2])
        )
    }

    /// Clears the six basic sliders and writes the Levels row onto the Spectrum handles.
    /// The sample is the picture before the current tone, so a leftover Exposure would
    /// apply the correction twice. Texture, details, clarity, dehaze, color, the curve,
    /// and the vignette stay.
    static func applying(_ levels: Levels, to tone: ToneState) -> ToneState {
        var next = tone
        next.exposureEV = 0
        next.brightness = 0
        next.contrast = 0
        next.highlights = 0
        next.shadows = 0
        next.whites = 0
        next.blacks = 0
        let low = levels.black / 255
        let high = max(low, levels.white / 255)
        // Spectrum's middle handle is the input that becomes middle gray.
        // Photoshop gamma g is Core Image power 1/g, which sits the handle at 0.5^g.
        let placed = pow(0.5, levels.gamma)
        let mid = low + placed * (high - low)
        next.spectrumLow = low
        next.spectrumHigh = high
        next.spectrumMid = min(max(low + SpectrumLevels.gap, mid), high - SpectrumLevels.gap)
        return next
    }

    /// Writes the per-channel rows and leaves Spectrum, the sliders, Temperature, and Tint.
    /// The sample is the picture before the current tone, so a second press replaces this row.
    static func applyingColor(_ levels: ColorLevels, to tone: ToneState) -> ToneState {
        var next = tone
        next.colorLevels = levels
        return next
    }

    /// Contrast moves both ends in by one margin, and only as far as the emptier end
    /// allows, capped at `contrastMargin`. An image that already reaches either end
    /// keeps 0 and 255. Brightness then moves the mean halfway, in log terms, toward
    /// middle gray. Samples on or outside the inputs do not count.
    private static func brightnessContrast(channels: [[Int]]) -> Levels {
        var pooled = [Int](repeating: 0, count: 256)
        for channel in channels {
            for level in 0..<256 {
                pooled[level] += channel[level]
            }
        }
        let margin: Double
        if let ends = clipBins(pooled) {
            margin = min(Double(min(ends.low, 255 - ends.high)), contrastMargin)
        } else {
            margin = 0
        }
        let inBlack = margin.rounded(.down)
        let inWhite = (255 - margin).rounded(.down)
        var weighted = 0.0
        var weights = 0.0
        for (channel, weight) in zip(channels, luma) {
            var sum = 0.0
            var samples = 0.0
            for level in 0..<256 {
                let value = Double(level)
                if value > inBlack, value < inWhite {
                    let count = Double(channel[level])
                    sum += value * count
                    samples += count
                }
            }
            if samples > 0 {
                weighted += weight * sum / samples
                weights += weight
            }
        }
        guard weights > 0 else {
            return Levels(black: inBlack, gamma: 1, white: inWhite)
        }
        let mean = (weighted / weights - inBlack) / (inWhite - inBlack)
        let target = (mean * 0.5).squareRoot()
        let raw = (mean > 0 && mean < 1) ? min(9.99, max(0.1, log(mean) / log(target))) : 1
        let gamma = (raw * 100).rounded() / 100
        return Levels(black: inBlack, gamma: gamma, white: inWhite)
    }

    private static func histograms(_ rgba: [UInt8]) -> [[Int]]? {
        guard rgba.count >= 8, rgba.count.isMultiple(of: 4) else { return nil }
        var red = [Int](repeating: 0, count: 256)
        var green = [Int](repeating: 0, count: 256)
        var blue = [Int](repeating: 0, count: 256)
        var total = 0
        var index = 0
        while index + 3 < rgba.count {
            if rgba[index + 3] > 0 {
                red[Int(rgba[index])] += 1
                green[Int(rgba[index + 1])] += 1
                blue[Int(rgba[index + 2])] += 1
                total += 1
            }
            index += 4
        }
        guard total >= 32 else { return nil }
        return [red, green, blue]
    }

    /// The central occupied bin, as display tone. An empty histogram is middle gray.
    private static func median(_ histogram: [Int]) -> Double {
        let total = histogram.reduce(0, +)
        if total == 0 { return 0.5 }
        var accumulated = 0
        for (index, value) in histogram.enumerated() {
            accumulated += value
            if accumulated * 2 >= total {
                return Double(index) / 255
            }
        }
        return 0.5
    }

    /// 0.1 percent ends as display tone. An empty or flat channel keeps 0 and 1.
    private static func clipPoints(_ histogram: [Int]) -> (black: Double, white: Double) {
        guard let ends = clipBins(histogram) else { return (0, 1) }
        return (Double(ends.low) / 255, Double(ends.high) / 255)
    }

    /// 0.1 percent of the samples, dropped from each end. Nil when the range is empty or flat.
    private static func clipBins(_ histogram: [Int]) -> (low: Int, high: Int)? {
        let total = histogram.reduce(0, +)
        if total == 0 { return nil }
        let limit = Int((Double(total) * 0.001).rounded(.towardZero))
        var accumulated = 0
        var low = 0
        while low < 255 && accumulated + histogram[low] <= limit {
            accumulated += histogram[low]
            low += 1
        }
        accumulated = 0
        var high = 255
        while high > 0 && accumulated + histogram[high] <= limit {
            accumulated += histogram[high]
            high -= 1
        }
        guard low < high else { return nil }
        return (low, high)
    }
}
