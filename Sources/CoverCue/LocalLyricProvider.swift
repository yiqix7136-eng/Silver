import AVFoundation
import Foundation

struct LyricCue: Sendable {
    let time: Double?
    let text: String
}

enum LocalLyricProvider {
    static func cues(for audioURL: URL) async -> [LyricCue] {
        let sidecar = audioURL.deletingPathExtension().appendingPathExtension("lrc")
        if let contents = try? String(contentsOf: sidecar, encoding: .utf8) {
            let parsed = parse(contents)
            if !parsed.isEmpty { return parsed }
        }

        let asset = AVURLAsset(url: audioURL)
        var metadata = (try? await asset.load(.metadata)) ?? []
        let formats = (try? await asset.load(.availableMetadataFormats)) ?? []
        for format in formats where format == .iTunesMetadata || format == .id3Metadata {
            metadata.append(contentsOf: (try? await asset.loadMetadata(for: format)) ?? [])
        }
        for item in metadata where item.identifier == .iTunesMetadataLyrics ||
            item.identifier == .id3MetadataUnsynchronizedLyric {
            if let value = try? await item.load(.stringValue) {
                let parsed = parse(value)
                if !parsed.isEmpty { return parsed }
            }
        }
        return []
    }

    private static func parse(_ source: String) -> [LyricCue] {
        let pattern = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]"#)
        var timed: [LyricCue] = []
        var plain: [LyricCue] = []
        for rawLine in source.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            let matches = pattern.matches(in: line, range: range)
            let text = pattern.stringByReplacingMatches(in: line, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !matches.isEmpty {
                guard !text.isEmpty else { continue }
                for match in matches {
                    guard let minuteRange = Range(match.range(at: 1), in: line),
                          let secondRange = Range(match.range(at: 2), in: line),
                          let minutes = Double(line[minuteRange]),
                          let seconds = Double(line[secondRange]) else { continue }
                    var fraction = 0.0
                    if let fractionRange = Range(match.range(at: 3), in: line) {
                        let digits = line[fractionRange]
                        fraction = (Double(digits) ?? 0) / pow(10, Double(digits.count))
                    }
                    timed.append(LyricCue(time: minutes * 60 + seconds + fraction, text: text))
                }
            } else if !line.hasPrefix("[") {
                plain.append(LyricCue(time: nil, text: line))
            }
        }
        return timed.isEmpty ? plain : timed.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
    }
}
