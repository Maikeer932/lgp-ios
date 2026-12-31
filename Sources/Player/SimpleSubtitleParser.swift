import Foundation

struct SimpleSubtitleCue: Equatable, Sendable {
    let startSec: Double
    let endSec: Double
    let text: String
}

/// 轻量 SRT / WebVTT 外挂字幕解析器（供 AVSampleBufferDisplayLayer 原生直出内核实时渲染）。
enum SimpleSubtitleParser {
    static func parse(content: String) -> [SimpleSubtitleCue] {
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SimpleSubtitleCue] = []
        cues.reserveCapacity(blocks.count)

        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }

            guard let arrowIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timeLine = lines[arrowIdx]
            let parts = timeLine.components(separatedBy: "-->")
            guard parts.count >= 2,
                  let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(parts[1].components(separatedBy: .whitespaces).first ?? parts[1]),
                  end > start else { continue }

            let textLines = lines[(arrowIdx + 1)...]
                .map { stripTags($0) }
                .filter { !$0.isEmpty }
            guard !textLines.isEmpty else { continue }
            cues.append(SimpleSubtitleCue(startSec: start, endSec: end, text: textLines.joined(separator: "\n")))
        }
        return cues.sorted { $0.startSec < $1.startSec }
    }

    static func activeText(in cues: [SimpleSubtitleCue], at seconds: Double) -> String {
        guard !cues.isEmpty else { return "" }
        var lo = 0
        var hi = cues.count - 1
        var idx = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].startSec <= seconds {
                idx = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        guard idx >= 0 else { return "" }
        var matched: [String] = []
        let lower = max(0, idx - 3)
        for i in lower...idx {
            let cue = cues[i]
            if seconds >= cue.startSec && seconds <= cue.endSec {
                matched.append(cue.text)
            }
        }
        return matched.joined(separator: "\n")
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":")
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600.0 + m * 60.0 + s
        } else if parts.count == 2 {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60.0 + s
        }
        return nil
    }

    private static func stripTags(_ line: String) -> String {
        var result = line
        while let start = result.range(of: "<"), let end = result.range(of: ">", range: start.upperBound..<result.endIndex) {
            result.removeSubrange(start.lowerBound..<end.upperBound)
        }
        while let start = result.range(of: "{\\"), let end = result.range(of: "}", range: start.upperBound..<result.endIndex) {
            result.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
