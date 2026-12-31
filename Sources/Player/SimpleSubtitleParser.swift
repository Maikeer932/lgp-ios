import Foundation

struct SimpleSubtitleCue: Equatable, Sendable {
    let startSec: Double
    let endSec: Double
    let text: String
}

/// 工业级 SRT / WebVTT / ASS / SSA 外挂字幕解析器：
/// - 自动识别 UTF-8(含BOM) / UTF-16 / GB18030(GBK)
/// - SRT/VTT 采用逐行状态机（不依赖 `\n\n` 分块，兼容无空行、带空格空行、箭头无空格、各种小数点/逗号毫秒格式）
enum SimpleSubtitleParser {
    static func decodeText(from fileURL: URL) -> String? {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.hasPrefix("\u{FEFF}") ? String(utf8.dropFirst()) : utf8
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16.hasPrefix("\u{FEFF}") ? String(utf16.dropFirst()) : utf16
        }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let gb = String(data: data, encoding: String.Encoding(rawValue: gb18030)) {
            return gb
        }
        return String(data: data, encoding: .isoLatin1)
    }

    static func parse(content: String) -> [SimpleSubtitleCue] {
        let normalized = content
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        if normalized.contains("[Events]") || normalized.contains("\nDialogue:") || normalized.hasPrefix("Dialogue:") {
            let assCues = parseASS(normalized)
            if !assCues.isEmpty { return assCues }
        }
        return parseSRTOrVTTLineByLine(normalized)
    }

    /// 逐行状态机解析 SRT / WebVTT：完全不依赖 `\n\n` 分隔，兼容带空格空行、无空行、非标毫秒等各种野生中文字幕。
    private static func parseSRTOrVTTLineByLine(_ normalized: String) -> [SimpleSubtitleCue] {
        let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        var cues: [SimpleSubtitleCue] = []
        cues.reserveCapacity(rawLines.count / 3)

        var curStart: Double? = nil
        var curEnd: Double? = nil
        var curTextLines: [String] = []

        func flushCurrent(dropTrailingIndexLine: Bool) {
            guard let s = curStart, let e = curEnd else {
                curTextLines.removeAll(keepingCapacity: true)
                return
            }
            var lines = curTextLines
            // 如果下一条时间轴前紧跟着纯数字序号行（无空行分隔的 SRT），将其剥离
            if dropTrailingIndexLine, let last = lines.last, !last.isEmpty, last.allSatisfy(\.isNumber) {
                lines.removeLast()
            }
            let cleaned = lines.map { stripTags($0) }.filter { !$0.isEmpty }
            if !cleaned.isEmpty && e > s {
                cues.append(SimpleSubtitleCue(startSec: s, endSec: e, text: cleaned.joined(separator: "\n")))
            }
            curStart = nil
            curEnd = nil
            curTextLines.removeAll(keepingCapacity: true)
        }

        for line in rawLines {
            if line.contains("-->"), let (s, e) = parseTimeRangeLine(line) {
                flushCurrent(dropTrailingIndexLine: true)
                curStart = s
                curEnd = e
            } else if line.isEmpty {
                if curStart != nil {
                    flushCurrent(dropTrailingIndexLine: false)
                }
            } else if curStart != nil {
                curTextLines.append(line)
            }
        }
        flushCurrent(dropTrailingIndexLine: false)
        return cues.sorted { $0.startSec < $1.startSec }
    }

    private static func parseTimeRangeLine(_ line: String) -> (Double, Double)? {
        guard let arrowRange = line.range(of: "-->") else { return nil }
        let left = String(line[..<arrowRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        let rightFull = String(line[arrowRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        let right = rightFull.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? rightFull
        guard let start = parseTimestamp(left), let end = parseTimestamp(right), end > start else {
            return nil
        }
        return (start, end)
    }

    private static func parseASS(_ normalized: String) -> [SimpleSubtitleCue] {
        var cues: [SimpleSubtitleCue] = []
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Dialogue:") else { continue }
            let payload = String(line.dropFirst("Dialogue:".count)).trimmingCharacters(in: .whitespaces)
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
            .replacingOccurrences(of: "：", with: ":")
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
