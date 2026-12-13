import Foundation

struct PlaybackInfoRequestBody: Encodable, Equatable {
    let userId: String
    let maxStreamingBitrate: Int64
    var autoOpenLiveStream: Bool = true
    var isPlayback: Bool = true
    let deviceProfile: EmbyDeviceProfile

    enum CodingKeys: String, CodingKey {
        case userId = "UserId"
        case maxStreamingBitrate = "MaxStreamingBitrate"
        case autoOpenLiveStream = "AutoOpenLiveStream"
        case isPlayback = "IsPlayback"
        case deviceProfile = "DeviceProfile"
    }
}

struct EmbyDeviceProfile: Encodable, Equatable {
    var name: String = "LiuguangPlayer"
    var maxStreamingBitrate: Int64 = EmbyDeviceProfile.defaultOriginalBitrate
    var maxStaticBitrate: Int64 = EmbyDeviceProfile.defaultOriginalBitrate
    let directPlayProfiles: [DirectPlayProfile]
    let transcodingProfiles: [TranscodingProfile]
    let subtitleProfiles: [SubtitleProfile]

    static let defaultOriginalBitrate: Int64 = 140_000_000

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case maxStreamingBitrate = "MaxStreamingBitrate"
        case maxStaticBitrate = "MaxStaticBitrate"
        case directPlayProfiles = "DirectPlayProfiles"
        case transcodingProfiles = "TranscodingProfiles"
        case subtitleProfiles = "SubtitleProfiles"
    }

    /// 1:1 照抄安卓 PlaybackProfile.kt 的 EmbyDeviceProfile.forMpv()，声明 libmpv 全格式直放能力。
    static func forMpv(qualityLimit: QualityLimitOption = .original) -> EmbyDeviceProfile {
        let bitrate = qualityLimit.bitrateBps > 0 ? qualityLimit.bitrateBps : defaultOriginalBitrate
        return EmbyDeviceProfile(
            name: "LiuguangPlayer",
            maxStreamingBitrate: bitrate,
            maxStaticBitrate: bitrate,
            directPlayProfiles: [
                DirectPlayProfile(
                    container: "mkv,mp4,mov,ts,m2ts,avi,webm,flv,m4v,wmv",
                    type: "Video",
                    videoCodec: "h264,hevc,h265,av1,vp9,vp8,mpeg4,mpeg2video",
                    audioCodec: "aac,ac3,eac3,dts,truehd,flac,opus,mp3,vorbis,pcm"
                ),
            ],
            transcodingProfiles: [
                TranscodingProfile(
                    container: "ts",
                    type: "Video",
                    videoCodec: "h264",
                    audioCodec: "aac,ac3,mp3",
                    protocolType: "hls",
                    context: "Streaming"
                ),
            ],
            subtitleProfiles: [
                SubtitleProfile(format: "srt", method: "External"),
                SubtitleProfile(format: "subrip", method: "External"),
                SubtitleProfile(format: "ass", method: "External"),
                SubtitleProfile(format: "ssa", method: "External"),
                SubtitleProfile(format: "vtt", method: "External"),
                SubtitleProfile(format: "srt", method: "Embed"),
                SubtitleProfile(format: "subrip", method: "Embed"),
                SubtitleProfile(format: "ass", method: "Embed"),
                SubtitleProfile(format: "ssa", method: "Embed"),
                SubtitleProfile(format: "pgs", method: "Embed"),
                SubtitleProfile(format: "pgssub", method: "Embed"),
                SubtitleProfile(format: "dvdsub", method: "Embed"),
                SubtitleProfile(format: "dvbsub", method: "Embed"),
                SubtitleProfile(format: "mov_text", method: "Embed"),
            ]
        )
    }
}

struct DirectPlayProfile: Encodable, Equatable {
    let container: String
    let type: String
    let videoCodec: String
    let audioCodec: String

    enum CodingKeys: String, CodingKey {
        case container = "Container"
        case type = "Type"
        case videoCodec = "VideoCodec"
        case audioCodec = "AudioCodec"
    }
}

struct TranscodingProfile: Encodable, Equatable {
    let container: String
    let type: String
    let videoCodec: String
    let audioCodec: String
    let protocolType: String
    let context: String

    enum CodingKeys: String, CodingKey {
        case container = "Container"
        case type = "Type"
        case videoCodec = "VideoCodec"
        case audioCodec = "AudioCodec"
        case protocolType = "Protocol"
        case context = "Context"
    }
}

struct SubtitleProfile: Encodable, Equatable {
    let format: String
    let method: String

    enum CodingKeys: String, CodingKey {
        case format = "Format"
        case method = "Method"
    }
}

struct ResolvedStreamUrl: Equatable {
    let url: String
    let isTranscoding: BooleanAlias
    let baseTranscodingUrl: String?

    typealias BooleanAlias = Bool
}

enum PlaybackStreamResolver {
    /// 1:1 照抄安卓 PlaybackStreamResolver.resolve：一律原画直放优先，无法直放且服务器给了 TranscodingUrl 才走 HLS 转码。
    static func resolve(
        baseUrl: String,
        itemId: String,
        mediaSource: MediaSource,
        playSessionId: String,
        token: String,
        startTimeTicks: Int64 = 0
    ) -> ResolvedStreamUrl {
        let cleanBase = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let canDirect = mediaSource.supportsDirectPlay || mediaSource.supportsDirectStream

        if !canDirect, let rawTranscode = mediaSource.transcodingUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTranscode.isEmpty {
            let fullBase = absolutize(cleanBase: cleanBase, pathOrUrl: rawTranscode, token: token)
            let withStart = applyStartTimeTicks(url: fullBase, startTimeTicks: startTimeTicks)
            return ResolvedStreamUrl(url: withStart, isTranscoding: true, baseTranscodingUrl: fullBase)
        }

        if let direct = mediaSource.directStreamUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !direct.isEmpty {
            let full = absolutize(cleanBase: cleanBase, pathOrUrl: direct, token: token)
            return ResolvedStreamUrl(url: full, isTranscoding: false, baseTranscodingUrl: nil)
        }

        var queryParts: [String] = ["static=true"]
        if !mediaSource.id.isEmpty {
            queryParts.append("MediaSourceId=\(encodeQuery(mediaSource.id))")
        }
        if !playSessionId.isEmpty {
            queryParts.append("PlaySessionId=\(encodeQuery(playSessionId))")
        }
        if !token.isEmpty {
            queryParts.append("api_key=\(encodeQuery(token))")
        }
        let streamUrl = "\(cleanBase)/Videos/\(itemId)/stream?\(queryParts.joined(separator: "&"))"
        return ResolvedStreamUrl(url: streamUrl, isTranscoding: false, baseTranscodingUrl: nil)
    }

    static func applyStartTimeTicks(url: String, startTimeTicks: Int64) -> String {
        guard startTimeTicks > 0 else { return url }
        guard var comps = URLComponents(string: url) else { return url }
        var items = (comps.queryItems ?? []).filter { $0.name.caseInsensitiveCompare("StartTimeTicks") != .orderedSame }
        items.append(URLQueryItem(name: "StartTimeTicks", value: String(startTimeTicks)))
        comps.queryItems = items
        return comps.url?.absoluteString ?? url
    }

    static func extractExternalSubtitles(
        baseUrl: String,
        itemId: String,
        mediaSource: MediaSource,
        token: String
    ) -> [ExternalSubtitleSpec] {
        let cleanBase = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let supportedExts: Set<String> = ["srt", "subrip", "ass", "ssa", "vtt"]
        var result: [ExternalSubtitleSpec] = []

        for stream in mediaSource.mediaStreams {
            guard stream.type.caseInsensitiveCompare("Subtitle") == .orderedSame, stream.isExternal else {
                continue
            }
            let codec = (stream.codec ?? "srt").lowercased()
            let ext = codec == "subrip" ? "srt" : (supportedExts.contains(codec) ? codec : "srt")
            let rawUrl: String
            if let delivery = stream.deliveryUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !delivery.isEmpty {
                rawUrl = absolutize(cleanBase: cleanBase, pathOrUrl: delivery, token: token)
            } else {
                let sid = mediaSource.id.isEmpty ? itemId : mediaSource.id
                let basePath = "/Videos/\(itemId)/\(sid)/Subtitles/\(stream.index)/0/Stream.\(ext)"
                rawUrl = absolutize(cleanBase: cleanBase, pathOrUrl: basePath, token: token)
            }
            let title = stream.displayTitle ?? stream.title ?? stream.language ?? "外挂字幕 #\(stream.index)"
            result.append(ExternalSubtitleSpec(url: rawUrl, title: title, language: stream.language))
        }
        return result
    }

    private static func absolutize(cleanBase: String, pathOrUrl: String, token: String) -> String {
        var result: String
        if pathOrUrl.hasPrefix("http://") || pathOrUrl.hasPrefix("https://") {
            result = pathOrUrl
        } else if pathOrUrl.hasPrefix("/") {
            result = "\(cleanBase)\(pathOrUrl)"
        } else {
            result = "\(cleanBase)/\(pathOrUrl)"
        }
        if !token.isEmpty, !result.lowercased().contains("api_key=") {
            let sep = result.contains("?") ? "&" : "?"
            result += "\(sep)api_key=\(encodeQuery(token))"
        }
        return result
    }

    private static func encodeQuery(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }
}
