import CryptoKit
import Foundation
import Vision

/// Little-endian float32 vector, standard base64. The helper stores this and refuses a zero vector.
enum IndexVector {
    static let maxDim = 2048

    static func pack(_ values: [Float]) -> String {
        var raw = Data(count: values.count * 4)
        for (index, value) in values.enumerated() {
            var bits = value.bitPattern.littleEndian
            let start = index * 4
            raw.replaceSubrange(start..<(start + 4), with: Data(bytes: &bits, count: 4))
        }
        return raw.base64EncodedString()
    }

    /// Scales `values` to length 1. A zero vector is left unchanged and reported as false.
    static func normalize(_ values: inout [Float]) -> Bool {
        var sum = 0.0
        for value in values {
            sum += Double(value) * Double(value)
        }
        guard sum > 0, sum.isFinite else { return false }
        let inv = 1 / sum.squareRoot()
        for index in values.indices {
            values[index] = Float(Double(values[index]) * inv)
        }
        return true
    }
}

/// One axis list shared by the photograph and the sentence.
struct ContentSpace: Sendable, Equatable {
    var model: String
    var labels: [String]

    static func make(labels: [String]) -> ContentSpace? {
        let cleaned = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty, cleaned.count <= IndexVector.maxDim else { return nil }
        let joined = cleaned.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(joined.utf8))
        let hex = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        return ContentSpace(model: "vision-\(hex)", labels: cleaned)
    }
}

/// The open folder is indexed until it has no pending rows. An empty folder is the whole library.
enum ContentIndexPlan {
    static let pageSize = 16

    static func folder(displayFolder: String, caughtUp: String) -> String {
        if caughtUp == displayFolder { return "" }
        return displayFolder
    }
}

/// Names the Mac currently offers for a photo search.
/// The words are not stored in the app. `VisionTaxonomy.load` reads them from macOS, so a later system list appears on its own.
enum ContentSuggest {
    static func matches(labels: [String], typed: String) -> [String] {
        let raw = typed.drop(while: { $0.isWhitespace })
        guard !raw.isEmpty else { return [] }
        let pieces = fragments(String(raw).lowercased())
        guard let prefix = pieces.last else { return [] }
        let required = pieces.dropLast().filter { $0.count >= 2 }
        var hits: [String] = []
        for label in labels {
            if label == VisionTaxonomy.unclassified { continue }
            let parts = ContentQuery.tokens(label)
            guard !parts.isEmpty else { continue }
            guard required.allSatisfy({ parts.contains($0) }) else { continue }
            if prefix.isEmpty || parts.contains(where: { $0.hasPrefix(prefix) }) {
                hits.append(label.replacingOccurrences(of: "_", with: " "))
            }
        }
        return hits
    }

    /// Words already typed, then the fragment still being typed. A trailing space leaves that fragment empty.
    private static func fragments(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for scalar in text.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        words.append(current)
        return words
    }
}

enum ContentIndexCopy {
    static var helperUpdate: String {
        "This server's helper needs the \(HelperRelease.version) update. Stop that helper, then use Update Helper. The mirror needs the same update after its helper is stopped."
    }

    static let labelMiss = "Those words are not among the image labels on this Mac. A search matches labels such as sunset or dog."
    static let noMatch = "No indexed photo in this folder matches."
    static let searchFailed = "The content search did not finish."
    static let stopping = "Stopping after the current photo."
    static let noLabels = "This Mac could not read its image labels."
}

/// Turns a sentence into the same axes the image classifier uses.
/// A word matches a label. This is not a picture-and-sentence model.
enum ContentQuery {
    /// A weaker match is left out of the grid.
    static let minimumScore = 0.2

    static func visible(_ matches: [(uid: String, score: Double)]) -> [String] {
        matches.compactMap { item in
            guard item.score >= minimumScore, item.score.isFinite else { return nil }
            return item.uid
        }
    }

    static func vector(labels: [String], text: String) -> [Float]? {
        let words = tokens(text)
        guard !words.isEmpty, !labels.isEmpty else { return nil }
        var values = [Float](repeating: 0, count: labels.count)
        var hit = false
        for (index, label) in labels.enumerated() {
            let parts = tokens(label)
            guard !parts.isEmpty, !parts.isDisjoint(with: words) else { continue }
            values[index] = 1
            hit = true
        }
        guard hit, IndexVector.normalize(&values) else { return nil }
        return values
    }

    static func tokens(_ text: String) -> Set<String> {
        var words: Set<String> = []
        var current = ""
        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if current.count >= 2 {
                words.insert(current)
                current = ""
            } else {
                current = ""
            }
        }
        if current.count >= 2 {
            words.insert(current)
        }
        return words
    }
}

/// The image labels built into macOS. No model file is added to the app.
enum VisionTaxonomy {
    static let unclassified = "unclassified"

    static func load() -> ContentSpace? {
        let request = VNClassifyImageRequest()
        request.revision = VNClassifyImageRequestRevision2
        guard let identifiers = try? request.supportedIdentifiers() else { return nil }
        var labels = Array(Set(identifiers)).sorted()
        if !labels.contains(unclassified) {
            labels.append(unclassified)
        }
        return ContentSpace.make(labels: labels)
    }

    /// Confidences for `space.labels`. A photograph with no label uses the last axis so the queue can move on.
    static func encode(jpeg: Data, space: ContentSpace) -> [Float]? {
        guard !jpeg.isEmpty else { return nil }
        let request = VNClassifyImageRequest()
        request.revision = VNClassifyImageRequestRevision2
        let handler = VNImageRequestHandler(data: jpeg, options: [:])
        try? handler.perform([request])
        var values = [Float](repeating: 0, count: space.labels.count)
        let index = Dictionary(uniqueKeysWithValues: space.labels.enumerated().map { ($1, $0) })
        for observation in request.results ?? [] {
            if let slot = index[observation.identifier], observation.confidence > 0 {
                values[slot] = Float(observation.confidence)
            }
        }
        if values.allSatisfy({ $0 == 0 }), let slot = index[unclassified] {
            values[slot] = 1
        }
        guard IndexVector.normalize(&values) else { return nil }
        return values
    }
}
