import AVFoundation
import Foundation

/// 判定片源是否适合直接走 Apple 原生 AVFoundation (AVPlayer + VideoToolbox + AVPlayerLayer) 管线。
/// 对齐 Cuvee / Swiftfin 路线：MP4/MOV/M4V/HLS 直出原生管线（零 MoltenVK 开销、120Hz 满帧、2x/3x 倍速丝滑）；
/// MKV、DTS/TrueHD、VP9/AV1 或含复杂内封 ASS/PGS 字幕的片源继续走现有 MPVKit 兜底。
enum NativeAVPlayerPolicy {
    private static let supportedContainers: Set<String> = [
        "mp4", "m4v", "mov", "mpeg4", "hls", "m3u8",
    ]
    private static let supportedVideoCodecs: Set<String> = [
        "h264", "avc", "avc1", "hevc", "h265", "hvc1", "hev1",
    ]
    private static let supportedAudioCodecs: Set<String> = [
        "aac", "mp3", "alac", "flac", "ac3", "eac3", "ec-3", "pcm", "opus",
    ]
    private static let complexSubtitleCodecs: Set<String> = [
        "ass", "ssa", "pgs", "pgssub", "hdmv_pgs_subtitle", "dvdsub", "dvd_subtitle", "dvbsub",
    ]

    static func canUseNativeAVPlayer(
        source: MediaSource,
        isTranscoding: Bool,
        decodeMode: DecodeModeOption
    ) -> Bool {
        if decodeMode == .software { return false }
        if isTranscoding { return true }

        let container = (source.container ?? (source.path as NSString?)?.pathExtension ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let containerTokens = container.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard containerTokens.contains(where: { supportedContainers.contains($0) }) else {
            return false
        }

        let videoStreams = source.mediaStreams.filter { $0.type.caseInsensitiveCompare("Video") == .orderedSame }
        if let primaryVideo = videoStreams.first(where: { $0.isDefault }) ?? videoStreams.first {
            let vCodec = (primaryVideo.codec ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !vCodec.isEmpty && !supportedVideoCodecs.contains(vCodec) {
                return false
            }
        }

        let audioStreams = source.mediaStreams.filter { $0.type.caseInsensitiveCompare("Audio") == .orderedSame }
        if let primaryAudio = audioStreams.first(where: { $0.isDefault }) ?? audioStreams.first {
            let aCodec = (primaryAudio.codec ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !aCodec.isEmpty && !supportedAudioCodecs.contains(aCodec) {
                return false
            }
        }

        let embeddedSubs = source.mediaStreams.filter {
            $0.type.caseInsensitiveCompare("Subtitle") == .orderedSame && !$0.isExternal
        }
        if embeddedSubs.contains(where: { stream in
            let c = (stream.codec ?? "").lowercased()
            return complexSubtitleCodecs.contains(c) || c.contains("pgs") || c.contains("ass")
        }) {
            return false
        }

        return true
    }
}

struct SimpleSubtitleCue: Equatable, Sendable {
    let startSec: Double
    let endSec: Double
    let text: String
}

/// 轻量 SRT / WebVTT 外挂字幕解析器（供原生 AVPlayer 播放时在 SwiftUI 字幕层实时渲染）。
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
        // Binary search for the last cue whose startSec <= seconds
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
        // Check a small neighborhood for overlapping cues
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
        // Remove HTML-like tags (<i>, <font ...>, etc.) and ASS override tags ({\an8})
        while let start = result.range(of: "<"), let end = result.range(of: ">", range: start.upperBound..<result.endIndex) {
            result.removeSubrange(start.lowerBound..<end.upperBound)
        }
        while let start = result.range(of: "{\\"), let end = result.range(of: "}", range: start.upperBound..<result.endIndex) {
            result.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension VideoAspectMode {
    var avVideoGravity: AVLayerVideoGravity {
        switch self {
        case .fill:
            return .resizeAspectFill
        case .stretch:
            return .resize
        default:
            return .resizeAspect
        }
    }
}
