import Foundation

struct SimpleSubtitleCue: Equatable, Sendable {
    let startSec: Double
    let endSec: Double
    let text: String
}

/// 轻量 SRT / WebVTT / ASS / SSA 外挂字幕解析器（支持 UTF-8 / UTF-16 / GB18030 自动解码）。
enum SimpleSubtitleParser {
    static func decodeText(from fileURL: URL) -> String? {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.hasPrefix("\u{FEFF}") ? String(utf8.dropFirst()) : utf8
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let gb = String(data: data, encoding: String.Encoding(rawValue: gb18030)) {
            return gb
        }
        return String(data: data, encoding: .isoLatin1)
    }

    static func parse(content: String) -> [SimpleSubtitleCue] {
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Detect ASS / SSA format
        if normalized.contains("[Events]") || normalized.contains("\nDialogue:") || normalized.hasPrefix("Dialogue:") {
            let assCues = parseASS(normalized)
            if !assCues.isEmpty { return assCues }
        }
        return parseSRTOrVTT(normalized)
    }

    private static func parseSRTOrVTT(_ normalized: String) -> [SimpleSubtitleCue] {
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

    private static func parseASS(_ normalized: String) -> [SimpleSubtitleCue] {
        var cues: [SimpleSubtitleCue] = []
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Dialogue:") else { continue }
            let payload = String(line.dropFirst("Dialogue:".count)).trimmingCharacters(in: .whitespaces)
            // Standard ASS Dialogue: Layer,Start,End,Style,Name,MarginL,MarginR,MarginV,Effect,Text (9 commas before Text)
            let fields = splitAssFields(payload, maxFields: 10)
            guard fields.count >= 10,
                  let start = parseTimestamp(fields[1]),
                  let end = parseTimestamp(fields[2]),
                  end > start else { continue }
            let cleaned = stripTags(
                fields[9]
                    .replacingOccurrences(of: "\\N", with: "\n")
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\h", with: " ")
            )
            guard !cleaned.isEmpty else { continue }
            cues.append(SimpleSubtitleCue(startSec: start, endSec: end, text: cleaned))
        }
        return cues.sorted { $0.startSec < $1.startSec }
    }

    private static func splitAssFields(_ text: String, maxFields: Int) -> [String] {
        var result: [String] = []
        var start = text.startIndex
        while result.count < maxFields - 1, let comma = text[start...].firstIndex(of: ",") {
            result.append(String(text[start..<comma]).trimmingCharacters(in: .whitespaces))
            start = text.index(after: comma)
        }
        result.append(String(text[start...]))
        return result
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
        let lower = max(0, idx - 4)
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
