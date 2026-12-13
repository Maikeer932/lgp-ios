import Foundation

/// 详情页片名去番号、简介清洗、剧照切片策略（1:1 照抄安卓 DetailPolicies.kt）。
enum DetailCodeStripper {
    private static let leadingCodeRegex = try! NSRegularExpression(
        pattern: #"^\s*[\[\(（【]?([A-Z0-9]{2,8}-\d{2,6}[A-Z]?)[\]\)）】]?\s*[:：\-·|/_]?\s*"#,
        options: [.caseInsensitive]
    )

    static func stripLeadingCode(_ text: String, code: String? = nil, keepOriginalIfBlank: Bool = false) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = leadingCodeRegex.firstMatch(in: trimmed, range: range),
              let fullRange = Range(match.range, in: trimmed),
              let codeRange = Range(match.range(at: 1), in: trimmed) else {
            return trimmed
        }
        let matchedCode = String(trimmed[codeRange]).uppercased()
        if let code = code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty,
           matchedCode.caseInsensitiveCompare(code) != .orderedSame {
            return trimmed
        }
        let stripped = String(trimmed[fullRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (stripped.isEmpty && keepOriginalIfBlank) ? trimmed : stripped
    }
}

enum DetailOverviewSanitizer {
    private static let cutMarkers = ["发行日期：", "发行日期:", "發行日期：", "發行日期:"]

    static func clean(_ raw: String?, code: String? = nil) -> String {
        let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return "" }
        var cutIdx: String.Index? = nil
        for marker in cutMarkers {
            if let range = text.range(of: marker) {
                if cutIdx == nil || range.lowerBound < cutIdx! {
                    cutIdx = range.lowerBound
                }
            }
        }
        let kept = (cutIdx.map { String(text[..<$0]) } ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kept.isEmpty else { return "" }
        return DetailCodeStripper.stripLeadingCode(kept, code: code, keepOriginalIfBlank: false)
    }
}

struct StillImageEntry: Equatable {
    let index: Int
    let tag: String
}

enum DetailStillsPolicy {
    static let maxStills = 7

    static func extractStillEntries(backdropImageTags: [String]) -> [StillImageEntry] {
        guard backdropImageTags.count > 1 else { return [] }
        let endIndex = min(maxStills, backdropImageTags.count - 1)
        var result: [StillImageEntry] = []
        for i in 1...endIndex {
            let tag = backdropImageTags[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if !tag.isEmpty {
                result.append(StillImageEntry(index: i, tag: tag))
            }
        }
        return result
    }
}

/// 详情页数据整理统一入口（番号提取/剥离、简介清洗、技术规格行、影片信息表）。
enum DetailPolicies {
    private static let codeRegex = try! NSRegularExpression(
        pattern: #"\b([A-Z0-9]{2,8}-\d{2,6}[A-Z]?)\b"#,
        options: [.caseInsensitive]
    )

    static func extractCode(from title: String) -> String? {
        let range = NSRange(title.startIndex..., in: title)
        guard let match = codeRegex.firstMatch(in: title, range: range),
              let codeRange = Range(match.range(at: 1), in: title) else {
            return nil
        }
        return String(title[codeRange]).uppercased()
    }

    static func stripLeadingCode(_ title: String, code: String? = nil) -> String {
        DetailCodeStripper.stripLeadingCode(title, code: code, keepOriginalIfBlank: true)
    }

    static func cleanOverview(_ raw: String?, code: String? = nil) -> String {
        DetailOverviewSanitizer.clean(raw, code: code)
    }

    static func formatChineseDuration(_ ticks: Int64) -> String {
        let totalMinutes = max(1, Int(ticks / (TimeTicks.ticksPerSecond * 60)))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 && m > 0 { return "\(h) 小时 \(m) 分钟" }
        if h > 0 { return "\(h) 小时" }
        return "\(m) 分钟"
    }

    static func buildTechSummary(for item: EmbyItem) -> String? {
        let source = item.mediaSources.first
        let videoStream = source?.mediaStreams.first { $0.type.caseInsensitiveCompare("Video") == .orderedSame }
        var parts: [String] = []
        if let h = videoStream?.height {
            if h >= 2000 { parts.append("4K") }
            else if h >= 1000 { parts.append("1080P") }
            else if h >= 700 { parts.append("720P") }
        }
        if let codec = videoStream?.codec?.uppercased(), !codec.isEmpty {
            parts.append(codec)
        }
        if let br = source?.bitrate, br > 0 {
            let mbps = Double(br) / 1_000_000.0
            parts.append(String(format: "%.1f Mbps", mbps))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func buildInfoTable(for item: EmbyItem) -> DetailInfoTableUi {
        let source = item.mediaSources.first
        let videoStream = source?.mediaStreams.first { $0.type.caseInsensitiveCompare("Video") == .orderedSame }
        let audioStream = source?.mediaStreams.first { $0.type.caseInsensitiveCompare("Audio") == .orderedSame }

        var cells: [(String, String)] = []
        if let w = videoStream?.width, let h = videoStream?.height, w > 0, h > 0 {
            cells.append(("分辨率", "\(w) × \(h)"))
        }
        if let codec = videoStream?.codec?.uppercased(), !codec.isEmpty {
            cells.append(("视频编码", codec))
        }
        if let ac = audioStream?.codec?.uppercased(), !ac.isEmpty {
            cells.append(("音频编码", ac))
        }
        if let br = source?.bitrate, br > 0 {
            cells.append(("码率", String(format: "%.1f Mbps", Double(br) / 1_000_000.0)))
        }
        if let sz = source?.size, sz > 0 {
            let gb = Double(sz) / 1_073_741_824.0
            cells.append(("文件大小", gb >= 1.0 ? String(format: "%.2f GB", gb) : String(format: "%.0f MB", Double(sz) / 1_048_576.0)))
        }
        if let container = source?.container?.uppercased(), !container.isEmpty {
            cells.append(("封装格式", container))
        }

        var pairs: [DetailInfoPairUi] = []
        var idx = 0
        while idx < cells.count {
            let left = cells[idx]
            let right: (String, String)? = (idx + 1 < cells.count) ? cells[idx + 1] : nil
            pairs.append(DetailInfoPairUi(
                leftLabel: left.0,
                leftValue: left.1,
                rightLabel: right?.0,
                rightValue: right?.1
            ))
            idx += 2
        }

        var fullRows: [DetailInfoRowUi] = []
        let studioNames = item.studios.map(\.name).filter { !$0.isEmpty }
        if !studioNames.isEmpty {
            fullRows.append(DetailInfoRowUi(label: "片商", value: studioNames.joined(separator: " · ")))
        }
        if let orig = item.originalTitle, !orig.isEmpty, orig != item.name {
            fullRows.append(DetailInfoRowUi(label: "原名", value: orig))
        }

        return DetailInfoTableUi(pairs: pairs, fullRows: fullRows)
    }
}
